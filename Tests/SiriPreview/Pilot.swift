import AppKit
import AppIntents
import RecordCore

// In this separate test application only the read-only status request can succeed.
// Neither the CLI bootstrap nor the capture controller or mailbox are started.
@main
@MainActor
enum DiscoveryApp {
    static func main() {
        guard Bundle.main.bundleIdentifier == "com.aindaco.record.siripilot" else { exit(1) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "RecordPilot"
        let label = NSTextField(labelWithString: "RecordPilot")
        label.setAccessibilityIdentifier("record.probe")
        label.frame = NSRect(x: 24, y: 42, width: 352, height: 28)
        window.contentView?.addSubview(label)
        window.center()
        window.makeKeyAndOrderFront(nil)
        var requests = 0
        let state = RecordingControl.Snapshot(phase: .idle)
        RecordingIntentBridge.handler = { request in
            requests += 1
            guard requests == 1, request.action == .status, request.mode == nil,
                (try? RecordingControl.effect(for: request.action, mode: request.mode, in: state))
                    == RecordingControl.Effect.none
            else {
                label.stringValue = "Unexpected or repeated request"
                return .init(id: request.id, snapshot: state, failure: .unsupported)
            }
            label.stringValue = "Status received once: idle"
            return .init(id: request.id, snapshot: state)
        }
        RecordAppShortcuts.updateAppShortcutParameters()
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(window) { app.run() }
    }
}
