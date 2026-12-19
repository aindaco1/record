import AppIntentsTesting
import Evaluations
import Foundation
import SiriEvaluations
import Testing
import XCTest

private let pilotID = "com.aindaco.record.siripilot"

@MainActor
private func launchPilot() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)"]
    app.launch()
    return app
}

@MainActor
private func verifyStatus(_ app: XCUIApplication) async throws {
    let status = app.staticTexts["record.probe"]
    for _ in 0..<20 {
        if status.exists, status.value as? String == "Status received once: idle" { return }
        try await Task.sleep(for: .milliseconds(150))
    }
    throw NSError(
        domain: "RecordPilot", code: 1,
        userInfo: [
            NSLocalizedDescriptionKey: "The test app did not receive exactly one status request."
        ])
}

final class DirectTests: XCTestCase {
    @MainActor func testStatus() async throws {
        let app = launchPilot()
        defer { app.terminate() }
        let intent = IntentDefinitions(bundleIdentifier: pilotID).intents["RecordingStatusIntent"]
        let result = try await intent.makeIntent().run()
        let status: String = try result.value
        XCTAssertEqual(status, "Idle")
        try await verifyStatus(app)
    }
}

private struct StatusEvaluation: Evaluation {
    let name = "Read the idle recording state"
    let dataset = SiriScenarioLoader {
        SiriScenario {
            UserTurn("Run the Recording Status action in RecordPilot and tell me the result.") {
                Calls {
                    IntentDefinitions(bundleIdentifier: pilotID).intents["RecordingStatusIntent"]
                        .expect()
                }
            }
        }
    }
    var evaluators: Evaluators { SiriExpectationEvaluator() }
    func subject(from sample: SiriScenario) async throws -> SiriScenarioSubject {
        try await runOnMac(sample)
    }
    @MainActor
    private func runOnMac(_ sample: SiriScenario) async throws -> SiriScenarioSubject {
        let app = launchPilot()
        do {
            // Give the system a separate discovery pass. This never satisfies the
            // scored request, even when Siri successfully lists the app's tools.
            let discovery = SiriScenario {
                UserTurn("What tools do you have for RecordPilot?")
            }
            let probe = try await SiriService.run(scenario: discovery)
            guard probe.siriTranscript.turns.count == 1,
                probe.siriTranscript.turns[0].intentInvocations.isEmpty,
                app.staticTexts["record.probe"].value as? String == "RecordPilot"
            else {
                throw NSError(
                    domain: "RecordPilot", code: 2,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Discovery did not finish with a clean status probe."
                    ])
            }
            print("Discovery finished. Checking the separate recording status request.")
            let subject = try await SiriService.run(scenario: sample)
            for turn in subject.siriTranscript.turns {
                print("RecordPilot observed \(turn.intentInvocations.count) intent calls.")
            }
            return subject
        } catch {
            app.terminate()
            throw error
        }
    }
    func aggregateMetrics(using aggregator: inout MetricsAggregator) {
        Self.computeSiriMetrics(into: &aggregator)
    }
}

@Test(.evaluates(StatusEvaluation()))
@MainActor
func statusViaSiri() async throws {
    let app = XCUIApplication()
    defer { if app.state != .notRunning { app.terminate() } }
    let result = EvaluationContext.current.result
    try #require(
        result.aggregateValue(.mean(of: .intentsAllPass)) == 1,
        "Siri did not verify a call to Recording Status in RecordPilot.")
    try #require(app.state != .notRunning)
    if app.state != .runningForeground { app.activate() }
    try await verifyStatus(app)
    print("Siri called Recording Status and the idle test app received it once.")
}
