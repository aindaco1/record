import Foundation
import RecordCore

enum ScreenCaptureSourcePreference: String, CaseIterable, Sendable {
    case mainDisplay
    case systemPicker
    case region

    var displayName: String {
        switch self {
        case .mainDisplay: L10n.text("Main Display")
        case .systemPicker: L10n.text("Display, Application, or Window…")
        case .region: L10n.text("Custom Region…")
        }
    }
}

extension CaptureFrameRate {
    var displayName: String { "\(rawValue) fps" }
}

extension CapturePointerStyle {
    var displayName: String {
        switch self {
        case .hidden: L10n.text("Hidden")
        case .visible: L10n.text("Visible")
        case .highlighted: L10n.text("Visible with click highlights")
        }
    }
}

/// Persists capture choices only. The selected application's name,
/// window title, display identifier, and region never enter preferences.
final class ScreenCaptureSourcePreferences {
    private static let defaultKey = "screenCaptureSourcePreference"
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    var selected: ScreenCaptureSourcePreference {
        get {
            defaults.string(forKey: key)
                .flatMap(ScreenCaptureSourcePreference.init(rawValue:)) ?? .mainDisplay
        }
        set { defaults.set(newValue.rawValue, forKey: key) }
    }

    var frameRate: CaptureFrameRate {
        get {
            (defaults.object(forKey: key + ".frameRate") as? Int)
                .flatMap(CaptureFrameRate.init(rawValue:)) ?? .fps30
        }
        set { defaults.set(newValue.rawValue, forKey: key + ".frameRate") }
    }

    var pointer: CapturePointerStyle {
        get {
            defaults.string(forKey: key + ".pointer")
                .flatMap(CapturePointerStyle.init(rawValue:)) ?? .visible
        }
        set { defaults.set(newValue.rawValue, forKey: key + ".pointer") }
    }

    var showAreaDimensions: Bool {
        get { defaults.object(forKey: key + ".showAreaDimensions") as? Bool ?? true }
        set { defaults.set(newValue, forKey: key + ".showAreaDimensions") }
    }

    func applyVideoOptions(to configuration: inout CaptureConfiguration) {
        configuration.frameRate = frameRate
        pointer.apply(to: &configuration)
    }
}
