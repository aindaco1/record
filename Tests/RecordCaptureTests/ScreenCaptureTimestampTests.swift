import CoreMedia
@testable import RecordCapture
import RecordCore
import XCTest

final class ScreenCaptureTimestampTests: XCTestCase {
    private func tracker(rate: CaptureFrameRate = .fps60) throws -> ScreenCaptureTimestampTracker {
        let plan = try ScreenCaptureStreamPlan(
            configuration: .init(
                source: .display(id: 1), outputSize: .init(width: 3840, height: 2160),
                frameRate: rate))
        return ScreenCaptureTimestampTracker(plan: plan)
    }

    func testNativeRefreshKeepsRealFramesAtTheSelectedMaximum() throws {
        for hz in [60, 75, 90, 120, 144] {
            var clock = try tracker()
            var delivered = 0
            for frame in 0..<(hz * 60) {
                let nanos = Int64((Double(frame) * 1_000_000_000 / Double(hz)).rounded())
                let pts = CMTime(value: 123_456_789_000 + nanos, timescale: 1_000_000_000)
                if let accepted = try clock.timestampForDelivery(pts, kind: .screen) {
                    XCTAssertEqual(accepted.time, pts)
                    delivered += 1
                }
            }
            XCTAssertEqual(delivered, 3_600, "Input at \(hz) Hz")
        }
    }

    func testJitterDoesNotCompoundOrBuildUpCreditWhileIdle() throws {
        var clock = try tracker()
        let sequence: [Int64] = [0, 9, 19, 31, 35, 50, 50, 60_000, 60_010, 60_011, 60_017]
        let kept = try sequence.compactMap {
            try clock.timestampForDelivery(CMTime(value: $0, timescale: 1_000), kind: .screen)?.time
                .value
        }
        XCTAssertEqual(kept, [0, 19, 35, 50, 60_000, 60_017])
    }

    func testOnlyHighRateScreenFramesArePacedAndSkippedInputsAreValidated() throws {
        var native = try tracker()
        var standard = try tracker(rate: .fps30)
        let early = CMTime(value: 1, timescale: 120)
        for kind in ScreenCaptureSampleKind.allCases {
            XCTAssertNotNil(try standard.timestampForDelivery(.zero, kind: kind))
            XCTAssertNotNil(try standard.timestampForDelivery(early, kind: kind))
            XCTAssertNotNil(try native.timestampForDelivery(.zero, kind: kind))
            let next = try native.timestampForDelivery(early, kind: kind)
            XCTAssertEqual(next == nil, kind == .screen)
        }
        XCTAssertThrowsError(try native.timestampForDelivery(.zero, kind: .screen))
        XCTAssertThrowsError(try native.timestampForDelivery(.invalid, kind: .screen))
    }

    func testTracksEachOutputClockIndependentlyWithoutRewritingPTS() throws {
        var tracker = ScreenCaptureTimestampTracker()
        let video = CMTime(value: 1_000, timescale: 600)
        let audio = CMTime(value: 47_900, timescale: 48_000)

        XCTAssertEqual(try tracker.observe(video, kind: .screen).time, video)
        XCTAssertEqual(try tracker.observe(audio, kind: .systemAudio).time, audio)
        XCTAssertNoThrow(
            try tracker.observe(CMTime(value: 1_001, timescale: 600), kind: .screen)
        )
    }

    func testRejectsRegressiveAndInvalidTimestamps() throws {
        var tracker = ScreenCaptureTimestampTracker()
        try tracker.observe(CMTime(value: 10, timescale: 10), kind: .microphone)

        XCTAssertThrowsError(
            try tracker.observe(CMTime(value: 9, timescale: 10), kind: .microphone)
        )
        XCTAssertThrowsError(try tracker.observe(.invalid, kind: .screen))
    }
}
