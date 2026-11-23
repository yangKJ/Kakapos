//
//  CameraEngine.swift
//  Kakapos
//
//  Created by Condy on 2026/6/22.
//

import Foundation
import KakaposMediaCore
import KakaposVideo
import AVFoundation

#if canImport(UIKit) && !os(watchOS)
public enum CameraEngineError: Error, LocalizedError, Equatable {
    case recordingControllerUnavailable
    case recordingAlreadyActive

    public var errorDescription: String? {
        switch self {
        case .recordingControllerUnavailable:
            return "Recording controller unavailable"
        case .recordingAlreadyActive:
            return "录制正在进行，不能替换处理链。"
        }
    }
}

public final class CameraEngine {
    private struct PreviewRecipe {
        let mode: CameraPreviewController.Mode
        let processors: [FrameProcessor]
        let callbackQueue: DispatchQueue
        let handler: PreviewSink.Handler?
        let frameHandler: ((MediaFrame) -> Void)?
    }

    public let source: CameraSource
    public let deviceController: CameraDeviceController
    public let advancedOutput: CameraAdvancedOutput
    public let audioSessionController: CameraAudioSessionController
    private let controllersLock = NSRecursiveLock()
    private var storedPreviewController: CameraPreviewController?
    private var storedRecordingController: CameraRecordingController?
    public private(set) var previewController: CameraPreviewController? {
        get { controllersLock.lock(); defer { controllersLock.unlock() }; return storedPreviewController }
        set { controllersLock.lock(); storedPreviewController = newValue; controllersLock.unlock() }
    }
    public private(set) var recordingController: CameraRecordingController? {
        get { controllersLock.lock(); defer { controllersLock.unlock() }; return storedRecordingController }
        set { controllersLock.lock(); storedRecordingController = newValue; controllersLock.unlock() }
    }
    public var recentEvents: [String] {
        recentEventsLock.lock()
        defer { recentEventsLock.unlock() }
        return storedRecentEvents
    }

    private let recentEventsLock = NSLock()
    private var storedRecentEvents: [String] = []
    private var recordingEventObserver: UUID?
    private var previewRecipe: PreviewRecipe?
    private var creatingRecording = false
    private var deferredRecordingStop: (controller: CameraRecordingController, preservePreview: Bool)?
    private var previewNeedsReplacement = false
    var _beforePublishingRecordingForTesting: (() -> Void)?

    public var previewLayer: AVCaptureVideoPreviewLayer {
        source.previewLayer
    }

    public var snapshot: CameraSource.Snapshot {
        source.snapshot
    }

    public var summaryText: String {
        source.summaryText
    }

    public var capabilitySnapshot: CameraCapabilitySnapshot {
        source.capabilitySnapshot
    }

    public var capabilitySummaryText: String {
        source.capabilitySnapshot.summaryText
    }

    public var deviceSnapshot: CameraDeviceSnapshot {
        deviceController.snapshot
    }

    public var deviceSummaryText: String {
        deviceController.snapshot.summaryText
    }

    public var previewSummaryText: String? {
        previewController?.summaryText
    }

    public var recordingSummaryText: String? {
        recordingController?.summaryText
    }

    public var diagnosticsSnapshot: CameraDiagnosticsSnapshot {
        CameraDiagnosticsSnapshot(
            sessionSummaryText: summaryText,
            deviceSummaryText: deviceSummaryText,
            previewSummaryText: previewSummaryText,
            recordingSummaryText: recordingSummaryText,
            capabilitySummaryText: capabilitySummaryText,
            capabilityGateStatuses: capabilitySnapshot.gateStatuses,
            advancedEventSummaryText: advancedOutput.latestEventSummaryText,
            recentEvents: recentEvents
        )
    }

    public struct PerformanceSnapshot: Sendable {
        public let capture: CameraFrameDeliverySnapshot
        public let previewPipelineDrops: Int?
        public let preview: PreviewSink.DeliverySnapshot?
        public let recordingPipelineDrops: Int?
        public let startupAudioPrerollTrimmedCount: Int?
        public let recordingCadence: RecordingCadence?
    }

    public var performanceSnapshot: PerformanceSnapshot {
        let preview = previewController?.previewPipeline
        let recording = recordingController?.pipeline
        return PerformanceSnapshot(capture: source.frameDeliverySnapshot,
            previewPipelineDrops: preview?.pipeline.droppedSourceFrameCount,
            preview: preview?.previewSink.deliverySnapshot ?? recording?.sharedPreviewDeliverySnapshot,
            recordingPipelineDrops: recording?.pipeline.droppedSourceFrameCount,
            startupAudioPrerollTrimmedCount: recording?.recorderSink.startupAudioPrerollTrimmedCount,
            recordingCadence: recording?.recorderSink.recordingCadence)
    }

    public var recordedClip: RecordedClip? {
        recordingController?.recordedClip
    }

    public init(configuration: CameraCaptureConfiguration = .init()) throws {
        let source = try CameraSource(configuration: configuration)
        self.source = source
        self.deviceController = source.deviceController
        self.advancedOutput = source.advancedOutput
        self.audioSessionController = source.audioSessionController
        wireDiagnostics()
    }

    public func makePreviewController(
        mode: CameraPreviewController.Mode = .raw,
        processors: [FrameProcessor] = [],
        callbackQueue: DispatchQueue = .main,
        handler: PreviewSink.Handler? = nil
    ) -> CameraPreviewController {
        let recipe = PreviewRecipe(
            mode: mode,
            processors: processors,
            callbackQueue: callbackQueue,
            handler: handler,
            frameHandler: nil
        )
        previewRecipe = recipe
        return installPreviewController(from: recipe)
    }

    public func makePreviewController(
        mode: CameraPreviewController.Mode = .processed,
        processors: [FrameProcessor] = [],
        callbackQueue: DispatchQueue = .main,
        frameHandler: @escaping (MediaFrame) -> Void
    ) -> CameraPreviewController {
        let recipe = PreviewRecipe(mode: mode, processors: processors, callbackQueue: callbackQueue,
            handler: nil, frameHandler: frameHandler)
        previewRecipe = recipe
        return installPreviewController(from: recipe)
    }

    private func installPreviewController(from recipe: PreviewRecipe) -> CameraPreviewController {
        let controller: CameraPreviewController
        if let frameHandler = recipe.frameHandler {
            controller = CameraPreviewController(source: source, mode: recipe.mode, processors: recipe.processors,
                callbackQueue: recipe.callbackQueue, controlsSourceLifecycle: false, frameHandler: frameHandler)
        } else {
            controller = CameraPreviewController(source: source, mode: recipe.mode, processors: recipe.processors,
                callbackQueue: recipe.callbackQueue, controlsSourceLifecycle: false, handler: recipe.handler)
        }
        controllersLock.lock(); previewNeedsReplacement = false; storedPreviewController = controller; controllersLock.unlock()
        return controller
    }

    private func previewControllerForStart() -> CameraPreviewController? {
        guard let previewController else {
            guard let previewRecipe else { return nil }
            return installPreviewController(from: previewRecipe)
        }
        controllersLock.lock(); let retiring = previewNeedsReplacement; controllersLock.unlock()
        guard retiring || [.stopped, .failed].contains(previewController.state), let previewRecipe else {
            return previewController
        }
        return installPreviewController(from: previewRecipe)
    }

    private func configureRecording(_ body: (CameraRecordingController?) throws -> CameraRecordingController) throws -> CameraRecordingController {
        controllersLock.lock()
        guard !creatingRecording, storedRecordingController?.isRecordingActive != true else {
            controllersLock.unlock(); throw CameraEngineError.recordingAlreadyActive
        }
        creatingRecording = true
        let previous = storedRecordingController
        controllersLock.unlock()
        defer {
            controllersLock.lock()
            creatingRecording = false
            let pending = deferredRecordingStop
            deferredRecordingStop = nil
            controllersLock.unlock()
            if let pending { stopCaptureAfterRecording(pending.controller, preservePreview: pending.preservePreview) }
        }
        return try body(previous)
    }
    public func makeRecordingController(outputURL: URL, fileType: AVFileType = .mp4, processors: [FrameProcessor] = []) throws -> CameraRecordingController {
        try makeRecordingController(outputURL: outputURL, fileType: fileType, processors: processors, startsImmediately: false)
    }
    private func makeRecordingController(outputURL: URL, fileType: AVFileType, processors: [FrameProcessor], startsImmediately: Bool) throws -> CameraRecordingController {
        try configureRecording { previous in
            let pipeline = try RecordingPipeline(source: source, outputURL: outputURL, fileType: fileType,
                processors: processors, recorderConfiguration: source.recorderConfiguration, controlsSourceLifecycle: false)
            let controller = CameraRecordingController(existingPipeline: pipeline)
            _beforePublishingRecordingForTesting?()
            recordingController = controller
            source.isRecordingActiveProvider = { [weak controller] in controller?.isRecordingActive ?? false }
            wireRecordingDiagnostics(for: controller, previousController: previous)
            if startsImmediately { controller.start() }
            return controller
        }
    }

    public func start() {
        previewControllerForStart()?.start()
        source.start()
    }

    public func startPreview(
        mode: CameraPreviewController.Mode = .processed,
        processors: [FrameProcessor] = [],
        callbackQueue: DispatchQueue = .main,
        handler: PreviewSink.Handler? = nil
    ) -> CameraPreviewController {
        let controller: CameraPreviewController
        controllersLock.lock(); let retiring = previewNeedsReplacement; controllersLock.unlock()
        if let previewController, !retiring,
           ![CameraPreviewController.State.stopped, .failed].contains(previewController.state) {
            controller = previewController
        } else {
            controller = makePreviewController(
                mode: mode,
                processors: processors,
                callbackQueue: callbackQueue,
                handler: handler
            )
        }
        controller.start()
        source.start()
        return controller
    }

    public func pause() {
        source.pause()
        previewController?.pause()
        recordingController?.pause()
    }

    public func resume() {
        source.resume()
        previewController?.resume()
        recordingController?.resume()
    }

    public func stop() {
        source.stop()
        previewController?.stop()
        recordingController?.stop()
    }

    public func cancel() {
        source.cancel()
        previewController?.stop()
        recordingController?.cancel()
    }

    @discardableResult
    public func startRecording(
        outputURL: URL,
        fileType: AVFileType = .mp4,
        processors: [FrameProcessor] = []
    ) throws -> CameraRecordingController {
        let controller: CameraRecordingController
        if let recordingController,
           recordingController.isRecordingActive {
            controller = recordingController
            controller.start()
        } else {
            controller = try makeRecordingController(
                outputURL: outputURL,
                fileType: fileType,
                processors: processors,
                startsImmediately: true
            )
            previewControllerForStart()?.start()
            source.start()
        }
        return controller
    }

    /// 同一处理结果供录制和只读预览使用；不同配方继续使用独立控制器。
    /// 自动到达录制时限后，独立预览继续运行；只有共享预览时结束本次采集。
    @discardableResult
    public func startSharedRecording(
        outputURL: URL,
        fileType: AVFileType = .mp4,
        processors: [FrameProcessor] = [],
        frameProcessingTimeout: TimeInterval? = nil,
        previewSink: PreviewSink
    ) throws -> CameraRecordingController {
        try configureRecording { previous in
            let pipeline = try RecordingPipeline(source: source, outputURL: outputURL, fileType: fileType,
                processors: processors, recorderConfiguration: source.recorderConfiguration, controlsSourceLifecycle: false,
                sharingPreview: previewSink, frameProcessingTimeout: frameProcessingTimeout)
            let controller = CameraRecordingController(existingPipeline: pipeline)
            pipeline.maximumDurationFinishedHandler = { [weak self, weak controller] in
                if let controller { self?.stopCaptureAfterRecording(controller, preservePreview: true) }
            }
            previewController?.previewPipeline?.cancel()
            previewController = nil
            previewRecipe = nil
            _beforePublishingRecordingForTesting?()
            recordingController = controller
            source.isRecordingActiveProvider = { [weak controller] in controller?.isRecordingActive ?? false }
            wireRecordingDiagnostics(for: controller, previousController: previous)
            controller.start()
            source.start()
            return controller
        }
    }

    public func stopRecording(completion: @escaping (Result<RecordedClip, Error>) -> Void) {
        guard let recordingController else {
            completion(.failure(CameraEngineError.recordingControllerUnavailable))
            return
        }
        recordingController.stopRecording { [weak self, weak recordingController] result in
            if let recordingController { self?.stopCaptureAfterRecording(recordingController, preservePreview: false) }
            completion(result)
        }
    }

    private func stopCaptureAfterRecording(_ controller: CameraRecordingController, preservePreview: Bool) {
        controllersLock.lock()
        guard storedRecordingController === controller else { controllersLock.unlock(); return }
        if creatingRecording {
            // 并发的显式停录优先于只结束共享采集的自动收尾。
            if deferredRecordingStop?.preservePreview != false {
                deferredRecordingStop = (controller, preservePreview)
            }
            controllersLock.unlock()
            return
        }
        let preview = storedPreviewController
        if preservePreview, let preview, [.running, .paused].contains(preview.state) {
            controllersLock.unlock()
            return
        }
        previewNeedsReplacement = true
        source.stop()
        controllersLock.unlock()
        preview?.stop()
    }

    public func cancelRecording() {
        recordingController?.cancel()
        previewController?.stop()
        source.cancel()
    }

    @discardableResult
    public func switchCameraPosition() -> Bool {
        source.switchCameraPosition()
    }

    public func capturePhoto() {
        source.capturePhoto()
    }

    public func capturePhoto(handler: @escaping (CameraPhotoCaptureResult) -> Void) {
        source.photoCaptureHandler = handler
        source.capturePhoto()
    }

    @discardableResult
    public func setFocusMode(_ focusMode: CameraFocusMode) throws -> CameraDeviceSnapshot {
        try deviceController.setFocusMode(focusMode)
    }

    @discardableResult
    public func setLensPosition(_ lensPosition: Float) throws -> CameraDeviceSnapshot {
        try deviceController.setLensPosition(lensPosition)
    }

    @discardableResult
    public func setZoomFactor(_ zoomFactor: CGFloat) throws -> CameraDeviceSnapshot {
        try deviceController.setZoomFactor(zoomFactor)
    }

    @discardableResult
    public func rampZoomFactor(to zoomFactor: CGFloat, rate: Float = 8) throws -> CameraDeviceSnapshot {
        try deviceController.rampZoomFactor(to: zoomFactor, rate: rate)
    }

    @discardableResult
    public func setFocusPoint(_ point: CGPoint, mode: CameraFocusMode? = nil) throws -> CameraDeviceSnapshot {
        try deviceController.setFocusPoint(point, mode: mode)
    }

    @discardableResult
    public func setExposurePoint(_ point: CGPoint, mode: CameraExposureMode? = nil) throws -> CameraDeviceSnapshot {
        try deviceController.setExposurePoint(point, mode: mode)
    }

    @discardableResult
    public func setExposureBias(_ bias: Float) throws -> CameraDeviceSnapshot {
        try deviceController.setExposureBias(bias)
    }

    @discardableResult
    public func setExposureMode(_ exposureMode: CameraExposureMode) throws -> CameraDeviceSnapshot {
        try deviceController.setExposureMode(exposureMode)
    }

    @discardableResult
    public func setCustomExposure(duration: CMTime, iso: Float) throws -> CameraDeviceSnapshot {
        try deviceController.setCustomExposure(duration: duration, iso: iso)
    }

    @discardableResult
    public func setWhiteBalanceMode(_ whiteBalanceMode: CameraWhiteBalanceMode) throws -> CameraDeviceSnapshot {
        try deviceController.setWhiteBalanceMode(whiteBalanceMode)
    }

    @discardableResult
    public func lockWhiteBalanceGains(red: Float, green: Float, blue: Float) throws -> CameraDeviceSnapshot {
        try deviceController.lockWhiteBalanceGains(red: red, green: green, blue: blue)
    }

    @discardableResult
    public func setSmoothAutoFocusEnabled(_ isEnabled: Bool) throws -> CameraDeviceSnapshot {
        try deviceController.setSmoothAutoFocusEnabled(isEnabled)
    }

    @discardableResult
    public func resetSubjectAreaMonitoring(enabled: Bool = true) throws -> CameraDeviceSnapshot {
        try deviceController.resetSubjectAreaMonitoring(enabled: enabled)
    }

    @discardableResult
    public func setTorchActive(_ isActive: Bool, level: Float = 1) throws -> CameraDeviceSnapshot {
        try deviceController.setTorchActive(isActive, level: level)
    }

    @discardableResult
    public func setPreferredFlashMode(_ flashMode: AVCaptureDevice.FlashMode) -> CameraDeviceSnapshot {
        deviceController.setPreferredFlashMode(flashMode)
    }

    @discardableResult
    public func selectPreferredDeviceType(_ deviceType: CameraDeviceType) -> CameraDeviceSnapshot {
        deviceController.selectPreferredDeviceType(deviceType)
    }

    @discardableResult
    public func selectFrameRateRange(_ range: CameraFrameRateRange) throws -> CameraDeviceSnapshot {
        try deviceController.selectFrameRateRange(range)
    }

    private func wireDiagnostics() {
        source.addSessionEventObserver { [weak self] event in
            self?.appendEvent(String(describing: event))
            self?.synchronizeControllers(for: event)
        }
        source.addAuthorizationObserver { [weak self] status in
            self?.appendEvent("auth \(status)")
        }
        deviceController.addEventObserver { [weak self] event in
            self?.appendEvent(String(describing: event))
        }
        advancedOutput.addEventObserver { [weak self] event in
            self?.appendEvent(event.summaryText)
        }
        audioSessionController.addEventObserver { [weak self] event in
            self?.appendEvent(String(describing: event))
        }
    }

    private func wireRecordingDiagnostics(for controller: CameraRecordingController, previousController: CameraRecordingController?) {
        if let recordingEventObserver, let previousController {
            previousController.removeEventObserver(recordingEventObserver)
        }
        recordingEventObserver = controller.addEventObserver { [weak self] event in
            self?.appendEvent("recording \(String(describing: event))")
        }
    }

    private func synchronizeControllers(for event: CameraSessionEvent) {
        switch event {
        case .didPause, .wasInterrupted, .wasInterruptedWhileRecording:
            previewController?.pause()
            if recordingController?.state == .recording {
                recordingController?.pause()
            }
        case .didResume:
            previewController?.resume()
            if recordingController?.state == .paused {
                recordingController?.resume()
            }
        case .interruptionEnded:
            if source.snapshot.isPaused == false {
                previewController?.resume()
                if recordingController?.state == .paused {
                    recordingController?.resume()
                }
            }
        case .didStop:
            previewController?.stop()
        case .willStart, .didStart, .willSwitchPosition, .runtimeError, .systemPressureChanged, .audioRouteChanged, .positionChanged, .authorizationChanged:
            break
        }
    }

    private func appendEvent(_ event: String) {
        recentEventsLock.lock()
        defer { recentEventsLock.unlock() }
        storedRecentEvents.append(event)
        if storedRecentEvents.count > 20 {
            storedRecentEvents.removeFirst(storedRecentEvents.count - 20)
        }
    }
}
#endif
