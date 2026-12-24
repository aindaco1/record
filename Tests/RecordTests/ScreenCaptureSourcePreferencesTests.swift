import CoreMedia
import Foundation
import RecordCapture
import RecordCore
import RecordMedia
@testable import Record
import XCTest

final class ScreenCaptureSourcePreferencesTests: XCTestCase {
    func testVideoDefaultsAndInvalidValuesPreserveTheOriginalProfile() throws {
        let suite = "ScreenOptions-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenCaptureSourcePreferences(defaults: defaults)
        XCTAssertEqual(preferences.frameRate, .fps30)
        XCTAssertEqual(preferences.pointer, .visible)
        XCTAssertTrue(preferences.showAreaDimensions)
        preferences.frameRate = .fps60
        preferences.pointer = .highlighted
        preferences.showAreaDimensions = false
        for key in try XCTUnwrap(defaults.persistentDomain(forName: suite)).keys {
            defaults.set("unsupported", forKey: key)
        }
        XCTAssertEqual(preferences.frameRate, .fps30)
        XCTAssertEqual(preferences.pointer, .visible)
        XCTAssertTrue(preferences.showAreaDimensions)
    }

    func testSavedVideoOptionsReachTheStreamAndWriterWithoutChangingTheSource() throws {
        let suite = "ScreenOptions-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ScreenCaptureSourcePreferences(defaults: defaults)
        let original = CaptureConfiguration(
            source: .systemSelection(style: .application),
            outputSize: .init(width: 1920, height: 1080),
            audio: .init(includeSystemAudio: false, microphoneDeviceID: "test"),
            privacy: .init(hideMenuBar: true))
        for rate in CaptureFrameRate.allCases {
            for pointer in CapturePointerStyle.allCases {
                settings.frameRate = rate
                settings.pointer = pointer
                let saved = ScreenCaptureSourcePreferences(defaults: defaults)
                var capture = original
                saved.applyVideoOptions(to: &capture)
                XCTAssertEqual(capture.source, original.source)
                XCTAssertEqual(capture.outputSize, original.outputSize)
                XCTAssertEqual(capture.audio, original.audio)
                XCTAssertEqual(capture.privacy, original.privacy)
                let plan = try ScreenCaptureStreamPlan(configuration: capture)
                let stream = plan.makeStreamConfiguration()
                XCTAssertEqual(
                    stream.minimumFrameInterval,
                    rate == .fps60 ? .zero : CMTime(value: 1, timescale: 30))
                XCTAssertEqual(stream.showsCursor, pointer != .hidden)
                XCTAssertEqual(stream.showMouseClicks, pointer == .highlighted)
                XCTAssertEqual(plan.pixelFormat, pointer == .highlighted ? .bgra : .videoRange420)
                XCTAssertEqual(
                    try SegmentWriterPlan(configuration: capture).framesPerSecond, rate.rawValue)
            }
        }
    }

    func testSwitchingFromHighlightsToHiddenPreservesEveryPreparedSource() throws {
        let suite = "ScreenSources-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ScreenCaptureSourcePreferences(defaults: defaults)
        settings.frameRate = .fps60
        let region = CaptureRect(x: 8, y: 16, width: 1920, height: 1080)
        let sources: [CaptureSource] = [
            .display(id: 7), .region(displayID: 7, rect: region),
            .systemSelection(style: .display), .systemSelection(style: .window),
            .systemSelection(style: .application),
        ]
        for source in sources {
            var capture = CaptureConfiguration(
                source: source, outputSize: .init(width: 3840, height: 2160))
            settings.pointer = .highlighted
            settings.applyVideoOptions(to: &capture)
            XCTAssertTrue(capture.highlightClicks)
            settings.pointer = .hidden
            settings.applyVideoOptions(to: &capture)
            let plan = try ScreenCaptureStreamPlan(configuration: capture)
            XCTAssertEqual(plan.source, source)
            XCTAssertEqual(plan.framesPerSecond, 60)
            XCTAssertFalse(plan.showsCursor)
            XCTAssertFalse(plan.showsMouseClicks)
            XCTAssertEqual(plan.pixelFormat, .videoRange420)
        }
        let saved = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertEqual(saved.count, 2)
    }

    func testDefaultsToMainDisplayAndPersistsOnlyTheMode() throws {
        let suiteName = "ScreenCaptureSourcePreferencesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "source"
        let preferences = ScreenCaptureSourcePreferences(defaults: defaults, key: key)

        XCTAssertEqual(preferences.selected, .mainDisplay)
        preferences.selected = .systemPicker
        XCTAssertEqual(preferences.selected, .systemPicker)
        XCTAssertEqual(defaults.dictionaryRepresentation()[key] as? String, "systemPicker")
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0 == key }, [key])
    }

    func testUnknownPersistedModeFailsClosedToMainDisplay() throws {
        let suiteName = "ScreenCaptureSourcePreferencesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("future-mode", forKey: "source")

        XCTAssertEqual(
            ScreenCaptureSourcePreferences(defaults: defaults, key: "source").selected,
            .mainDisplay
        )
    }
}
