import Foundation

public struct CaptureRect: Codable, Equatable, Sendable {
    /// Display-local coordinates in logical points.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    fileprivate var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
            && x >= 0 && y >= 0 && width > 0 && height > 0
    }
}

public enum CaptureSource: Codable, Equatable, Sendable {
    case display(id: UInt32)
    /// ScreenCaptureKit application filters are display-scoped.
    case application(bundleIdentifier: String, displayID: UInt32)
    case window(id: UInt32)
    case region(displayID: UInt32, rect: CaptureRect)
    /// A privacy-preserving source selected through the system content picker.
    /// Record keeps the selection style but never persists a window title.
    case systemSelection(style: CaptureSelectionStyle)
    /// A display selected through the system picker with a display-local crop.
    case systemRegion(rect: CaptureRect)
}

public enum CaptureSelectionStyle: String, Codable, Equatable, Sendable {
    case display
    case application
    case window
}

public struct CaptureOutputSize: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    fileprivate var isAtMost4K: Bool {
        width >= 16 && height >= 16
            && width <= 4_096 && height <= 4_096
            && width * height <= 4_096 * 2_160
    }

    /// Preserve aspect ratio while fitting Record's hardware-writer bound.
    /// Even dimensions avoid chroma-subsampling padding and copies.
    public static func boundedForCapture(pixelWidth: Int, pixelHeight: Int) -> Self? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let scale = min(
            1,
            min(4_096 / Double(pixelWidth), 2_160 / Double(pixelHeight))
        )
        let scaledWidth = max(16, Int((Double(pixelWidth) * scale).rounded(.down)))
        let scaledHeight = max(16, Int((Double(pixelHeight) * scale).rounded(.down)))
        return .init(
            width: scaledWidth - scaledWidth % 2,
            height: scaledHeight - scaledHeight % 2
        )
    }
}

public enum CaptureFrameRate: Int, Codable, CaseIterable, Sendable {
    case fps30 = 30
    case fps60 = 60
}

/// The pointer modes exposed in Settings cannot request clicks without a cursor.
public enum CapturePointerStyle: String, CaseIterable, Sendable {
    case hidden, visible, highlighted

    public func apply(to configuration: inout CaptureConfiguration) {
        configuration.showCursor = self != .hidden
        configuration.highlightClicks = self == .highlighted
    }
}

public struct CaptureAudioConfiguration: Codable, Equatable, Sendable {
    public var includeSystemAudio: Bool
    public var includeMicrophone: Bool
    public var microphoneDeviceID: String?

    public init(
        includeSystemAudio: Bool = true, includeMicrophone: Bool = true,
        microphoneDeviceID: String? = nil
    ) {
        self.includeSystemAudio = includeSystemAudio
        self.includeMicrophone = includeMicrophone
        self.microphoneDeviceID = microphoneDeviceID
    }
}

public struct CameraOverlayConfiguration: Codable, Equatable, Sendable {
    public enum Position: String, Codable, CaseIterable, Sendable {
        case topLeading
        case topTrailing
        case bottomLeading
        case bottomTrailing
    }

    public var deviceIdentifier: String
    public var position: Position
    /// Fraction of output width, constrained to 0.1 ... 0.5.
    public var widthFraction: Double

    public init(
        deviceIdentifier: String,
        position: Position = .bottomTrailing,
        widthFraction: Double = 0.2
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.position = position
        self.widthFraction = widthFraction
    }
}

/// Capture-only privacy protections. These settings never mutate system
/// preferences and automatically end when the ScreenCaptureKit stream stops.
public struct CapturePrivacyConfiguration: Codable, Equatable, Sendable {
    public var hideNotifications: Bool
    public var hideMenuBar: Bool
    public var hideDesktopItems: Bool

    public init(
        hideNotifications: Bool = true,
        hideMenuBar: Bool = true,
        hideDesktopItems: Bool = true
    ) {
        self.hideNotifications = hideNotifications
        self.hideMenuBar = hideMenuBar
        self.hideDesktopItems = hideDesktopItems
    }
}

public enum CapturePrivacyFeature: String, CaseIterable, Sendable {
    case notifications
    case menuBar
    case desktopItems
}

public struct CaptureConfiguration: Codable, Equatable, Sendable {
    public var source: CaptureSource
    public var outputSize: CaptureOutputSize
    public var frameRate: CaptureFrameRate
    public var showCursor: Bool
    public var highlightClicks: Bool
    public var audio: CaptureAudioConfiguration
    public var camera: CameraOverlayConfiguration?
    public var privacy: CapturePrivacyConfiguration

    public init(
        source: CaptureSource,
        outputSize: CaptureOutputSize,
        frameRate: CaptureFrameRate = .fps30,
        showCursor: Bool = true,
        highlightClicks: Bool = false,
        audio: CaptureAudioConfiguration = .init(),
        camera: CameraOverlayConfiguration? = nil,
        privacy: CapturePrivacyConfiguration = .init()
    ) {
        self.source = source
        self.outputSize = outputSize
        self.frameRate = frameRate
        self.showCursor = showCursor
        self.highlightClicks = highlightClicks
        self.audio = audio
        self.camera = camera
        self.privacy = privacy
    }

    private enum CodingKeys: String, CodingKey {
        case source
        case outputSize
        case frameRate
        case showCursor
        case highlightClicks
        case audio
        case camera
        case privacy
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(CaptureSource.self, forKey: .source)
        outputSize = try container.decode(CaptureOutputSize.self, forKey: .outputSize)
        frameRate = try container.decode(CaptureFrameRate.self, forKey: .frameRate)
        showCursor = try container.decode(Bool.self, forKey: .showCursor)
        highlightClicks = try container.decode(Bool.self, forKey: .highlightClicks)
        audio = try container.decode(CaptureAudioConfiguration.self, forKey: .audio)
        camera = try container.decodeIfPresent(CameraOverlayConfiguration.self, forKey: .camera)
        privacy =
            try container.decodeIfPresent(CapturePrivacyConfiguration.self, forKey: .privacy)
            ?? .init()
    }

    public func validate() throws {
        guard outputSize.isAtMost4K else {
            throw ValidationError.invalidOutputSize(outputSize)
        }
        guard outputSize.width.isMultiple(of: 2), outputSize.height.isMultiple(of: 2) else {
            throw ValidationError.outputDimensionsMustBeEven(outputSize)
        }
        switch source {
        case .display(let id), .window(let id):
            guard id > 0 else { throw ValidationError.invalidSourceIdentifier }
        case .application(let bundleIdentifier, let displayID):
            let trimmedIdentifier = bundleIdentifier.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard displayID > 0,
                !trimmedIdentifier.isEmpty,
                bundleIdentifier == trimmedIdentifier
            else {
                throw ValidationError.invalidSourceIdentifier
            }
        case .region(let displayID, let rect):
            guard displayID > 0, rect.isValid else {
                throw ValidationError.invalidRegion
            }
        case .systemSelection:
            break
        case .systemRegion(let rect):
            guard rect.isValid else {
                throw ValidationError.invalidRegion
            }
        }
        guard !highlightClicks || showCursor else {
            throw ValidationError.clickHighlightRequiresCursor
        }
        if let camera {
            guard !camera.deviceIdentifier.isEmpty else {
                throw ValidationError.invalidCameraIdentifier
            }
            guard camera.widthFraction.isFinite,
                (0.1...0.5).contains(camera.widthFraction)
            else {
                throw ValidationError.invalidCameraWidthFraction(camera.widthFraction)
            }
        }
    }

    public enum ValidationError: Error, Equatable {
        case invalidOutputSize(CaptureOutputSize)
        case outputDimensionsMustBeEven(CaptureOutputSize)
        case invalidSourceIdentifier
        case invalidRegion
        case clickHighlightRequiresCursor
        case invalidCameraIdentifier
        case invalidCameraWidthFraction(Double)
    }
}
