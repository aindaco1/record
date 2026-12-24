import Foundation
import RecordCore
import XCTest

final class ScreenshotCaptureTests: XCTestCase {
    func testOnlyDirectDisplayModesRequireBroadScreenCaptureAccess() {
        XCTAssertTrue(ScreenshotCaptureKind.display.requiresDirectScreenCaptureAccess)
        XCTAssertFalse(
            ScreenshotCaptureKind.windowOrApplication.requiresDirectScreenCaptureAccess
        )
        XCTAssertTrue(ScreenshotCaptureKind.area.requiresDirectScreenCaptureAccess)
    }

    func testStillPixelSizePreservesNativeFiveKDimensions() throws {
        let region = CaptureRect(x: 0, y: 0, width: 2560, height: 1440)
        let native = try ScreenshotPixelSize(region: region, pointPixelScale: 2)
        XCTAssertEqual(native, try ScreenshotPixelSize(width: 5120, height: 2880))
        XCTAssertEqual(native.videoOutputSize, .init(width: 3840, height: 2160))
        XCTAssertThrowsError(try ScreenshotPixelSize(width: 0, height: 1))
    }

    func testRegionRoundsUpFractionalPixelsAndRejectsInvalidScales() throws {
        let region = CaptureRect(x: 6, y: 8, width: 100.25, height: 100.75)
        let native = try ScreenshotPixelSize(region: region, pointPixelScale: 2)
        XCTAssertEqual(native, try ScreenshotPixelSize(width: 201, height: 202))
        XCTAssertEqual(native.videoOutputSize, .init(width: 200, height: 202))
        for scale in [0, -1, Double.nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertThrowsError(try ScreenshotPixelSize(region: region, pointPixelScale: scale))
        }
    }

    func testOnlyAreaDefaultChangesToAvoidApplesScreenshotShortcut() {
        let shortcuts = ScreenshotShortcutSet.defaults

        XCTAssertEqual(shortcuts[.display]?.displayString, "⇧⌘1")
        XCTAssertEqual(shortcuts[.windowOrApplication]?.displayString, "⇧⌘2")
        XCTAssertEqual(shortcuts[.area]?.displayString, "⌥⇧⌘4")
        XCTAssertEqual(shortcuts.area?.keyCode, 21)
        XCTAssertEqual(shortcuts.area?.modifiers, [.option, .shift, .command])
        XCTAssertEqual(shortcuts.display, ScreenshotShortcutSet.legacyDefaults.display)
        XCTAssertEqual(
            shortcuts.windowOrApplication, ScreenshotShortcutSet.legacyDefaults.windowOrApplication
        )
        XCTAssertEqual(ScreenshotShortcutSet.legacyDefaults.area?.displayString, "⇧⌘4")
    }

    func testShortcutsRequireAModifierAndRejectDuplicates() throws {
        XCTAssertThrowsError(
            try ScreenshotShortcut(keyCode: 18, modifiers: [], keyLabel: "1")
        )

        let shortcut = try ScreenshotShortcut(
            keyCode: 18,
            modifiers: [.command],
            keyLabel: "1"
        )
        XCTAssertThrowsError(
            try ScreenshotShortcutSet(
                display: shortcut,
                windowOrApplication: shortcut,
                area: nil
            )
        ) { error in
            XCTAssertEqual(
                error as? ScreenshotCaptureContractError,
                .duplicateShortcut
            )
        }
    }

    func testFilenameUsesLocalTimestampAndCollisionSuffixes() {
        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = calendar.date(
            from: DateComponents(
                year: 2026,
                month: 9,
                day: 1,
                hour: 14,
                minute: 32,
                second: 8
            )
        )!
        let directory = URL(fileURLWithPath: "/tmp/screenshots", isDirectory: true)
        let first = directory.appendingPathComponent(
            "Screenshot 2026-09-01 at 14.32.08.png"
        )

        XCTAssertEqual(
            ScreenshotFileNamePolicy.baseName(
                at: date,
                calendar: calendar,
                timeZone: zone
            ),
            "Screenshot 2026-09-01 at 14.32.08"
        )
        XCTAssertEqual(
            ScreenshotFileNamePolicy.nextAvailableURL(
                in: directory,
                at: date,
                format: .png,
                calendar: calendar,
                timeZone: zone,
                fileExists: { $0 == first }
            ).lastPathComponent,
            "Screenshot 2026-09-01 at 14.32.08-2.png"
        )
    }

    func testShutterFeedbackIsSuppressedDuringEveryRecording() {
        XCTAssertTrue(
            ScreenshotFeedbackPolicy.shouldPlayShutter(
                preferenceEnabled: true,
                recordingIsActive: false
            )
        )
        XCTAssertFalse(
            ScreenshotFeedbackPolicy.shouldPlayShutter(
                preferenceEnabled: true,
                recordingIsActive: true
            )
        )
        XCTAssertFalse(
            ScreenshotFeedbackPolicy.shouldPlayShutter(
                preferenceEnabled: false,
                recordingIsActive: false
            )
        )
    }
}
