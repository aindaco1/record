import AppIntents
import RecordCore
import XCTest

@testable import Record

@MainActor
final class RecordingIntentTests: XCTestCase {
    #if SIRI_PREVIEW && os(macOS) && arch(arm64) && compiler(>=6.4) && canImport(AppIntents, _version: 301.2.12.2)
        @MainActor func testInputMessagesDistinguishQuietAndDisabledSources() async {
            let first = AppController.inputMessages((0.2, 0), microphone: true, computer: true)
            XCTAssertEqual(first.0, "Microphone active")
            XCTAssertEqual(first.1, "System audio quiet")
            let second = AppController.inputMessages((0.4, 0.2), microphone: false, computer: false)
            XCTAssertEqual(second.0, "Microphone off")
            XCTAssertEqual(second.1, "System audio off")
        }
    #endif

    func testStatusIsReadOnlyAndDoesNotClaimSavingIsComplete() async throws {
        let saved = RecordingIntentBridge.handler
        defer { RecordingIntentBridge.handler = saved }
        var requests = [RecordingControl.Action]()
        RecordingIntentBridge.handler = { request in
            requests.append(request.action)
            XCTAssertNil(request.mode)
            return .init(id: request.id, snapshot: .init(phase: .saving, mode: .audio))
        }
        let result = try await RecordingStatusIntent().perform()
        XCTAssertEqual(result.value, "Saving recording")
        XCTAssertEqual(requests, [.status])
    }

    func testUnavailableAndRejectedCommandsDoNotRetry() async throws {
        let saved = RecordingIntentBridge.handler
        defer { RecordingIntentBridge.handler = saved }
        RecordingIntentBridge.handler = nil
        do {
            _ = try await StopRecordingIntent().perform()
            XCTFail("Missing handler should fail")
        } catch RecordingControlMailbox.MailboxError.unavailable {}
        var requests = [RecordingControl.Action]()
        RecordingIntentBridge.handler = { request in
            requests.append(request.action)
            return .init(
                id: request.id, snapshot: .init(phase: .recording, mode: .audio),
                failure: .unsupported)
        }
        do {
            _ = try await PauseRecordingIntent().perform()
            XCTFail("Cannot pause audio")
        } catch {
            XCTAssertEqual(error.localizedDescription, ControlRecording.message(for: .unsupported))
        }
        XCTAssertEqual(requests, [.pause])
    }

    func testStartRequiresSuccessfulConfirmationOfTheSameMode() async throws {
        let saved = RecordingIntentBridge.handler
        defer { RecordingIntentBridge.handler = saved }
        var modes = [RecordingControl.Mode]()
        RecordingIntentBridge.handler = { request in
            XCTAssertEqual(request.action, .start)
            if let mode = request.mode { modes.append(mode) }
            return .init(id: request.id, snapshot: .init(phase: .preparing, mode: request.mode))
        }
        for mode in [RecordingIntentMode.screen, .audio, .dictation] {
            let intent = StartRecordingIntent()
            intent.mode = mode
            do {
                _ = try await intent.start { _ in throw CancellationError() }
                XCTFail("Cancelled start was accepted")
            } catch is CancellationError {}
            _ = try await intent.start { requested in
                XCTAssertEqual(requested, mode)
                intent.mode = .screen
            }
        }
        XCTAssertEqual(modes, [.screen, .audio, .dictation])
    }

    #if os(macOS) && arch(arm64) && compiler(>=6.4) && canImport(AppIntents, _version: 301.2.12.2)
        func testToolAvailability() {
            guard #available(macOS 27.3, *) else { return }
            let types: [any AppIntent.Type] = [
                StartRecordingIntent.self, StopRecordingIntent.self, PauseRecordingIntent.self,
                ResumeRecordingIntent.self, RecordingStatusIntent.self,
            ]
            for type in types {
                #if SIRI_PREVIEW
                    XCTAssertTrue(type is any ToolIntent.Type)
                #else
                    XCTAssertFalse(type is any ToolIntent.Type)
                #endif
            }
        }
    #endif
}
