import AVFoundation
import AppKit
import CoreImage
import RecordCapture
import RecordCore
import RecordMedia

// Test-only. The Python driver owns the temporary directory and any virtual screen.
@main @MainActor
struct LiveCapture {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func main() async {
        do {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let args = Array(CommandLine.arguments.dropFirst())
            let controlled = args.first == "controlled"
            guard controlled || CGPreflightScreenCaptureAccess() else {
                throw Failure("Existing Screen Recording access required")
            }
            if args.count == 3, args[0] == "extend", let builtin = UInt32(args[1]),
                let width = Int32(args[2])
            {
                try extendTestDisplay(builtin: builtin, width: width)
            } else if args.count == 3, args[0] == "mixed", let id = UInt32(args[1]),
                let scale = Double(args[2])
            {
                try await mixedDisplay(id: id, scale: scale)
            } else if args.count == 4, ["live", "controlled"].contains(args[0]),
                let rate = CaptureFrameRate(rawValue: Int(args[1]) ?? 0),
                let pointer = CapturePointerStyle(rawValue: args[2]),
                let seconds = Int(args[3]), [10, 60, 1800].contains(seconds)
            {
                var config = CaptureConfiguration(
                    source: .systemSelection(style: .window),
                    outputSize: .init(width: 3840, height: 2160),
                    frameRate: rate)
                pointer.apply(to: &config)
                if controlled {
                    try await record(config, seconds: seconds, controlled: true)
                } else {
                    try await movingWindow(config, seconds: seconds)
                }
            } else {
                throw Failure("Run through scripts/qa/live-capture.py")
            }
        } catch {
            print("FAIL", (error as? Failure)?.description ?? String(describing: type(of: error)))
            exit(1)
        }
    }

    // macOS may initially mirror the built-in panel to the new test display.
    // Only split that exact pair for this session. The fixture verifies restoration.
    static func extendTestDisplay(builtin: UInt32, width: Int32) throws {
        let test = CGMainDisplayID()
        var change: CGDisplayConfigRef?
        guard NSScreen.screens.count == 1,
            NSScreen.screens.first?.localizedName == "DustWave virtual display test",
            CGDisplayIsBuiltin(builtin) != 0, CGDisplayMirrorsDisplay(builtin) == test,
            CGBeginDisplayConfiguration(&change) == .success
        else { throw Failure("Unexpected display topology") }
        guard CGConfigureDisplayMirrorOfDisplay(change, builtin, kCGNullDirectDisplay) == .success,
            CGConfigureDisplayOrigin(change, builtin, 0, 0) == .success,
            CGConfigureDisplayOrigin(change, test, width, 0) == .success
        else {
            CGCancelDisplayConfiguration(change)
            throw Failure("Unable to separate temporary display")
        }
        guard CGCompleteDisplayConfiguration(change, .forSession) == .success else {
            throw Failure("Cannot extend temporary display")
        }
    }

    static func pattern(on screen: NSScreen, size: CGSize, level: NSWindow.Level) -> NSWindow {
        let indicator = level == .floating
        let origin = indicator ? CGPoint(x: 4, y: 4) : .zero
        let window = NSWindow(
            contentRect: .init(origin: origin, size: size), styleMask: .borderless,
            backing: .buffered, defer: false, screen: screen)
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = level
        window.backgroundColor = indicator ? .darkGray : .blue
        window.contentView?.wantsLayer = true
        let stripe = CALayer()
        stripe.backgroundColor = (indicator ? NSColor.systemBlue : .yellow).cgColor
        stripe.frame = CGRect(x: 0, y: 0, width: size.width / 10, height: size.height)
        window.contentView?.layer?.addSublayer(stripe)
        let motion = CABasicAnimation(keyPath: "position.x")
        motion.fromValue = size.width * 0.1
        motion.toValue = size.width * 0.9
        let hz = Float(min(max(60, screen.maximumFramesPerSecond), 120))
        motion.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        motion.duration = indicator ? 0.6 : 2
        motion.autoreverses = true
        motion.repeatCount = .infinity
        stripe.add(motion, forKey: "move")
        if indicator {
            window.orderFrontRegardless()
        } else {
            window.orderBack(nil)
        }
        CATransaction.flush()
        return window
    }

    static func movingWindow(_ configuration: CaptureConfiguration, seconds: Int) async throws {
        guard
            let screen = NSScreen.screens.first(where: {
                $0.maximumFramesPerSecond >= configuration.frameRate.rawValue
            })
        else {
            throw Failure("A display supporting the requested frame rate is required")
        }
        let scale = screen.backingScaleFactor
        let size = CGSize(
            width: CGFloat(configuration.outputSize.width) / scale,
            height: CGFloat(configuration.outputSize.height) / scale)
        // Capture only our window ID, below the desktop, never the user's display.
        let window = pattern(
            on: screen, size: size,
            level: .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1))
        // A fully occluded animation can let adaptive displays downshift. Keep
        // a small, click-through activity strip visible outside the captured window.
        let indicator = pattern(on: screen, size: CGSize(width: 100, height: 5), level: .floating)
        defer {
            indicator.orderOut(nil)
            window.orderOut(nil)
        }
        try await Task.sleep(for: .milliseconds(500))
        guard window.frame.size == size, window.backingScaleFactor == scale, window.windowNumber > 0
        else {
            throw Failure("Could not create a native 4K fixture")
        }
        var config = configuration
        config.source = .window(id: UInt32(window.windowNumber))
        try await record(config, seconds: seconds)
    }

    static func mixedDisplay(id: UInt32, scale: Double) async throws {
        guard CGDisplayIsMain(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }), screen.localizedName == "DustWave virtual display test",
            screen.backingScaleFactor == scale, screen.frame.origin != .zero
        else { throw Failure("Expected an isolated temporary secondary screen") }
        let window = pattern(on: screen, size: screen.frame.size, level: .screenSaver)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        guard window.frame == screen.frame else {
            throw Failure("Fixture does not cover virtual screen")
        }
        let rect = try RegionSelectionGeometry.captureRect(
            from: .init(x: 100, y: 90, width: 801, height: 405),
            viewSize: screen.frame.size, contentSize: screen.frame.size)
        let still = try await ScreenCaptureScreenshotAdapter().captureRegion(
            displayID: id, rect: rect, pointPixelScale: scale, privacy: .init())
        guard still.width == 801 * Int(scale), still.height == 405 * Int(scale) else {
            throw Failure("Incorrect native screenshot dimensions")
        }
        try checkPattern(still)
        let selection = RegionSelection(displayID: id, rect: rect, pointPixelScale: scale)
        let config = try VideoCaptureProfile.regionConfiguration(
            selection: selection, privacy: .init())
        let expected =
            scale == 1
            ? CaptureOutputSize(width: 800, height: 404) : .init(width: 1602, height: 810)
        guard config.outputSize == expected else { throw Failure("Incorrect region plan") }
        print("Native screenshot", still.width, still.height)
        try await record(config, seconds: 3)
    }

    static func checkPattern(_ image: CGImage) throws {
        // Average the image to reject blank frames, an incorrect crop, or a missing test window.
        var rgba = [UInt8](repeating: 0, count: 4)
        let valid = rgba.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: .init(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard valid, rgba[2] > 160, rgba[0] < 130 else {
            throw Failure("Missing blue test pattern")
        }
    }

    // Use written presentation times. Scheduling delays can move wall-clock
    // progress samples across minute boundaries without losing any frames.
    static func checkCadence(_ asset: AVAsset, track: AVAssetTrack, seconds: Int, fps: Int) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { throw Failure("Cannot inspect video samples") }
        reader.add(output)
        guard reader.startReading() else { throw Failure("Cannot read movie") }
        var counts = Array(repeating: 0, count: (seconds + 59) / 60)
        var previous = -Double.infinity
        while let sample = output.copyNextSampleBuffer() {
            // AVAssetReader can emit empty markers at edit boundaries.
            guard sample.numSamples > 0 else { continue }
            let time = sample.presentationTimeStamp.seconds
            guard time.isFinite, time >= 0, time > previous else {
                throw Failure("Invalid video timing")
            }
            previous = time
            if time < Double(seconds) { counts[Int(time) / 60] += sample.numSamples }
        }
        guard reader.status == .completed else { throw Failure("Incomplete movie") }
        print("Frames written", counts.reduce(0, +), "per interval", counts)
        for (minute, count) in counts.enumerated() {
            let expected = fps * min(60, seconds - 60 * minute)
            guard count * 100 >= expected * 95 else {
                throw Failure(
                    "Insufficient encoded frames in interval \(minute + 1) (\(count) of \(expected))"
                )
            }
        }
    }

    static func report(_ sink: BoundedScreenCaptureSink, elapsed: Int) {
        let stats = sink.snapshot()[.screen]
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(
            "Seconds", elapsed, "written", stats.processed, "drops",
            stats.droppedForBackpressure + stats.droppedByProcessor, "peak queue",
            stats.highWatermark,
            "peak RSS MiB", usage.ru_maxrss / 1_048_576)
    }

    // A separate, real-time load test for the bounded queue and hardware writer.
    // It never fills gaps in a live capture or opens an SCStream.
    static func feedPattern(
        _ config: CaptureConfiguration, to sink: BoundedScreenCaptureSink, seconds: Int
    ) async throws {
        let stream = try ScreenCaptureStreamPlan(configuration: config).makeStreamConfiguration()
        let context = CIContext()
        let bounds = CGRect(x: 0, y: 0, width: stream.width, height: stream.height)
        let images: [CVPixelBuffer] = try (0..<4).map { index in
            var buffer: CVPixelBuffer?
            let attributes =
                [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
            guard
                CVPixelBufferCreate(
                    nil, stream.width, stream.height, stream.pixelFormat,
                    attributes, &buffer) == kCVReturnSuccess, let buffer
            else {
                throw Failure("Cannot allocate synthetic frame")
            }
            let stripe = CGRect(
                x: CGFloat(index) * bounds.width / 4, y: 0,
                width: bounds.width / 10, height: bounds.height)
            let image = CIImage(color: .yellow).cropped(to: stripe)
                .composited(over: CIImage(color: .blue).cropped(to: bounds))
            context.render(image, to: buffer)
            return buffer
        }
        let format = try CMVideoFormatDescription(imageBuffer: images[0])
        let fps = config.frameRate.rawValue
        let start = ContinuousClock.now
        for frame in 0..<(seconds * fps) {
            let pts = CMTime(value: Int64(frame), timescale: Int32(fps))
            try await Task.sleep(
                until: start + .seconds(pts.seconds), tolerance: .milliseconds(1),
                clock: .continuous)
            let timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: Int32(fps)),
                presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(
                imageBuffer: images[frame % images.count],
                formatDescription: format, sampleTiming: timing)
            sink.consume(
                .init(kind: .screen, timestamp: try .init(validating: pts), buffer: sample))
            if (frame + 1).isMultiple(of: 60 * fps) { report(sink, elapsed: (frame + 1) / fps) }
        }
        guard sink.snapshot()[.screen].received == seconds * fps,
            start.duration(to: .now) < .seconds(seconds + 1)
        else { throw Failure("Controlled input missed its real-time deadline") }
    }

    static func record(
        _ configuration: CaptureConfiguration, seconds: Int, controlled: Bool = false
    ) async throws {
        var config = configuration
        config.audio = .init(includeSystemAudio: false, includeMicrophone: false)
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetSegmentWriter(
            plan: SegmentWriterPlan(configuration: config),
            output: SegmentOutputSet(finalURLs: [.screen: url]))
        let limits = try MediaIngressConfiguration()
        let sink = BoundedScreenCaptureSink(configuration: limits, processor: writer)
        let fps = config.frameRate.rawValue
        print(
            "Starting", controlled ? "controlled" : "live", seconds, "seconds at", fps,
            "fps, highlights", config.highlightClicks)
        if controlled {
            try await feedPattern(config, to: sink, seconds: seconds)
        } else {
            let stream = try await ScreenCaptureKitStreamBuilder().prepare(
                configuration: config, sink: sink)
            try await stream.start()
            let start = ContinuousClock.now
            for elapsed in stride(from: min(seconds, 60), through: seconds, by: 60) {
                try await Task.sleep(
                    until: start + .seconds(elapsed), tolerance: .milliseconds(5),
                    clock: .continuous)
                report(sink, elapsed: elapsed)
            }
            try await stream.stop()
        }
        try await sink.finish()
        let stats = sink.snapshot()[.screen]
        guard case .finalized = try await writer.finish() else {
            throw Failure("No finalized frames")
        }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else {
            throw Failure("Expected one video track")
        }
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        let rate = try await track.load(.nominalFrameRate)
        print("Movie", size, "seconds", duration, "fps", rate)
        guard size == CGSize(width: config.outputSize.width, height: config.outputSize.height),
            abs(duration - Double(seconds)) < 1, stats.pending == 0,
            stats.highWatermark <= limits.screenCapacity
        else { throw Failure("Incorrect movie size, duration, or queue bounds") }
        if seconds >= 10 {
            try checkCadence(asset, track: track, seconds: seconds, fps: fps)
            guard stats.processed >= fps * seconds * 95 / 100,
                stats.droppedForBackpressure + stats.droppedByProcessor <= stats.received / 100
            else { throw Failure("Insufficient sustained throughput") }
        }
        let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero)
        try checkPattern(frame.image)
        print("PASS", seconds, "seconds", fps, "fps, highlights", config.highlightClicks)
    }
}
