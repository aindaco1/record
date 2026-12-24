import AppKit
@testable import Record
import RecordCore
import XCTest

final class RegionSelectionGeometryTests: XCTestCase {
    @MainActor
    func testOverlayCoversTheExactGlobalFrameWithoutAddingTheDisplayOriginAgain() {
        for frame in [
            CGRect(x: 1728, y: 397, width: 1280, height: 720),
            CGRect(x: -1280, y: 0, width: 1280, height: 720),
            CGRect(x: 0, y: 1117, width: 1280, height: 720),
        ] {
            let panel = RegionSelectionPanel(covering: frame, on: NSScreen.screens.first)
            XCTAssertEqual(panel.frame, frame)
            XCTAssertEqual(panel.contentView?.bounds.size, frame.size)
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertFalse(panel.isMovable)
        }
    }

    func testConvertsAppKitBottomLeftCoordinatesToDisplayLocalTopLeftCoordinates() throws {
        let rect = try RegionSelectionGeometry.captureRect(
            from: CGRect(x: 100, y: 200, width: 800, height: 400),
            viewSize: CGSize(width: 1_920, height: 1_080),
            contentSize: CGSize(width: 1_920, height: 1_080)
        )

        XCTAssertEqual(rect, .init(x: 100, y: 480, width: 800, height: 400))
    }

    func testScalesOverlayGeometryIntoLogicalDisplayCoordinates() throws {
        let rect = try RegionSelectionGeometry.captureRect(
            from: CGRect(x: 100, y: 100, width: 400, height: 300),
            viewSize: CGSize(width: 1_000, height: 500),
            contentSize: CGSize(width: 2_000, height: 1_000)
        )

        XCTAssertEqual(rect, .init(x: 200, y: 200, width: 800, height: 600))
    }

    func testRejectsTinyOrOutOfBoundsSelections() {
        XCTAssertThrowsError(
            try RegionSelectionGeometry.captureRect(
                from: CGRect(x: 0, y: 0, width: 8, height: 8),
                viewSize: CGSize(width: 100, height: 100),
                contentSize: CGSize(width: 100, height: 100)
            )
        )
        XCTAssertThrowsError(
            try RegionSelectionGeometry.captureRect(
                from: CGRect(x: 90, y: 90, width: 20, height: 20),
                viewSize: CGSize(width: 100, height: 100),
                contentSize: CGSize(width: 100, height: 100)
            )
        )
    }

    @MainActor
    func testBorderlessSelectionPanelCanBecomeKey() {
        let panel = RegionSelectionPanel(
            contentRect: .init(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.configureForRegionSelection()

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.isMovableByWindowBackground)
    }

    @MainActor
    private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: .init(x: x, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @MainActor
    func testEscapeCancelsBothPreviewsDuringAValidDrag() throws {
        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        for purpose in [RegionSelectionPurpose.recording, .screenshot] {
            let view = RegionSelectionView(frame: .init(x: 0, y: 0, width: 640, height: 480))
            view.preview = (purpose, 2)
            var result: Result<CaptureRect, any Error>?
            view.onComplete = { result = $0 }
            view.mouseDown(with: try mouse(.leftMouseDown, x: 10, y: 10))
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 26, y: 26))
            XCTAssertEqual(
                view.selectionMessage, L10n.format("%ld × %ld px · Esc to cancel", 32, 32))
            XCTAssertNil(result)
            view.keyDown(with: escape)
            guard case .failure(RegionSelectionError.cancelled) = result else {
                return XCTFail("Escape must cancel without submitting the selected area")
            }
        }
    }

    @MainActor
    func testLiveDimensionsFollowTheDragAndMatchTheSelectedOutput() throws {
        let view = RegionSelectionView(frame: .init(x: 0, y: 0, width: 2560, height: 1440))
        let instructions = L10n.text("Drag to select a capture area · Esc to cancel")
        let dimensions = "%ld × %ld px · Esc to cancel"
        var submitted: CaptureRect?
        view.onComplete = { submitted = try? $0.get() }
        view.preview = (.screenshot, 1)
        view.mouseDown(with: try mouse(.leftMouseDown, x: 2560, y: 1440))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 2550, y: 1430))
        XCTAssertEqual(view.selectionMessage, instructions)

        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 1759, y: 1039))
        XCTAssertEqual(view.selectionMessage, L10n.format(dimensions, 801, 401))
        view.preview = (.recording, 1)
        XCTAssertEqual(view.selectionMessage, L10n.format(dimensions, 800, 400))

        view.preview = (.recording, 2)
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: -12, y: -8))
        XCTAssertEqual(view.selectionMessage, L10n.format(dimensions, 3840, 2160))
        view.preview = (.screenshot, 2)
        XCTAssertEqual(view.selectionMessage, L10n.format(dimensions, 5120, 2880))
        view.preview = nil
        XCTAssertEqual(view.selectionMessage, instructions)
        XCTAssertNil(submitted)
        view.mouseUp(with: try mouse(.leftMouseUp, x: -12, y: -8))
        XCTAssertEqual(submitted, CaptureRect(x: 0, y: 0, width: 2560, height: 1440))
    }

    @MainActor
    func testTransparentSelectionViewOwnsTheInitialMouseDrag() {
        let view = RegionSelectionView(
            frame: .init(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertFalse(view.mouseDownCanMoveWindow)
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        XCTAssertTrue(view.hitTest(.init(x: 50, y: 50)) === view)
    }
}
