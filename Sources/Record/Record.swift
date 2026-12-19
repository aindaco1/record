import AppKit
import ArgumentParser
import CoreServices
import Foundation
import RecordCapture
import RecordCore
import RecordMedia
import UniformTypeIdentifiers

@main
struct RecordCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record",
        abstract:
            "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [
            Run.self, Doctor.self, InspectSession.self, TranscribeFiles.self, ControlRecording.self,
        ],
        defaultSubcommand: Run.self
    )
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the menu-bar daemon (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        FluidAudioOfflinePolicy.enforce()
        // Keep AppKit's run loop outside a Swift-concurrency job so queued
        // MainActor work (capture, import, progress) can execute normally.
        try MainActor.assumeIsolated { try runMain() }
    }

    @MainActor
    private func runMain() throws {
        let root = Config.resolveRoot(cliOverride: out)
        let screenshotPreferences = ScreenshotPreferences()
        screenshotPreferences.prepareForLaunch(recordingsRoot: root)

        // Non-blocking: permissions prompt on first recording, so warnings at
        // startup are informational, not fatal.
        let checks = DoctorReport.run(recordingsRoot: root)
        if !DoctorReport.allOK(checks) {
            FileHandle.standardError.write(Data("startup checks failed:\n".utf8))
            DoctorReport.print(checks)
            throw ExitCode(1)
        }

        let commandServer = try RecordingControlServer()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = AppController(root: root, screenshotPreferences: screenshotPreferences)
        controller.commandServer = commandServer
        let applicationDelegate = RecordApplicationDelegate(controller: controller)
        app.delegate = applicationDelegate
        try commandServer.start { [weak controller] request in
            controller?.performRecordingCommand(request, interactive: false)
                ?? .init(id: request.id, snapshot: .init(phase: .idle), failure: .unavailable)
        }
        RecordingIntentBridge.handler = { [weak controller] request in
            controller?.performRecordingCommand(request, interactive: true)
                ?? .init(id: request.id, snapshot: .init(phase: .idle), failure: .unavailable)
        }
        #if SIRI_PREVIEW && os(macOS) && arch(arm64) && compiler(>=6.4) && canImport(AppIntents, _version: 301.2.12.2)
            if #available(macOS 27.3, *) { MarkKeeperIntent.owner = controller }
        #endif
        RecordAppShortcuts.updateAppShortcutParameters()

        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            FileHandle.standardError.write(Data("\nshutting down\n".utf8))
            MainActor.assumeIsolated { controller.shutdown() }
        }
        sigint.resume()
        signal(SIGINT, SIG_IGN)

        FileHandle.standardError.write(
            Data(
                "Record up · recordings → \(root.path) · ^C to quit\n".utf8
            ))
        withExtendedLifetime((applicationDelegate, commandServer)) {
            app.run()
        }
    }
}

@MainActor
final class RecordApplicationDelegate: NSObject, NSApplicationDelegate {
    private weak var controller: AppController?

    init(controller: AppController) {
        self.controller = controller
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller?.prepareNotifications()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
        -> Bool
    {
        controller?.showSettings()
        return true
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        if controller?.handleTerminationRequest(
            appleEvent: NSAppleEventManager.shared().currentAppleEvent
        ) == true {
            return .terminateCancel
        }
        return controller?.prepareForTermination() == false
            ? .terminateCancel
            : .terminateNow
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and recordings folder."
    )

    func run() throws {
        FluidAudioOfflinePolicy.enforce()
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    weak var commandServer: RecordingControlServer?
    private enum ActiveRecording {
        case audio(RecordingSession)
        case video(VideoRecordingSession)

        var startedAt: Date {
            switch self {
            case .audio(let session): session.startedAt
            case .video(let session): session.startedAt
            }
        }

        var mode: RecordingMode {
            switch self {
            case .audio(let session): session.purpose == .dictation ? .dictation : .audioOnly
            case .video: .screen
            }
        }
    }

    private enum SessionPublicationResult: Sendable {
        case exported(FinishedSessionExport, cleanupWarning: String?)
        case exportFailed(String)
    }

    private let root: URL
    private let menuBar = MenuBarController()
    private let accessibilityAnnouncements = AccessibilityAnnouncements()
    private lazy var recentSessions = RecentSessionsViewController()
    private lazy var modelSetupWindow = ModelSetupWindowController()
    private var audioImportTask: Task<Void, Never>?
    private var modelSetupTask: Task<Void, Never>?
    private let updateController = AppUpdateController()
    private var diagnosticEvents: [RecordDiagnosticReport.Event] = [.launch]
    private lazy var diagnostics = RecordDiagnostics(
        setBusy: { [weak self] in self?.updateController.reportSubmissionInProgress = $0 },
        snapshot: { [unowned self] in self.diagnosticSnapshot() }
    )
    private lazy var diagnosticsWindow = DiagnosticsWindowController(model: diagnostics)
    private let launchAtLoginController = LaunchAtLoginController()
    private let notifications: RecordNotificationCenter
    private let transcription: TranscriptionCoordinator
    private let recordingPermission: RecordingPermissionController
    private let pendingRecordingIntentStore: PendingRecordingIntentStore
    private let pendingScreenshotIntentStore: PendingScreenshotIntentStore
    private let exportDirectoryAccess = ExportDirectoryAccess()
    private let capturePrivacyPreferences = CapturePrivacyPreferences()
    private let audioPreferences = RecordingAudioPreferences()
    private let audioDeviceMonitor = AudioInputDeviceMonitor()
    private lazy var recordingPanel = RecordingPanelController()
    private var requestedRecordingMode: RecordingMode?
    private var recordingAudio = CaptureAudioConfiguration()
    private lazy var dictationPreview = DictationPreviewController()
    private var selectedMicrophoneRecovery = SelectedMicrophoneRecovery()
    private let recordingNamePreferences = RecordingNamePreferences()
    private let screenCaptureSourcePreferences = ScreenCaptureSourcePreferences()
    private let systemScreenCapturePicker = SystemScreenCapturePicker()
    private let regionSelectionController = RegionSelectionController()
    private let screenshotPreferences: ScreenshotPreferences
    private let screenshotShortcutRegistrar = GlobalScreenshotShortcutRegistrar()
    private lazy var screenshotCaptureCoordinator = ScreenshotCaptureCoordinator(
        picker: systemScreenCapturePicker,
        regionSelector: regionSelectionController
    )
    private lazy var settingsController = SettingsWindowController(
        screenshotPreferences: screenshotPreferences, sessions: recentSessions
    )
    private var exportDirectoryLease: ExportDirectoryLease?
    private var activeRecording: ActiveRecording?
    private var ticker: Timer?
    private var audioStopTask: Task<Void, Never>?
    private var videoStartTask: Task<Void, Never>?
    private var videoRotationTask: Task<Void, Never>?
    private var videoStopTask: Task<Void, Never>?
    private var sessionPublishTask: Task<Void, Never>?
    private var recentRecordingRefreshTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var pendingPermissionStop = false
    private var screenshotCaptureTask: Task<Void, Never>?
    private var pendingScreenshotPermission: ScreenshotCaptureKind?
    private var permissionFlow = RecordingPermissionFlowState()
    private var pendingVideoStop = false
    private var videoPaused = false
    private var videoElapsedClock = RecordingElapsedClock()
    private var quitAfterStop = false
    private var recordingExportName: String?
    private var lastFinishedVideoURL: URL?
    private var lastFinishedRecordingDirectory: URL?
    private var presentedMissingModelPrompt = false
    private var modelSetupInProgress = false

    init(
        root: URL,
        screenshotPreferences: ScreenshotPreferences,
        recordingPermission: RecordingPermissionController =
            RecordingPermissionController(),
        pendingRecordingIntentStore: PendingRecordingIntentStore =
            PendingRecordingIntentStore(),
        pendingScreenshotIntentStore: PendingScreenshotIntentStore =
            PendingScreenshotIntentStore()
    ) {
        self.root = root
        self.screenshotPreferences = screenshotPreferences
        self.recordingPermission = recordingPermission
        self.pendingRecordingIntentStore = pendingRecordingIntentStore
        self.pendingScreenshotIntentStore = pendingScreenshotIntentStore
        let recordingToResume = pendingRecordingIntentStore.consume()
        let screenshotToResume = pendingScreenshotIntentStore.consume()
        let notifications = RecordNotificationCenter(recordingsRoot: root)
        self.notifications = notifications
        transcription = TranscriptionCoordinator { notification in
            notifications.post(notification)
        }
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onRecordingPresentation = { [weak self] presentation in
            guard let self else { return }
            self.accessibilityAnnouncements.update(presentation)
            self.recordingPanel.render(
                presentation,
                enabled: self.audioPreferences.showsPanel
                    || self.requestedRecordingMode == .dictation)
            if presentation == .idle,
                self.selectedMicrophoneRecovery.handle(.recordingPreserved) == .offerInput,
                !self.quitAfterStop
            {
                DispatchQueue.main.async { [weak self] in
                    self?.offerAnotherMicrophone(afterRecording: true)
                }
            }
        }
        dictationPreview.onShowSessions = { [weak self] in self?.showRecentSessions() }
        menuBar.onDictation = { [weak self] in self?.toggleDictation() }
        settingsController.onStartDictation = { [weak self] in self?.toggleDictation() }
        recordingPanel.onStop = { [weak self] in self?.stopSession() }
        recordingPanel.onPauseResume = { [weak self] in self?.toggleVideoPause() }
        audioDeviceMonitor.start { [weak self] in self?.audioDevicesChanged() }
        settingsController.onAudioPreferencesChanged = { [weak self] in
            guard let self else { return }
            if !self.audioPreferences.showsPanel { self.recordingPanel.close() }
        }
        menuBar.onCaptureScreenshot = { [weak self] in self?.requestScreenshot($0) }
        menuBar.onShowSettings = { [weak self] in
            self?.showSettings()
        }
        menuBar.onStartAudioOnly = { [weak self] in
            self?.requestRecording(.audioOnly)
        }
        menuBar.onPauseResume = { [weak self] in self?.toggleVideoPause() }
        menuBar.onSelectScreenSource = { [weak self] in
            self?.selectScreenCaptureSource($0)
        }
        menuBar.onOpenLastVideoInGifski = { [weak self] in self?.openLastVideoInGifski() }
        menuBar.onRetryTranscription = { [weak self] in self?.retryTranscription() }
        menuBar.onOpenRecoveryFolder = { [weak self] in self?.openRecoveryFolder() }
        menuBar.onOpenLastRecording = { [weak self] in self?.openLastRecording() }
        menuBar.onShowReadiness = { [weak self] in self?.showSettings(section: .recording) }
        settingsController.onRefreshReadiness = { [unowned self] mode in
            RecordingReadiness(
                hasSaveFolder: self.exportDirectoryLease != nil,
                audio: self.audioPreferences.configuration, screenRecording: mode == .screen,
                microphoneGranted: SystemMicrophonePermissionProvider().state == .authorized,
                screenGranted: self.recordingPermission.isScreenCaptureGranted,
                inputTested: UserDefaults.standard.string(forKey: "recording.testedInput")
                    == (self.audioPreferences.microphoneUID ?? "default"),
                modelInstalled: Config.transcriptionSelection().engine == .parakeet
                    ? ParakeetModelInstaller.isInstalled(.v3)
                    : MacWhisperExecutable.resolve(configuredPath: Config.transcriptionExecutable())
                        != nil)
        }
        settingsController.onSelectScreenSource = { [weak self] in
            self?.selectScreenCaptureSource($0)
        }
        settingsController.onStartRecording = { [weak self] in self?.requestRecording($0) }
        settingsController.onCheckPermissions = { [weak self] mode in
            guard let self, self.activeRecording == nil, self.permissionTask == nil,
                self.videoStartTask == nil, self.sessionPublishTask == nil
            else { return }
            self.settingsController.updateInteractionAvailability(
                .init(destinationSelectionEnabled: false, capturePrivacyEnabled: false))
            self.permissionTask = Task { [weak self] in
                guard let self else { return }
                let result = await self.recordingPermission.prepare(
                    for: mode, audio: self.audioPreferences.configuration)
                self.permissionTask = nil
                self.pendingPermissionStop = false
                if !Task.isCancelled {
                    switch result {
                    case .ready: break
                    case .needsSettings(let blocker), .waitingForRestart(let blocker):
                        _ = self.recordingPermission.presentSettingsRequired(for: blocker)
                    }
                }
                // Setup does not retain a live tap or begin capture.
                _ = self.recordingPermission.takePreparedSystemAudioTap()
                self.settingsController.refreshReadiness()
                self.menuBar.update(recording: false, elapsed: nil)
                self.refreshSettingsInteractionAvailability()
            }
        }
        modelSetupWindow.onCancel = { [weak self] in self?.modelSetupTask?.cancel() }
        menuBar.onShowRecentSessions = { [weak self] in self?.showRecentSessions() }
        recentSessions.onImport = { [weak self] in self?.importAudioFiles() }
        recentSessions.onRetry = { [weak self] directory, lease in
            Task { await self?.transcription.retry(directory, retaining: lease) }
        }
        recentSessions.onApplyVocabulary = { [weak self] directory, lease in
            Task {
                defer { withExtendedLifetime(lease) {} }
                do {
                    try await self?.transcription.applyVocabulary(to: directory)
                    self?.recentSessions.refresh()
                } catch {
                    self?.recentSessions.showMessage(
                        L10n.text(
                            "Couldn’t apply vocabulary. Wait for transcription to finish and try again."
                        ))
                }
            }
        }
        recentSessions.onDefer = { [weak self] directory in
            Task {
                do { try await self?.transcription.deferSession(directory) } catch {
                    self?.postNotification(
                        title: L10n.text("Couldn’t defer transcription"),
                        body:
                            L10n.text(
                                "The recording is preserved. Try again after the current track finishes."
                            ),
                        directory: directory)
                }
            }
        }
        menuBar.onShowDiagnostics = { [weak self] in self?.diagnosticsWindow.show() }
        settingsController.onSectionChanged = { [weak self] section in
            guard let self, section == .sessions else { return }
            self.recentSessions.update(
                roots: self.recentRecordingRoots, retaining: self.exportDirectoryLease)
        }
        settingsController.onShowDiagnostics = { [weak self] in self?.diagnosticsWindow.show() }
        menuBar.onCheckForUpdates = { [weak self] in self?.checkForUpdates() }
        menuBar.onSettingsInteractionAvailabilityChanged = { [weak self] _ in
            self?.refreshSettingsInteractionAvailability()
        }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        screenshotShortcutRegistrar.onRecording = { [weak self] action in
            guard let self else { return }
            switch action {
            case .screen, .audio:
                let mode: RecordingMode = action == .screen ? .screen : .audioOnly
                if self.activeRecording?.mode == mode {
                    self.stopSession()
                } else if self.activeRecording == nil {
                    self.requestRecording(mode)
                }
            case .dictation: self.toggleDictation()
            case .pauseResume: self.toggleVideoPause()
            }
        }
        settingsController.onRecordingShortcutsChanged = { [weak self] in
            self?.refreshRecordingShortcuts()
        }
        refreshRecordingShortcuts()
        screenshotShortcutRegistrar.onCapture = { [weak self] in
            self?.requestScreenshot($0)
        }
        settingsController.onChooseExportFolder = { [weak self] in
            self?.chooseExportFolder()
        }
        settingsController.onScreenshotPreferencesChanged = { [weak self] in
            self?.refreshScreenshotPreferences()
        }
        settingsController.onToggleCapturePrivacy = { [weak self] in
            self?.toggleCapturePrivacy($0)
        }
        settingsController.onToggleLaunchAtLogin = { [weak self] in
            self?.toggleLaunchAtLogin()
        }
        settingsController.onToggleRecordingName = { [weak self] in
            self?.toggleRecordingName()
        }
        settingsController.onUpdateRecordingNameTemplate = { [weak self] template in
            guard let self else { return }
            // The field validates first; preferences remain the final policy boundary.
            try? self.recordingNamePreferences.setTemplate(template)
        }
        settingsController.onSelectSpeechLanguage = { [weak self] language in
            TranscriptionPreferences.setLanguage(language)
            self?.refreshTranscriptionSettings()
        }
        settingsController.onSelectTranscriptionEngine = { [weak self] in
            self?.selectTranscriptionEngine($0)
        }
        settingsController.onToggleTranscriptRefinement = { [weak self] in
            self?.toggleTranscriptRefinement()
        }
        settingsController.onSetUpParakeetModel = { [weak self] in
            self?.presentParakeetModelSetup()
        }
        menuBar.update(recording: false, elapsed: nil)
        settingsController.updateInteractionAvailability(
            menuBar.settingsInteractionAvailability
        )
        menuBar.updateScreenCaptureSource(screenCaptureSourcePreferences.selected)
        menuBar.updateLastRecording(available: false)
        refreshCapturePrivacySettings()
        refreshRecordingNameSettings()
        refreshGifskiMenu()
        refreshTranscriptionSettings()
        refreshLaunchAtLoginSettings()
        restoreExportFolderAccess()
        refreshScreenshotPreferences()
        refreshRecentRecordingMenu()
        let restoredExportLease = exportDirectoryLease

        Task { [transcription, root, self] in
            await transcription.setStatusHandler { [weak controller = self] status in
                Task { @MainActor [controller] in
                    controller?.showTranscription(status)
                }
            }
            await transcription.resumePending(
                recoveryRoot: root, exportDirectory: restoredExportLease)
            refreshRecentRecordingMenu()
        }

        if recordingToResume == nil, screenshotToResume == nil, exportDirectoryLease == nil,
            !UserDefaults.standard.bool(forKey: "recording.checklistDismissed")
        {
            DispatchQueue.main.async { [weak self] in self?.showSettings(section: .recording) }
        }
        if let recordingToResume {
            DispatchQueue.main.async { [weak self] in
                self?.requestRecording(recordingToResume, resumingAfterRestart: true)
            }
        }
        if let screenshotToResume {
            DispatchQueue.main.async { [weak self] in
                self?.requestScreenshot(screenshotToResume, resumingAfterRestart: true)
            }
        }
    }

    /// Request notification access after launch, before the first completed
    /// recording needs to publish a ready event.
    func prepareNotifications() {
        Task { [notifications] in
            await notifications.prepareAuthorization()
        }
        presentMissingParakeetModelIfNeeded()
    }

    /// Stop any live session cleanly (finalizing files) and exit.
    func shutdown() {
        quitAfterStop = true
        screenshotCaptureTask?.cancel()
        audioImportTask?.cancel()
        if activeRecording == nil, let videoStartTask {
            videoStartTask.cancel()
            self.videoStartTask = nil
            menuBar.update(recording: false, elapsed: nil)
        }
        guard
            activeRecording != nil || sessionPublishTask != nil || videoRotationTask != nil
                || screenshotCaptureTask != nil || audioImportTask != nil
        else {
            NSApp.terminate(nil)
            return
        }
        if activeRecording != nil {
            stopSession()
        }
    }

    /// Route every termination request through the same finalization path as
    /// the Quit menu. This also protects an active capture if an updater asks
    /// Record to relaunch after installing a signed release.
    func prepareForTermination() -> Bool {
        guard
            activeRecording != nil || sessionPublishTask != nil || videoStartTask != nil
                || videoRotationTask != nil || screenshotCaptureTask != nil
                || audioImportTask != nil
        else {
            return true
        }
        shutdown()
        return false
    }

    private func toggle() {
        if activeRecording == nil {
            requestRecording(.screen)
        } else {
            stopSession()
        }
    }

    private func requestScreenshot(
        _ kind: ScreenshotCaptureKind,
        resumingAfterRestart: Bool = false
    ) {
        guard screenshotCaptureTask == nil,
            permissionTask == nil,
            videoStartTask == nil
        else { return }

        ensureExportFolderAccess()
        guard let exportDirectoryLease else { return }
        let exportDirectory = exportDirectoryLease.url

        // Apple's private picker authorizes its explicit window/application
        // selection for the capture session. Avoid asking for broad display
        // access before presenting that privacy-preserving path.
        guard kind.requiresDirectScreenCaptureAccess else {
            pendingScreenshotPermission = nil
            beginScreenshotCapture(kind, exportDirectoryLease: exportDirectoryLease)
            return
        }

        // macOS may terminate the process when Screen Recording access changes.
        // Never let that privacy handoff interrupt an audio-only recording;
        // once permission already exists, screenshots remain available during
        // every recording mode.
        if activeRecording != nil, !recordingPermission.isScreenCaptureGranted {
            postNotification(
                title: L10n.text("Screen access needed for screenshots"),
                body:
                    L10n.text(
                        "Stop the current recording, take one screenshot to grant access, then try again."
                    ),
                directory: exportDirectory
            )
            return
        }

        if pendingScreenshotPermission == kind, !resumingAfterRestart {
            restart(resumingScreenshot: kind)
            return
        }

        let preparation = recordingPermission.prepareForDirectScreenshot()
        switch preparation {
        case .ready:
            pendingScreenshotPermission = nil
            beginScreenshotCapture(kind, exportDirectoryLease: exportDirectoryLease)
        case .waitingForRestart(let blocker):
            pendingScreenshotPermission = kind
            if resumingAfterRestart,
                !recordingPermission.presentSettingsRequired(for: blocker)
            {
                pendingScreenshotPermission = nil
            }
        case .needsSettings(let blocker):
            pendingScreenshotPermission = kind
            if !recordingPermission.presentSettingsRequired(for: blocker) {
                pendingScreenshotPermission = nil
            }
        }
    }

    private func beginScreenshotCapture(
        _ kind: ScreenshotCaptureKind,
        exportDirectoryLease: ExportDirectoryLease
    ) {
        let retainedExportDirectoryLease = exportDirectoryLease
        let format = screenshotPreferences.format
        let jpegQuality = screenshotPreferences.jpegQuality
        let playShutterSound = screenshotPreferences.playShutterSound
        let recordingIsActive = activeRecording != nil
        let privacy = capturePrivacyPreferences.configuration
        menuBar.updateScreenshotCaptureAvailable(false)

        screenshotCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let exportDirectory = retainedExportDirectoryLease.url
            do {
                let output = try await self.screenshotCaptureCoordinator.capture(
                    kind: kind,
                    privacy: privacy,
                    format: format,
                    jpegQuality: jpegQuality,
                    exportDirectory: exportDirectory,
                    playShutterSound: playShutterSound,
                    recordingIsActive: recordingIsActive
                )
                if Task.isCancelled {
                    self.screenshotCaptureTask = nil
                    self.menuBar.updateScreenshotCaptureAvailable(true)
                    self.terminateIfRequested()
                    return
                }
                self.finishScreenshotCapture(output, exportDirectory: exportDirectory)
            } catch {
                if !Self.isSourceSelectionCancellation(error) {
                    self.recordDiagnosticEvent(.screenshotFailed)
                    FileHandle.standardError.write(
                        Data("screenshot capture failed: \(error)\n".utf8)
                    )
                    self.postNotification(
                        title: L10n.text("Screenshot capture failed"),
                        body: L10n.text(
                            "No screenshot was saved or copied. Try the capture again."),
                        directory: exportDirectory
                    )
                }
                self.screenshotCaptureTask = nil
                self.menuBar.updateScreenshotCaptureAvailable(true)
                self.terminateIfRequested()
            }
        }
    }

    private func finishScreenshotCapture(
        _ output: ScreenshotCaptureOutput,
        exportDirectory: URL
    ) {
        screenshotCaptureTask = nil
        menuBar.updateScreenshotCaptureAvailable(true)

        if output.isCompleteSuccess {
            recordDiagnosticEvent(.screenshotSaved)
            menuBar.flashScreenshotSuccess()
        } else if output.savedURL != nil {
            postNotification(
                title: L10n.text("Screenshot saved, clipboard unavailable"),
                body: L10n.text(
                    "The image is safe in the export folder. Copy it from Finder if needed."),
                directory: exportDirectory
            )
        } else if output.copiedToClipboard {
            postNotification(
                title: L10n.text("Screenshot copied, save failed"),
                body: L10n.text(
                    "Paste the image now to preserve it, then check the export folder."),
                directory: exportDirectory
            )
        } else {
            postNotification(
                title: L10n.text("Screenshot couldn’t be saved or copied"),
                body: L10n.text("Check the export folder and try the capture again."),
                directory: exportDirectory
            )
        }
        if let saveFailure = output.saveFailure {
            FileHandle.standardError.write(Data("screenshot save failed: \(saveFailure)\n".utf8))
        }
        if let clipboardFailure = output.clipboardFailure {
            FileHandle.standardError.write(
                Data("screenshot clipboard failed: \(clipboardFailure)\n".utf8)
            )
        }
        terminateIfRequested()
    }

    private func recordDiagnosticEvent(_ event: RecordDiagnosticReport.Event) {
        diagnosticEvents.append(event)
        diagnosticEvents = Array(diagnosticEvents.suffix(20))
    }

    private func diagnosticSnapshot() -> RecordDiagnosticReport {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let activity: RecordDiagnosticReport.Activity
        if videoPaused {
            activity = .paused
        } else if let activeRecording {
            activity = activeRecording.mode == .screen ? .screenRecording : .audioRecording
        } else if permissionTask != nil || videoStartTask != nil || sessionPublishTask != nil
            || screenshotCaptureTask != nil || audioImportTask != nil
        {
            activity = .busy
        } else {
            activity = .idle
        }
        return RecordDiagnosticReport(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String ?? "0",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
            operatingSystem: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            state: .init(
                activity: activity,
                screenSource: RecordDiagnosticReport.Source(
                    rawValue: screenCaptureSourcePreferences.selected.rawValue) ?? .mainDisplay,
                transcription: Config.transcriptionEnabled()
                    ? (Config.transcriptionSelection().engine == .parakeet
                        ? .parakeet : .macwhisper) : .disabled,
                transcriptCleanup: Config.refineTranscriptWithAppleIntelligence(),
                modelSetupInProgress: modelSetupInProgress, events: diagnosticEvents)
        )
    }

    private func refreshSettingsInteractionAvailability() {
        settingsController.updateInteractionAvailability(
            permissionTask == nil
                ? menuBar.settingsInteractionAvailability
                : .init(destinationSelectionEnabled: false, capturePrivacyEnabled: false))
    }

    func showSettings(section: SettingsWindowController.Section? = nil) {
        refreshSettingsInteractionAvailability()
        refreshCapturePrivacySettings()
        refreshRecordingNameSettings()
        refreshTranscriptionSettings()
        refreshLaunchAtLoginSettings()
        settingsController.updateScreenSource(screenCaptureSourcePreferences.selected)
        if let section { settingsController.select(section: section) }
        settingsController.show(
            exportDirectory: exportDirectoryLease?.url
                ?? exportDirectoryAccess.suggestedDirectory
        )
    }

    private func refreshScreenshotPreferences() {
        let shortcuts = screenshotPreferences.shortcuts
        menuBar.updateScreenshotShortcuts(shortcuts)
        let failures = screenshotShortcutRegistrar.apply(shortcuts)
        settingsController.showShortcutRegistrationFailures(failures)
        if !failures.isEmpty {
            recordDiagnosticEvent(.shortcutUnavailable)
            let detail = failures.map {
                "\($0.kind.rawValue)=\($0.status)"
            }.joined(separator: ", ")
            FileHandle.standardError.write(
                Data("screenshot shortcut registration failed: \(detail)\n".utf8)
            )
        }
    }

    private func refreshRecordingShortcuts() {
        settingsController.updateRecordingShortcutFailures(
            screenshotShortcutRegistrar.applyRecording(RecordingShortcuts()))
    }

    #if SIRI_PREVIEW && os(macOS) && arch(arm64) && compiler(>=6.4) && canImport(AppIntents, _version: 301.2.12.2)
        func markKeeper() throws {
            guard controlSnapshot.phase == .recording, let activeRecording,
                activeRecording.mode != .dictation
            else { throw RecordingControlMailbox.MailboxError.unavailable }
            switch activeRecording {
            case .audio(let session):
                try TakeMarkers.mark(
                    in: session.dir, elapsed: Date().timeIntervalSince(session.startedAt))
            case .video(let session):
                try TakeMarkers.mark(
                    in: session.dir, elapsed: videoElapsedClock.elapsed(at: Date()))
            }
        }

        func inputActivity() async -> String? {
            guard controlSnapshot.phase == .recording, let activeRecording else { return nil }
            let levels: (microphone: Double, system: Double)
            switch activeRecording {
            case .audio(let session): levels = session.audioLevels
            case .video(let session):
                levels = await session.audioLevels()
                guard case .video(let current) = self.activeRecording, session.id == current.id,
                    controlSnapshot.phase == .recording
                else { return nil }
            }
            let (mic, system) = Self.inputMessages(
                levels, microphone: recordingAudio.includeMicrophone,
                computer: recordingAudio.includeSystemAudio)
            return L10n.text(mic) + ". " + L10n.text(system) + "."
        }

        static func inputMessages(
            _ levels: (microphone: Double, system: Double),
            microphone: Bool, computer: Bool
        ) -> (String, String) {
            let mic =
                microphone
                ? (levels.microphone > 0 ? "Microphone active" : "Microphone quiet")
                : "Microphone off"
            let system =
                computer
                ? (levels.system > 0 ? "System audio active" : "System audio quiet")
                : "System audio off"
            return (mic, system)
        }
    #endif

    private var controlSnapshot: RecordingControl.Snapshot {
        let mode = activeRecording?.mode.controlMode ?? requestedRecordingMode?.controlMode
        if sessionPublishTask != nil { return .init(phase: .saving, mode: mode) }
        if audioStopTask != nil || videoStopTask != nil || pendingVideoStop || pendingPermissionStop
        {
            return .init(phase: .stopping, mode: mode)
        }
        if permissionTask != nil || videoStartTask != nil || permissionFlow.pendingMode != nil {
            return .init(phase: .preparing, mode: mode)
        }
        if videoRotationTask != nil {
            return .init(phase: videoPaused ? .resuming : .pausing, mode: mode)
        }
        if activeRecording != nil {
            return .init(phase: videoPaused ? .paused : .recording, mode: mode)
        }
        return .init(phase: .idle)
    }

    func performRecordingCommand(
        _ request: RecordingControl.Request, interactive: Bool
    ) -> RecordingControl.Response {
        do {
            let effect = try RecordingControl.effect(
                for: request.action, mode: request.mode, in: controlSnapshot)
            switch effect {
            case .none: break
            case .start(let mode):
                let recordingMode: RecordingMode =
                    switch mode {
                    case .screen: .screen
                    case .audio: .audioOnly
                    case .dictation: .dictation
                    }
                guard !quitAfterStop, screenshotCaptureTask == nil else {
                    throw RecordingControl.Failure.busy
                }
                if mode == .dictation {
                    guard !dictationPreview.isProcessing else {
                        throw RecordingControl.Failure.busy
                    }
                    guard dictationModelIsReady else {
                        throw RecordingControl.Failure.setupRequired
                    }
                }
                if !interactive {
                    let audio = audioConfiguration(for: recordingMode)
                    guard exportDirectoryLease != nil,
                        MicrophoneSelectionPolicy.isAvailable(
                            audio, deviceIDs: Set(AudioInputDevices.available().map(\.uid))),
                        !audio.includeMicrophone
                            || SystemMicrophonePermissionProvider().state == .authorized,
                        !(mode == .screen || audio.includeSystemAudio)
                            || recordingPermission.isScreenCaptureGranted,
                        mode != .screen || screenCaptureSourcePreferences.selected == .mainDisplay
                    else { throw RecordingControl.Failure.setupRequired }
                }
                requestRecording(recordingMode)
                guard controlSnapshot.phase != .idle else {
                    throw RecordingControl.Failure.unavailable
                }
            case .stop:
                // Permission preparation can exist before a session. Invalidate
                // it first so a late permission callback cannot start capture.
                if permissionTask != nil {
                    pendingPermissionStop = true
                    permissionTask?.cancel()
                    menuBar.updateSavingRecording()
                } else if permissionFlow.pendingMode != nil {
                    permissionFlow.clear()
                    pendingRecordingIntentStore.clear()
                    menuBar.update(recording: false, elapsed: nil)
                } else if activeRecording == nil, let task = videoStartTask {
                    task.cancel()
                    // Keep the task marked busy until its cancellation unwinds.
                } else {
                    stopSession()
                }
            case .pause, .resume: toggleVideoPause()
            }
            return .init(id: request.id, snapshot: controlSnapshot)
        } catch {
            return .init(
                id: request.id, snapshot: controlSnapshot,
                failure: (error as? RecordingControl.Failure) ?? .unavailable)
        }
    }

    private func audioConfiguration(for mode: RecordingMode) -> CaptureAudioConfiguration {
        mode.controlMode.audioConfiguration(using: audioPreferences.configuration)
    }

    private var dictationModelIsReady: Bool {
        let selection = Config.transcriptionSelection()
        switch selection.engine {
        case .parakeet: return ParakeetModelInstaller.isInstalled(.v3)
        case .macwhisper:
            return MacWhisperExecutable.resolve(configuredPath: selection.executable) != nil
        }
    }

    private func toggleDictation() {
        if controlSnapshot.mode == .dictation {
            _ = performRecordingCommand(.init(instance: UUID(), action: .stop), interactive: true)
            return
        }
        guard controlSnapshot.phase == .idle else { return }
        if dictationPreview.isProcessing { dictationPreview.show(); return }
        guard dictationModelIsReady else { showSettings(section: .transcription); return }
        requestRecording(.dictation)
    }

    private func queueFinishedRecording(
        _ directory: URL, mode: RecordingMode, lease: ExportDirectoryLease?
    ) {
        if mode == .dictation {
            dictationPreview.begin(directory: directory, retaining: lease)
            dictationPreview.show()
        }
        Task { [transcription] in await transcription.enqueue(directory, retaining: lease) }
    }

    private func requestRecording(
        _ mode: RecordingMode,
        resumingAfterRestart: Bool = false
    ) {
        guard !quitAfterStop, activeRecording == nil,
            permissionTask == nil,
            sessionPublishTask == nil,
            videoStartTask == nil
        else { return }

        // A second Start click after macOS returned a stale in-process denial
        // is an explicit fallback restart. Normally Privacy & Security sends
        // the quit event itself as soon as the user enables the toggle.
        if permissionFlow.begin(
            mode,
            resumingAfterRestart: resumingAfterRestart
        ) == .restart {
            restart(resuming: mode)
            return
        }

        requestedRecordingMode = mode
        recordingAudio = audioConfiguration(for: mode)
        if !selectedMicrophoneIsAvailable {
            permissionFlow.clear()
            offerAnotherMicrophone()
            return
        }
        menuBar.updateRequestingPermissions(for: mode)
        recordDiagnosticEvent(.recordingRequested)
        permissionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let preparation = await self.recordingPermission.prepare(
                for: mode, audio: self.recordingAudio)
            self.permissionTask = nil
            if Task.isCancelled {
                self.pendingPermissionStop = false
                self.permissionFlow.clear()
                _ = self.recordingPermission.takePreparedSystemAudioTap()
                self.menuBar.update(recording: false, elapsed: nil)
                return
            }

            switch preparation {
            case .ready:
                self.permissionFlow.clear()
                switch mode {
                case .screen: self.startVideoSessionAfterPermission()
                case .audioOnly, .dictation:
                    self.startAudioSessionAfterPermission(
                        preparedSystemAudioTap: self.recordingPermission
                            .takePreparedSystemAudioTap()
                    )
                }
            case .waitingForRestart(let blocker):
                self.menuBar.update(recording: false, elapsed: nil)
                if resumingAfterRestart,
                    !self.recordingPermission.presentSettingsRequired(for: blocker)
                {
                    self.permissionFlow.clear()
                }
            case .needsSettings(let blocker):
                self.menuBar.update(recording: false, elapsed: nil)
                if !self.recordingPermission.presentSettingsRequired(for: blocker) {
                    self.permissionFlow.clear()
                }
            }
        }
    }

    private func startAudioSessionAfterPermission(
        preparedSystemAudioTap: PreparedSystemAudioTap?
    ) {
        guard activeRecording == nil else { return }
        ensureExportFolderAccess()
        do {
            guard selectedMicrophoneIsAvailable else {
                throw AudioInputDevices.InputError.unavailable
            }
            let newSession = try RecordingSession(
                root: root,
                preparedSystemAudioTap: preparedSystemAudioTap,
                audio: recordingAudio,
                purpose: requestedRecordingMode == .dictation ? .dictation : nil
            ) { [weak self] event in
                Task { @MainActor [weak self] in self?.handleCaptureHealth(event) }
            }
            recordingExportName = recordingNamePreferences.renderName(
                at: newSession.startedAt,
                clipboard: NSPasteboard.general.string(forType: .string)
            )
            try newSession.start()
            activeRecording = .audio(newSession)
            FileHandle.standardError.write(Data("● recording → \(newSession.dir.path)\n".utf8))
        } catch {
            recordingExportName = nil
            menuBar.update(recording: false, elapsed: nil)
            FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
            postNotification(
                title: L10n.text("Audio recording couldn’t start"),
                body: L10n.text("Check the microphone permission and try again."),
                directory: root
            )
            return
        }

        menuBar.update(recording: true, elapsed: "0:00", mode: requestedRecordingMode ?? .audioOnly)
        startTicker()
    }

    private func startVideoSessionAfterPermission() {
        guard activeRecording == nil, videoStartTask == nil else { return }
        ensureExportFolderAccess()
        pendingVideoStop = false
        menuBar.updatePreparingScreenRecording()
        videoStartTask = Task { [weak self] in
            guard let self else { return }
            var newSession: VideoRecordingSession?
            do {
                var prepared = try await self.prepareVideoCaptureSource()
                prepared.configuration.audio = self.recordingAudio
                guard self.selectedMicrophoneIsAvailable else {
                    throw AudioInputDevices.InputError.unavailable
                }
                try Task.checkCancellation()
                let session = try VideoRecordingSession(root: self.root) { [weak self] event in
                    Task { @MainActor [weak self] in self?.handleVideoEvent(event) }
                }
                newSession = session
                self.recordingExportName = self.recordingNamePreferences.renderName(
                    at: session.startedAt,
                    clipboard: NSPasteboard.general.string(forType: .string)
                )
                self.activeRecording = .video(session)
                try await session.start(
                    configuration: prepared.configuration,
                    selection: prepared.selection
                )
                self.videoStartTask = nil
                if self.pendingVideoStop {
                    self.stopVideoSession(session)
                } else {
                    FileHandle.standardError.write(
                        Data("● screen recording → \(session.dir.path)\n".utf8)
                    )
                    self.videoPaused = false
                    self.videoElapsedClock.start(at: Date())
                    self.menuBar.update(recording: true, elapsed: "0:00", mode: .screen)
                    self.startTicker()
                }
            } catch {
                self.videoStartTask = nil
                if let newSession {
                    self.finishVideoStartFailure(error, session: newSession)
                } else {
                    self.recordingExportName = nil
                    self.pendingVideoStop = false
                    self.menuBar.update(recording: false, elapsed: nil)
                    if !Self.isSourceSelectionCancellation(error) {
                        self.reportRecordingStartFailure(error)
                    }
                    self.terminateIfRequested()
                }
            }
        }
    }

    private func prepareVideoCaptureSource() async throws -> (
        configuration: CaptureConfiguration,
        selection: SystemScreenCaptureSelection?
    ) {
        let privacy = capturePrivacyPreferences.configuration
        switch screenCaptureSourcePreferences.selected {
        case .mainDisplay:
            var configuration = try VideoCaptureProfile.mainDisplayConfiguration()
            configuration.privacy = privacy
            return (configuration, nil)
        case .systemPicker:
            let selection = try await systemScreenCapturePicker.select(
                mode: .source,
                privacy: privacy
            )
            return (try selection.configuration(privacy: privacy), selection)
        case .region:
            let region = try await regionSelectionController.selectRegion()
            return (
                try VideoCaptureProfile.regionConfiguration(
                    selection: region,
                    privacy: privacy
                ),
                nil
            )
        }
    }

    private static func isSourceSelectionCancellation(_ error: Error) -> Bool {
        error is CancellationError
            || error as? SystemScreenCapturePickerError == .cancelled
            || error as? RegionSelectionError == .cancelled
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopSession() {
        recordDiagnosticEvent(.recordingStopped)
        guard let activeRecording else { return }
        switch activeRecording {
        case .audio(let session):
            stopAudioSession(session)
        case .video(let session):
            if videoStartTask != nil || videoRotationTask != nil {
                pendingVideoStop = true
                menuBar.updateStoppingScreenRecording(
                    captureStarted: videoStartTask == nil,
                    indicatorActive: videoStartTask == nil && !videoPaused
                )
            } else {
                stopVideoSession(session)
            }
        }
    }

    private func stopAudioSession(_ session: RecordingSession) {
        guard audioStopTask == nil else { return }
        let endedAt = Date()
        ticker?.invalidate()
        ticker = nil
        menuBar.updateSavingRecording()
        audioStopTask = Task { [weak self, session] in
            let result: Result<Void, Error>
            do {
                result = .success(try await session.stop(endedAt: endedAt))
            } catch {
                result = .failure(error)
            }
            self?.finishAudioStop(result, session: session, endedAt: endedAt)
        }
    }

    private func finishAudioStop(
        _ result: Result<Void, Error>,
        session: RecordingSession,
        endedAt: Date
    ) {
        audioStopTask = nil
        let finalized: Bool
        switch result {
        case .success:
            finalized = true
        case .failure(let error):
            finalized = false
            FileHandle.standardError.write(
                Data("recording finalization failed: \(error)\n".utf8)
            )
            postNotification(
                title: L10n.text("Audio recording needs recovery"),
                body: L10n.text("The audio is safe. Click to open the recording folder."),
                directory: session.dir
            )
        }
        let elapsed = Self.format(endedAt.timeIntervalSince(session.startedAt))
        FileHandle.standardError.write(
            Data(
                "○ stopped · \(elapsed) · \(session.dir.path)\n".utf8
            ))
        activeRecording = nil

        if finalized {
            let preferredExportName =
                recordingExportName
                ?? RecordingNameTemplate.legacyValue.render(at: session.startedAt)
            recordingExportName = nil
            beginSessionPublication(
                sessionDirectory: session.dir,
                mode: session.purpose == .dictation ? .dictation : .audioOnly,
                originalVideoURL: nil,
                preferredBaseName: preferredExportName
            )
            return
        }
        recordingExportName = nil
        menuBar.update(recording: false, elapsed: nil)
        refreshRecentRecordingMenu()
        terminateIfRequested()
    }

    private func stopVideoSession(_ session: VideoRecordingSession) {
        guard videoStopTask == nil else { return }
        let indicatorActive = !videoPaused
        _ = videoElapsedClock.stop(at: Date())
        videoPaused = false
        menuBar.updateStoppingScreenRecording(
            captureStarted: true,
            indicatorActive: indicatorActive
        )
        ticker?.invalidate()
        ticker = nil
        videoStopTask = Task { [weak self, session] in
            let result: Result<VideoRecordingOutcome, Error>
            do {
                result = .success(try await session.stop())
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.finishVideoStop(result, session: session)
        }
    }

    private func finishVideoStop(
        _ result: Result<VideoRecordingOutcome, Error>,
        session: VideoRecordingSession
    ) {
        videoStopTask = nil
        videoRotationTask = nil
        pendingVideoStop = false
        let preferredExportName =
            recordingExportName
            ?? RecordingNameTemplate.legacyValue.render(at: session.startedAt)
        recordingExportName = nil
        if case .video(let active) = activeRecording, active === session {
            activeRecording = nil
        }
        switch result {
        case .success(let outcome):
            logIngress(outcome.ingress)
            if outcome.state == .finalized, let mediaURL = outcome.mediaURL {
                beginSessionPublication(
                    sessionDirectory: outcome.sessionDirectory,
                    mode: .screen,
                    originalVideoURL: mediaURL,
                    preferredBaseName: preferredExportName
                )
                return
            } else {
                postNotification(
                    title: L10n.text("Screen recording preserved"),
                    body: L10n.text("Capture stopped early, but the available video is safe."),
                    directory: outcome.sessionDirectory
                )
            }
        case .failure(let error):
            FileHandle.standardError.write(Data("video finalization failed: \(error)\n".utf8))
            postNotification(
                title: L10n.text("Screen recording needs recovery"),
                body: L10n.text("The available media is safe. Click to open the recording folder."),
                directory: session.dir
            )
        }
        menuBar.update(recording: false, elapsed: nil)
        refreshRecentRecordingMenu()
        terminateIfRequested()
    }

    private func beginSessionPublication(
        sessionDirectory: URL,
        mode: RecordingMode,
        originalVideoURL: URL?,
        preferredBaseName: String
    ) {
        guard let exportDirectoryLease else {
            menuBar.update(recording: false, elapsed: nil)
            if let originalVideoURL {
                lastFinishedVideoURL = originalVideoURL
            }
            setLastFinishedRecordingDirectory(sessionDirectory)
            refreshGifskiMenu()
            postNotification(
                title: Self.readyNotificationTitle(for: mode),
                body: L10n.text("Saved locally. Click to open the recording folder."),
                directory: sessionDirectory
            )
            queueFinishedRecording(sessionDirectory, mode: mode, lease: nil)
            refreshRecentRecordingMenu()
            terminateIfRequested()
            return
        }

        menuBar.updateSavingRecording()
        let exportRoot = exportDirectoryLease.url
        let recordingsRoot = root
        let worker = Task.detached(priority: .utility) {
            () -> SessionPublicationResult in
            do {
                let export = try FinishedSessionExporter.export(
                    sourceDirectory: sessionDirectory,
                    to: exportRoot,
                    preferredDirectoryName: preferredBaseName
                )
                var cleanupWarning: String?
                do {
                    try PrivateSessionCleaner.removeFinalizedSession(
                        sessionDirectory,
                        under: recordingsRoot
                    )
                } catch {
                    cleanupWarning = String(describing: error)
                }
                return .exported(export, cleanupWarning: cleanupWarning)
            } catch {
                return .exportFailed(String(describing: error))
            }
        }
        sessionPublishTask = Task { [weak self] in
            let result = await worker.value
            self?.finishSessionPublication(
                result,
                mode: mode,
                originalVideoURL: originalVideoURL,
                originalSessionDirectory: sessionDirectory,
                exportDirectoryLease: exportDirectoryLease
            )
        }
    }

    private func finishSessionPublication(
        _ result: SessionPublicationResult,
        mode: RecordingMode,
        originalVideoURL: URL?,
        originalSessionDirectory: URL,
        exportDirectoryLease: ExportDirectoryLease
    ) {
        let exportRoot = exportDirectoryLease.url
        sessionPublishTask = nil
        menuBar.update(recording: false, elapsed: nil)

        let publishedDirectory: URL
        switch result {
        case .exported(let export, let cleanupWarning):
            if mode == .screen {
                lastFinishedVideoURL = export.videoURL ?? originalVideoURL
            }
            publishedDirectory = export.directoryURL
            FileHandle.standardError.write(
                Data("○ recording exported → \(export.directoryURL.path)\n".utf8)
            )
            if let cleanupWarning {
                FileHandle.standardError.write(
                    Data("private session cleanup failed: \(cleanupWarning)\n".utf8)
                )
            }
            postNotification(
                title: Self.readyNotificationTitle(for: mode),
                body:
                    cleanupWarning == nil
                    ? L10n.format(
                        "Saved to %@. Click to open the recording folder.",
                        exportRoot.lastPathComponent)
                    : L10n.format(
                        "Saved to %@, but the private working copy could not be removed.",
                        exportRoot.lastPathComponent),
                directory: export.directoryURL
            )
        case .exportFailed(let message):
            if mode == .screen {
                lastFinishedVideoURL = originalVideoURL
            }
            publishedDirectory = originalSessionDirectory
            FileHandle.standardError.write(Data("recording export failed: \(message)\n".utf8))
            postNotification(
                title: Self.savedLocallyNotificationTitle(for: mode),
                body: L10n.text("The export failed, but the original recording is safe."),
                directory: originalSessionDirectory
            )
        }
        setLastFinishedRecordingDirectory(publishedDirectory)
        refreshGifskiMenu()
        refreshRecentRecordingMenu()
        queueFinishedRecording(publishedDirectory, mode: mode, lease: exportDirectoryLease)
        terminateIfRequested()
    }

    private func handleVideoEvent(_ event: ScreenCaptureEvent) {
        switch event {
        case .stopRequested:
            stopSession()
        case .health(let health):
            handleCaptureHealth(health)
        case .failed(let failure):
            FileHandle.standardError.write(
                Data("screen capture failed: \(failure.summary)\n".utf8)
            )
            stopSession()
        }
    }

    private func toggleVideoPause() {
        recordDiagnosticEvent(.pauseResumeRequested)
        guard case .video(let session) = activeRecording,
            videoStartTask == nil,
            videoRotationTask == nil,
            videoStopTask == nil
        else { return }

        let resuming = videoPaused
        let commandDate = Date()
        if !resuming {
            ticker?.invalidate()
            ticker = nil
        }
        menuBar.updateRotatingScreenRecording(resuming: resuming)
        videoRotationTask = Task { [weak self, session] in
            let result: Result<Void, Error>
            do {
                if resuming {
                    try await session.resume(at: commandDate)
                } else {
                    try await session.pause(at: commandDate)
                }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self?.finishVideoRotation(
                result,
                session: session,
                resuming: resuming,
                commandDate: commandDate
            )
        }
    }

    private func finishVideoRotation(
        _ result: Result<Void, Error>,
        session: VideoRecordingSession,
        resuming: Bool,
        commandDate: Date
    ) {
        videoRotationTask = nil
        switch result {
        case .success:
            if resuming {
                videoPaused = false
                videoElapsedClock.resume(at: Date())
            } else {
                videoPaused = true
                videoElapsedClock.pause(at: commandDate)
            }
            if pendingVideoStop {
                stopVideoSession(session)
            } else if videoPaused {
                menuBar.updatePausedScreenRecording(
                    elapsed: Self.format(videoElapsedClock.elapsed(at: Date()))
                )
            } else {
                menuBar.update(
                    recording: true,
                    elapsed: Self.format(videoElapsedClock.elapsed(at: Date())),
                    mode: .screen
                )
                startTicker()
            }
        case .failure(let error):
            FileHandle.standardError.write(
                Data("screen capture rotation failed: \(error)\n".utf8)
            )
            pendingVideoStop = true
            stopVideoSession(session)
        }
    }

    private func updateAudioLevels(_ levels: (microphone: Double, system: Double)) {
        recordingPanel.updateAudio(levels, configuration: recordingAudio)
        settingsController.updateAudioLevels(levels, configuration: recordingAudio)
    }

    private var selectedMicrophoneIsAvailable: Bool {
        MicrophoneSelectionPolicy.isAvailable(
            recordingAudio, deviceIDs: Set(AudioInputDevices.available().map(\.uid)))
    }

    private func audioDevicesChanged() {
        settingsController.refreshAudioDevices()
        guard activeRecording != nil, !selectedMicrophoneIsAvailable else { return }
        if selectedMicrophoneRecovery.handle(.deviceLost) == .stopRecording { stopSession() }
    }

    private func offerAnotherMicrophone(afterRecording: Bool = false) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Selected microphone unavailable")
        alert.informativeText =
            (afterRecording
                ? L10n.text("Record stopped and preserved the available media. ")
                : L10n.text("No recording was started. "))
            + L10n.text("Choose another microphone before starting a new recording.")
        alert.addButton(withTitle: L10n.text("Choose Input"))
        alert.addButton(withTitle: L10n.text("Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            showSettings(section: .recording)
        }
    }

    private func handleCaptureHealth(_ event: CaptureHealthEvent) {
        menuBar.updateCaptureHealth(event)
        let line =
            "capture health: \(event.track.rawValue) \(event.code.rawValue) "
            + "\(event.severity.rawValue)\n"
        FileHandle.standardError.write(
            Data(line.utf8)
        )
    }

    private func finishVideoStartFailure(_ error: Error, session: VideoRecordingSession) {
        if case .video(let active) = activeRecording, active === session {
            activeRecording = nil
        }
        pendingVideoStop = false
        videoPaused = false
        recordingExportName = nil
        menuBar.update(recording: false, elapsed: nil)
        if Self.captureFailure(from: error)?.code == .permissionDenied {
            permissionFlow.arm(.screen)
            if !recordingPermission.presentSettingsRequired(
                for: .screenAndSystemAudio
            ) {
                permissionFlow.clear()
            }
        } else {
            reportRecordingStartFailure(error, directory: session.dir)
        }
        terminateIfRequested()
    }

    private func reportRecordingStartFailure(_ error: Error, directory: URL? = nil) {
        FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
        postNotification(
            title: L10n.text("Screen recording couldn’t start"),
            body: Self.startFailureMessage(for: error),
            directory: directory ?? root
        )
        if directory != nil {
            refreshRecentRecordingMenu()
        }
    }

    private static func captureFailure(from error: Error) -> CaptureFailure? {
        if case .captureFailed(let failure) = error as? VideoRecordingSession.SessionError {
            return failure
        }
        if case .captureFailed(let failure) = error as? ScreenCaptureAdapterError {
            return failure
        }
        return nil
    }

    static func startFailureMessage(for error: Error) -> String {
        switch captureFailure(from: error)?.code {
        case .sourceUnavailable:
            L10n.text(
                "The selected screen or window is no longer available. Choose it again and retry.")
        case .deviceDisconnected:
            L10n.text("An audio device became unavailable. Reconnect it and try again.")
        case .encoderFailed, .writerFailed:
            L10n.text(
                "Record couldn’t prepare the local video file. The failed session was preserved.")
        case .permissionDenied:
            L10n.text("Screen Recording permission is required. Audio-only recording still works.")
        case .internalFailure, nil:
            L10n.text("Record couldn’t prepare screen capture. The failed session was preserved.")
        }
    }

    static func readyNotificationTitle(for mode: RecordingMode) -> String {
        switch mode {
        case .screen: L10n.text("Screen recording ready")
        case .audioOnly: L10n.text("Audio recording ready")
        case .dictation: L10n.text("Dictation saved")
        }
    }

    static func savedLocallyNotificationTitle(for mode: RecordingMode) -> String {
        switch mode {
        case .screen: L10n.text("Screen recording saved locally")
        case .audioOnly: L10n.text("Audio recording saved locally")
        case .dictation: L10n.text("Dictation saved")
        }
    }

    private func selectScreenCaptureSource(
        _ source: ScreenCaptureSourcePreference
    ) {
        guard activeRecording == nil, videoStartTask == nil else { return }
        screenCaptureSourcePreferences.selected = source
        menuBar.updateScreenCaptureSource(source)
        settingsController.updateScreenSource(source)
    }

    private func toggleCapturePrivacy(_ feature: CapturePrivacyFeature) {
        guard activeRecording == nil else { return }
        capturePrivacyPreferences.toggle(feature)
        refreshCapturePrivacySettings()
    }

    private func refreshCapturePrivacySettings() {
        settingsController.updateCapturePrivacy(capturePrivacyPreferences.configuration)
    }

    private func toggleRecordingName() {
        recordingNamePreferences.isEnabled.toggle()
        refreshRecordingNameSettings()
    }

    private func refreshRecordingNameSettings() {
        settingsController.updateRecordingName(
            enabled: recordingNamePreferences.isEnabled,
            template: recordingNamePreferences.template.rawValue
        )
    }

    private func refreshGifskiMenu() {
        menuBar.updateGifski(
            available: GifskiHandoff.isAvailable,
            hasFinishedVideo: lastFinishedVideoURL != nil
        )
    }

    private func openLastVideoInGifski() {
        guard let lastFinishedVideoURL else { return }
        do {
            try GifskiHandoff.open(videoURL: lastFinishedVideoURL) { [weak self] result in
                if case .failure = result, let self {
                    self.postNotification(
                        title: L10n.text("Gifski couldn’t open the video"),
                        body: L10n.text("The recording is safe and can be opened manually."),
                        directory: self.recordingDirectory(for: lastFinishedVideoURL)
                    )
                }
            }
        } catch {
            postNotification(
                title: L10n.text("Gifski is unavailable"),
                body: L10n.text("Install Gifski, then try opening the recording again."),
                directory: recordingDirectory(for: lastFinishedVideoURL)
            )
        }
    }

    private func logIngress(_ snapshot: MediaIngressSnapshot) {
        let dropped = snapshot.tracks.values.reduce(0) {
            $0 + $1.droppedForBackpressure + $1.droppedByProcessor
        }
        FileHandle.standardError.write(
            Data("media ingress completed · \(dropped) dropped sample(s)\n".utf8)
        )
    }

    private func terminateIfRequested() {
        if quitAfterStop,
            activeRecording == nil,
            sessionPublishTask == nil,
            videoStartTask == nil,
            videoRotationTask == nil,
            screenshotCaptureTask == nil, audioImportTask == nil
        {
            NSApp.terminate(nil)
        }
    }

    private func importAudioFiles() {
        guard audioImportTask == nil else { return }
        ensureExportFolderAccess()
        guard let lease = exportDirectoryLease else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("Import Audio")
        panel.message = L10n.text(
            "Choose audio files to copy into Sessions and transcribe locally. Your originals stay in place."
        )
        panel.prompt = L10n.text("Import")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = AudioImportPolicy.extensions.compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        recentSessions.setImporting(true)
        audioImportTask = Task { [weak self] in
            defer {
                self?.audioImportTask = nil
                self?.recentSessions.setImporting(false)
                urls.forEach { $0.stopAccessingSecurityScopedResource() }
                self?.terminateIfRequested()
            }
            var failures: [String] = []
            for url in urls {
                if Task.isCancelled { break }
                self?.recentSessions.showMessage(
                    L10n.format("Importing %@…", url.lastPathComponent))
                do {
                    let directory = try await AudioFileImporter.importInBackground(
                        url, into: lease.url)
                    await self?.transcription.enqueue(directory, retaining: lease)
                } catch is CancellationError { break } catch {
                    failures.append(url.lastPathComponent + ": " + error.localizedDescription)
                }
            }
            self?.recentSessions.refresh()
            if !Task.isCancelled && !failures.isEmpty {
                let alert = NSAlert()
                alert.messageText = L10n.text("Some files couldn’t be imported")
                alert.informativeText = failures.joined(separator: "\n")
                alert.runModal()
            }
        }
    }

    private func showRecentSessions() {
        showSettings(section: .sessions)
    }

    private func showTranscription(_ status: TranscriptionCoordinator.Status) {
        dictationPreview.update(status)
        accessibilityAnnouncements.update(status)
        recentSessions.updateTranscription(status, isVisible: settingsController.isShowingSessions)
        switch status {
        case .finished: break
        case .idle:
            menuBar.updateTranscription(nil)
        case .transcribing(let name, let queued):
            menuBar.updateTranscription(
                L10n.format("Transcribing %@", name)
                    + (queued > 0 ? L10n.format(" · %ld queued", queued) : "")
            )
        case .progress(let name, let stage, let queued):
            menuBar.updateTranscription(
                "\(stage) · \(name)" + (queued > 0 ? L10n.format(" · %ld queued", queued) : ""))
        case .deferred:
            menuBar.updateTranscription(L10n.text("Transcription deferred · recording preserved"))
        case .failed(let name):
            menuBar.updateTranscription(
                L10n.format("Transcription needs retry · %@", name),
                retryAvailable: true
            )
        }
    }

    private func retryTranscription() {
        menuBar.updateTranscription(L10n.text("retrying transcription…"))
        Task { [weak self, transcription] in
            if !(await transcription.retryLastFailure()) {
                self?.menuBar.updateTranscription(nil)
            }
        }
    }

    private func selectTranscriptionEngine(_ engine: TranscriptionEngineOption) {
        TranscriptionPreferences.select(engine)
        refreshTranscriptionSettings()
        if engine == .parakeet {
            presentMissingParakeetModelIfNeeded(force: true)
        }
    }

    private func toggleTranscriptRefinement() {
        TranscriptionPreferences.setRefinementEnabled(
            !Config.refineTranscriptWithAppleIntelligence()
        )
        refreshTranscriptionSettings()
    }

    private func refreshTranscriptionSettings() {
        if Config.transcriptionSelection().engine == .macwhisper,
            MacWhisperExecutable.installedApplicationCLI() != nil
        {
            try? MacWhisperExecutable.installBundledApplicationScriptIfNeeded()
        }
        var engine = Config.transcriptionSelection().engine
        let macWhisperAvailable =
            engine == .macwhisper
            ? MacWhisperExecutable.resolve(configuredPath: Config.transcriptionExecutable()) != nil
            : MacWhisperExecutable.installedApplicationCLI() != nil
        if engine == .macwhisper, !macWhisperAvailable {
            TranscriptionPreferences.select(.parakeet)
            engine = .parakeet
        }
        let parakeetModel =
            (try? ParakeetModelID(
                configurationValue: TranscriptionPreferences.defaultParakeetModel
            )) ?? .v3
        settingsController.updateSpeechLanguage(
            engine: engine,
            preferred: TranscriptionPreferences.preferredLanguage(
                configuration: Config.current.transcription))
        settingsController.updateTranscriptionEngine(
            engine,
            macWhisperAvailable: macWhisperAvailable,
            parakeetModelAvailable: ParakeetModelInstaller.isInstalled(parakeetModel),
            parakeetSetupInProgress: modelSetupInProgress
        )
        let refinementCapability = OnDeviceTranscriptRefinementAdviser.currentCapability(
            language: Config.transcriptionLanguage()
        )
        settingsController.updateTranscriptRefinement(
            enabled: Config.refineTranscriptWithAppleIntelligence(),
            available: refinementCapability.canEnable,
            detail: refinementCapability.detail
        )
    }

    private func presentMissingParakeetModelIfNeeded(force: Bool = false) {
        guard Config.transcriptionEnabled() else { return }
        let selection = Config.transcriptionSelection()
        guard selection.engine == .parakeet,
            let model = try? ParakeetModelID(configurationValue: selection.model),
            !ParakeetModelInstaller.isInstalled(model)
        else { return }
        guard force || !presentedMissingModelPrompt else { return }
        presentedMissingModelPrompt = true
        presentParakeetModelSetup()
    }

    private func presentParakeetModelSetup() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Set Up Local Parakeet Transcription")
        alert.informativeText =
            L10n.text(
                "Record needs the Parakeet v3 model (about 460 MB) for on-device transcription. ")
            + L10n.text(
                "Record can download the pinned model from its GitHub release and verify it ")
            + L10n.text("before local installation. Recording continues to work without the model.")
        alert.addButton(withTitle: L10n.text("Download and Install"))
        alert.addButton(withTitle: L10n.text("Import Existing Model…"))
        alert.addButton(withTitle: L10n.text("Later"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            downloadAndInstallParakeetModel()
        case .alertSecondButtonReturn:
            chooseAndImportParakeetModel()
        default:
            break
        }
    }

    private func downloadAndInstallParakeetModel() {
        guard !modelSetupInProgress else { return }
        modelSetupInProgress = true
        refreshTranscriptionSettings()
        menuBar.updateTranscription(L10n.text("downloading Parakeet model…"))
        modelSetupWindow.begin()
        modelSetupTask = Task { [weak self, transcription, root] in
            let result: Result<ParakeetModelInstaller.InstallResult, Error>
            do {
                result = .success(
                    try await ParakeetModelInstaller.downloadAndInstallV3 { [weak self] progress in
                        Task { @MainActor [weak self] in self?.modelSetupWindow.update(progress) }
                    })
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.modelSetupInProgress = false
            self.modelSetupTask = nil
            self.modelSetupWindow.close()
            self.menuBar.updateTranscription(nil)
            self.refreshTranscriptionSettings()
            switch result {
            case .success:
                self.presentParakeetModelReady()
                await transcription.resumePending(
                    recoveryRoot: root, exportDirectory: self.exportDirectoryLease)
            case .failure(let error):
                if Task.isCancelled || error is CancellationError { return }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.text("Record Couldn’t Download the Parakeet Model")
                alert.informativeText =
                    (error as NSError).localizedDescription
                    + L10n.text(" You can retry or use the manual import option.")
                alert.addButton(withTitle: L10n.text("Retry"))
                alert.addButton(withTitle: L10n.text("Manual Setup…"))
                alert.addButton(withTitle: L10n.text("Cancel"))
                NSApp.activate(ignoringOtherApps: true)
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    self.downloadAndInstallParakeetModel()
                case .alertSecondButtonReturn:
                    NSWorkspace.shared.open(ParakeetModelInstaller.downloadGuide)
                default:
                    break
                }
            }
        }
    }

    private func chooseAndImportParakeetModel() {
        guard !modelSetupInProgress else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("Choose the Downloaded Parakeet v3 Model Folder")
        panel.prompt = L10n.text("Import Model")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }

        modelSetupInProgress = true
        refreshTranscriptionSettings()
        let accessed = source.startAccessingSecurityScopedResource()
        menuBar.updateTranscription(L10n.text("verifying Parakeet model…"))
        Task { [weak self, transcription, root] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ParakeetModelInstaller.installV3(from: source) }
            }.value
            if accessed { source.stopAccessingSecurityScopedResource() }
            guard let self else { return }
            self.modelSetupInProgress = false
            self.menuBar.updateTranscription(nil)
            self.refreshTranscriptionSettings()
            switch result {
            case .success:
                self.presentParakeetModelReady()
                await transcription.resumePending(
                    recoveryRoot: root, exportDirectory: self.exportDirectoryLease)
            case .failure(let error):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.text("Record Couldn’t Import This Model")
                alert.informativeText =
                    String(describing: error)
                    + L10n.text(" Download it again from the verified source and retry.")
                alert.addButton(withTitle: L10n.text("Open Verified Source"))
                alert.addButton(withTitle: L10n.text("Cancel"))
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(ParakeetModelInstaller.verifiedSource)
                }
            }
        }
    }

    private func presentParakeetModelReady() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Parakeet Is Ready")
        alert.informativeText =
            L10n.text(
                "The verified model was installed locally. Pending recordings will now be transcribed."
            )
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func tick() {
        switch activeRecording {
        case .audio(let session): updateAudioLevels(session.audioLevels)
        case .video(let session):
            Task { [weak self] in
                let levels = await session.audioLevels()
                guard case .video(let current) = self?.activeRecording, current.id == session.id
                else { return }
                self?.updateAudioLevels(levels)
            }
        case nil: break
        }
        guard let activeRecording else { return }
        let elapsed: TimeInterval
        switch activeRecording {
        case .audio(let session):
            elapsed = Date().timeIntervalSince(session.startedAt)
        case .video:
            elapsed = videoElapsedClock.elapsed(at: Date())
        }
        menuBar.update(
            recording: true,
            elapsed: Self.format(elapsed),
            mode: activeRecording.mode
        )
    }

    private func openRecoveryFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    private func openLastRecording() {
        guard
            let directory = lastFinishedRecordingDirectory,
            RecentRecordingLocator.isFinishedSession(
                directory,
                under: recentRecordingRoots
            )
        else {
            setLastFinishedRecordingDirectory(nil)
            refreshRecentRecordingMenu()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    private var recentRecordingRoots: [URL] {
        [exportDirectoryLease?.url, root].compactMap { $0 }
    }

    private func setLastFinishedRecordingDirectory(_ directory: URL?) {
        let directory = directory?.standardizedFileURL
        let validated = directory.flatMap {
            RecentRecordingLocator.isFinishedSession($0, under: recentRecordingRoots)
                ? $0
                : nil
        }
        lastFinishedRecordingDirectory = validated
        menuBar.updateLastRecording(available: validated != nil)
    }

    private func refreshRecentRecordingMenu() {
        recentRecordingRefreshTask?.cancel()
        let roots = recentRecordingRoots
        let recoveryRoot = root
        if settingsController.isShowingSessions {
            recentSessions.update(roots: roots, retaining: exportDirectoryLease)
        }
        let retainedLease = exportDirectoryLease
        recentRecordingRefreshTask = Task { [weak self] in
            let (snapshot, hasRecoveryMaterial) = await Task.detached(priority: .utility) {
                defer { withExtendedLifetime(retainedLease) {} }
                return (
                    RecentRecordingLocator.snapshot(under: roots),
                    RecoveryMaterialLocator.hasMaterial(under: recoveryRoot)
                )
            }.value
            guard !Task.isCancelled else { return }
            self?.setLastFinishedRecordingDirectory(snapshot.recordingDirectory)
            self?.lastFinishedVideoURL = snapshot.videoURL
            self?.refreshGifskiMenu()
            self?.menuBar.updateRecoveryMaterial(available: hasRecoveryMaterial)
            self?.recentRecordingRefreshTask = nil
        }
    }

    private func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        updateController.checkForUpdates()
    }

    private func toggleLaunchAtLogin() {
        let previousState = launchAtLoginController.state
        do {
            let state = try launchAtLoginController.toggle()
            refreshLaunchAtLoginSettings()
            if state == .requiresApproval, previousState != .requiresApproval {
                presentLaunchAtLoginApproval()
            }
        } catch {
            refreshLaunchAtLoginSettings()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.text("Record couldn’t change Login Items")
            alert.informativeText =
                error.localizedDescription
                + L10n.text(
                    "\n\nYou can manage Record manually in System Settings → General → Login Items."
                )
            alert.addButton(withTitle: L10n.text("Open Login Items"))
            alert.addButton(withTitle: L10n.text("Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                launchAtLoginController.openSystemSettings()
            }
        }
    }

    private func refreshLaunchAtLoginSettings() {
        settingsController.updateLaunchAtLogin(launchAtLoginController.state)
    }

    private func presentLaunchAtLoginApproval() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Approve Record at Login")
        alert.informativeText =
            L10n.text(
                "macOS needs your approval before Record can open automatically after sign-in.")
        alert.addButton(withTitle: L10n.text("Open Login Items"))
        alert.addButton(withTitle: L10n.text("Later"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            launchAtLoginController.openSystemSettings()
        }
    }

    func handleTerminationRequest(
        appleEvent: NSAppleEventDescriptor?
    ) -> Bool {
        guard Self.isPrivacySettingsQuitEvent(appleEvent) else { return false }
        if let pendingRecordingMode = permissionFlow.pendingMode {
            restart(resuming: pendingRecordingMode)
            return true
        }
        if let pendingScreenshotPermission {
            restart(resumingScreenshot: pendingScreenshotPermission)
            return true
        }
        return false
    }

    static func shouldRelaunchAfterPrivacySettingsQuit(
        eventClass: AEEventClass,
        eventID: AEEventID,
        senderBundleIdentifier: String?
    ) -> Bool {
        guard eventClass == AEEventClass(kCoreEventClass) else { return false }
        guard eventID == AEEventID(kAEQuitApplication) else { return false }
        return [
            "com.apple.settings.PrivacySecurity.extension",
            "com.apple.systempreferences",
        ].contains(senderBundleIdentifier)
    }

    private static func isPrivacySettingsQuitEvent(
        _ event: NSAppleEventDescriptor?
    ) -> Bool {
        guard let event else { return false }
        guard
            let senderPID = event.attributeDescriptor(
                forKeyword: AEKeyword(keySenderPIDAttr)
            )?.int32Value
        else { return false }

        let senderBundleIdentifier = NSRunningApplication(
            processIdentifier: pid_t(senderPID)
        )?.bundleIdentifier
        return shouldRelaunchAfterPrivacySettingsQuit(
            eventClass: event.eventClass,
            eventID: event.eventID,
            senderBundleIdentifier: senderBundleIdentifier
        )
    }

    private func restart(resuming mode: RecordingMode) {
        guard activeRecording == nil else { return }
        permissionFlow.clear()
        permissionTask?.cancel()
        permissionTask = nil
        pendingRecordingIntentStore.save(mode)

        relaunch { [weak self] in self?.pendingRecordingIntentStore.clear() }
    }

    private func restart(resumingScreenshot kind: ScreenshotCaptureKind) {
        guard activeRecording == nil, screenshotCaptureTask == nil else { return }
        pendingScreenshotPermission = nil
        pendingScreenshotIntentStore.save(kind)
        relaunch { [weak self] in self?.pendingScreenshotIntentStore.clear() }
    }

    private func relaunch(clearingPendingIntent: @escaping @MainActor () -> Void) {
        quitAfterStop = true
        commandServer?.suspend()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        let applicationURL = Bundle.main.bundleURL
        Task { @MainActor [weak self] in
            do {
                _ = try await NSWorkspace.shared.openApplication(
                    at: applicationURL, configuration: configuration)
                NSApp.terminate(nil)
            } catch {
                clearingPendingIntent()
                guard let self else { return }
                self.quitAfterStop = false
                do { try self.commandServer?.resume() } catch { NSApp.terminate(nil); return }
                self.postNotification(
                    title: L10n.text("Record couldn’t restart"),
                    body: L10n.text("Quit Record from the menu bar, then open it again."),
                    directory: self.root)
            }
        }
    }

    private func postNotification(
        title: String,
        body: String,
        directory: URL?
    ) {
        notifications.post(
            RecordNotification(
                title: title,
                body: body,
                destinationDirectory: directory ?? root
            )
        )
    }

    private func recordingDirectory(for url: URL) -> URL {
        let candidate = url.standardizedFileURL.deletingLastPathComponent()
        if candidate.deletingLastPathComponent() == root.standardizedFileURL {
            return candidate
        }
        if let exportRoot = exportDirectoryLease?.url.standardizedFileURL,
            candidate.deletingLastPathComponent() == exportRoot
        {
            return candidate
        }
        return root
    }

    private func restoreExportFolderAccess() {
        do {
            exportDirectoryLease = try exportDirectoryAccess.restore()
        } catch {
            exportDirectoryAccess.forgetStoredSelection()
            FileHandle.standardError.write(
                Data("saved export folder access was reset: \(error)\n".utf8)
            )
        }
        notifications.updateExportRoot(exportDirectoryLease?.url)
        settingsController.updateExportDirectory(
            exportDirectoryLease?.url ?? exportDirectoryAccess.suggestedDirectory
        )
    }

    private func ensureExportFolderAccess() {
        guard exportDirectoryLease == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        chooseExportFolder()
    }

    private func chooseExportFolder() {
        guard activeRecording == nil,
            sessionPublishTask == nil,
            videoStartTask == nil,
            permissionTask == nil,
            screenshotCaptureTask == nil, audioImportTask == nil
        else { return }
        do {
            guard let selection = try exportDirectoryAccess.choose() else { return }
            exportDirectoryLease = selection
            notifications.updateExportRoot(selection.url)
            settingsController.updateExportDirectory(selection.url)
            refreshRecentRecordingMenu()
            Task { [transcription] in
                await transcription.resumePending(
                    root: selection.url,
                    recoverInterrupted: false,
                    retaining: selection
                )
            }
        } catch {
            FileHandle.standardError.write(Data("export folder selection failed: \(error)\n".utf8))
            postNotification(
                title: L10n.text("Export folder unavailable"),
                body: L10n.text(
                    "Choose the export folder again. Existing recordings are unaffected."),
                directory: root
            )
        }
    }

    private static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
