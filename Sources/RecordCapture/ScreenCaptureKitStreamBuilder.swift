import CoreMedia
import Dispatch
import Foundation
import RecordCore
@preconcurrency import ScreenCaptureKit

public struct ScreenCaptureKitStreamBuilder: Sendable {
    public let queueDepth: Int

    public init(queueDepth: Int = ScreenCaptureStreamPlan.defaultQueueDepth) {
        self.queueDepth = queueDepth
    }

    public func prepare(
        configuration: CaptureConfiguration,
        sink: any ScreenCaptureSampleSink,
        onEvent: @escaping @Sendable (ScreenCaptureEvent) -> Void = { _ in }
    ) async throws -> ScreenCaptureSession {
        do {
            let content = try await ScreenCaptureContentResolver.recordingContent(
                for: configuration)
            return try await Self.makeSession(
                configuration: configuration,
                queueDepth: queueDepth,
                content: content,
                sink: sink,
                onEvent: onEvent
            )
        } catch let error as ScreenCaptureAdapterError {
            throw error
        } catch {
            throw ScreenCaptureAdapterError.captureFailed(
                ScreenCaptureFailureMapper.failure(for: error)
            )
        }
    }

    /// Prepares a stream from a system picker result without enumerating or
    /// persisting private source metadata in Record.
    public func prepare(
        selection: SystemScreenCaptureSelection,
        configuration: CaptureConfiguration,
        sink: any ScreenCaptureSampleSink,
        onEvent: @escaping @Sendable (ScreenCaptureEvent) -> Void = { _ in }
    ) async throws -> ScreenCaptureSession {
        do {
            let content = try await ScreenCaptureContentResolver.recordingContent(
                for: selection,
                configuration: configuration
            )
            return try await Self.makeSession(
                configuration: configuration,
                queueDepth: queueDepth,
                content: content,
                sink: sink,
                onEvent: onEvent
            )
        } catch let error as ScreenCaptureAdapterError {
            throw error
        } catch {
            throw ScreenCaptureAdapterError.captureFailed(
                ScreenCaptureFailureMapper.failure(for: error)
            )
        }
    }

    private static func makeSession(
        configuration: CaptureConfiguration,
        queueDepth: Int,
        content: ResolvedScreenCaptureContent,
        sink: any ScreenCaptureSampleSink,
        onEvent: @escaping @Sendable (ScreenCaptureEvent) -> Void
    ) async throws -> ScreenCaptureSession {
        let plan = try ScreenCaptureStreamPlan(
            configuration: configuration,
            queueDepth: queueDepth
        )
        let router = ScreenCaptureOutputRouter(plan: plan, sink: sink) { failure in
            onEvent(.failed(failure))
        }
        let delegate = ScreenCaptureStreamDelegate(onEvent: onEvent)
        let stream = SCStream(
            filter: content.filter,
            configuration: plan.makeStreamConfiguration(),
            delegate: delegate
        )

        let queues = ScreenCaptureCallbackQueues()
        var outputTypes: [SCStreamOutputType] = [.screen]
        try stream.addStreamOutput(
            router,
            type: .screen,
            sampleHandlerQueue: queues.video
        )
        if plan.capturesSystemAudio {
            try stream.addStreamOutput(
                router,
                type: .audio,
                sampleHandlerQueue: queues.systemAudio
            )
            outputTypes.append(.audio)
        }
        if plan.capturesMicrophone {
            try stream.addStreamOutput(
                router,
                type: .microphone,
                sampleHandlerQueue: queues.microphone
            )
            outputTypes.append(.microphone)
        }

        let sourceLifetime = await ScreenCaptureSourceLifetimeMonitor(
            processIDs: content.selectedApplicationProcessIDs,
            onFailure: { onEvent(.failed($0)) }
        )
        let driver = ScreenCaptureKitStreamDriver(
            stream: stream,
            router: router,
            delegate: delegate,
            queues: queues,
            outputTypes: outputTypes,
            sourceLifetime: sourceLifetime
        )
        return ScreenCaptureSession(driver: driver)
    }

}

private final class ScreenCaptureKitStreamDriver: ScreenCaptureStreamDriving,
    @unchecked Sendable
{
    private let stream: SCStream
    private let router: ScreenCaptureOutputRouter
    private let delegate: ScreenCaptureStreamDelegate
    private let queues: ScreenCaptureCallbackQueues
    private let outputTypes: [SCStreamOutputType]
    private let sourceLifetime: ScreenCaptureSourceLifetimeMonitor

    init(
        stream: SCStream,
        router: ScreenCaptureOutputRouter,
        delegate: ScreenCaptureStreamDelegate,
        queues: ScreenCaptureCallbackQueues,
        outputTypes: [SCStreamOutputType],
        sourceLifetime: ScreenCaptureSourceLifetimeMonitor
    ) {
        self.stream = stream
        self.router = router
        self.delegate = delegate
        self.queues = queues
        self.outputTypes = outputTypes
        self.sourceLifetime = sourceLifetime
    }

    func startCapture() async throws {
        try await sourceLifetime.start()
        try await stream.startCapture()
    }

    func stopCapture() async throws {
        await sourceLifetime.stop()
        try await stream.stopCapture()
        removeOutputs()
    }

    func cancelCapture() async {
        await sourceLifetime.stop()
        removeOutputs()
    }

    private func removeOutputs() {
        for type in outputTypes {
            try? stream.removeStreamOutput(router, type: type)
        }
    }
}

private final class ScreenCaptureStreamDelegate: NSObject, SCStreamDelegate,
    @unchecked Sendable
{
    private let onEvent: @Sendable (ScreenCaptureEvent) -> Void

    init(onEvent: @escaping @Sendable (ScreenCaptureEvent) -> Void) {
        self.onEvent = onEvent
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onEvent(ScreenCaptureFailureMapper.event(for: error))
    }
}

private final class ScreenCaptureOutputRouter: NSObject, SCStreamOutput,
    @unchecked Sendable
{
    private let sink: any ScreenCaptureSampleSink
    private let onFailure: @Sendable (CaptureFailure) -> Void
    private let lock = NSLock()
    private var tracker: ScreenCaptureTimestampTracker
    private var hasReportedFailure = false

    init(
        plan: ScreenCaptureStreamPlan,
        sink: any ScreenCaptureSampleSink,
        onFailure: @escaping @Sendable (CaptureFailure) -> Void
    ) {
        tracker = ScreenCaptureTimestampTracker(plan: plan)
        self.sink = sink
        self.onFailure = onFailure
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard sampleBuffer.isValid,
            let kind = Self.kind(for: outputType),
            outputType != .screen || Self.isUsableScreenFrame(sampleBuffer)
        else {
            return
        }

        do {
            guard
                let timestamp = try timestampForDelivery(
                    CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                    kind: kind
                )
            else { return }
            sink.consume(
                ScreenCaptureSample(
                    kind: kind,
                    timestamp: timestamp,
                    buffer: sampleBuffer
                )
            )
        } catch {
            reportTimestampFailureOnce()
        }
    }

    private func timestampForDelivery(
        _ time: CMTime,
        kind: ScreenCaptureSampleKind
    ) throws -> ScreenCaptureTimestamp? {
        lock.lock()
        defer { lock.unlock() }
        return try tracker.timestampForDelivery(time, kind: kind)
    }

    private func reportTimestampFailureOnce() {
        lock.lock()
        let shouldReport = !hasReportedFailure
        hasReportedFailure = true
        lock.unlock()
        if shouldReport {
            onFailure(
                CaptureFailure(
                    code: .internalFailure,
                    summary: "capture samples arrived with invalid timestamps"
                )
            )
        }
    }

    private static func kind(for outputType: SCStreamOutputType) -> ScreenCaptureSampleKind? {
        switch outputType {
        case .screen: .screen
        case .audio: .systemAudio
        case .microphone: .microphone
        @unknown default: nil
        }
    }

    private static func isUsableScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
            let first = attachments.first,
            let rawStatus = first[.status] as? Int,
            let status = SCFrameStatus(rawValue: rawStatus)
        else {
            return false
        }
        return status == .complete || status == .started
    }
}

private final class ScreenCaptureCallbackQueues: @unchecked Sendable {
    let video = DispatchQueue(
        label: "com.aindaco.record.capture.video",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    let systemAudio = DispatchQueue(
        label: "com.aindaco.record.capture.system-audio",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    let microphone = DispatchQueue(
        label: "com.aindaco.record.capture.microphone",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
}
