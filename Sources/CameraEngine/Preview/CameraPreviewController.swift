//
//  CameraPreviewController.swift
//  Kakapos
//
//  Created by Condy on 2026/6/22.
//

import Foundation
@_spi(KakaposCameraPreview) import KakaposMediaCore
import KakaposVideo
import AVFoundation

#if canImport(UIKit) && !os(watchOS)
public final class CameraPreviewController {
    public struct Summary {
        public let mode: Mode
        public let sourceSummaryText: String
        public let pipelineSummaryText: String?
        public let previewState: PreviewSink.State?
        public let controllerState: State
        public let lastFrameIndex: Int64?
        public let lastPresentationTime: CMTime?
        public let lastErrorDescription: String?
        public let sourceSnapshotSummaryText: String?

        public var summaryText: String {
            var text = "mode \(mode) · state \(controllerState) · source \(sourceSummaryText)"
            if let previewState {
                text += " · preview \(previewState)"
            }
            if let lastFrameIndex {
                text += " · frame \(lastFrameIndex)"
            }
            if let lastPresentationTime {
                text += " · presentation \(String(format: "%.2fs", lastPresentationTime.seconds))"
            }
            if let pipelineSummaryText {
                text += " · pipeline \(pipelineSummaryText)"
            }
            if let sourceSnapshotSummaryText {
                text += " · sourceSnapshot \(sourceSnapshotSummaryText)"
            }
            if let lastErrorDescription {
                text += " · error \(lastErrorDescription)"
            }
            return text
        }
    }

    public enum Mode: Equatable, Sendable {
        case raw
        case processed
    }

    public enum State: Equatable, Sendable {
        case idle
        case running
        case paused
        case stopped
        case failed
    }

    private let controlsSourceLifecycle: Bool
    public let source: CameraSource
    public let mode: Mode
    public let previewLayer: AVCaptureVideoPreviewLayer
    public let previewSink: CameraPreviewSink?
    public let previewPipeline: PreviewPipeline?
    public private(set) var controllerState: State = .idle

    public var state: State {
        guard let previewPipeline else { return controllerState }
        switch previewPipeline.state {
        case .idle:
            return controllerState
        case .running:
            return .running
        case .paused:
            return .paused
        case .finishing, .finished, .cancelled:
            return .stopped
        case .failed:
            return .failed
        }
    }

    public var summary: Summary {
        Summary(
            mode: mode,
            sourceSummaryText: source.summaryText,
            pipelineSummaryText: previewPipeline?.summaryText,
            previewState: previewSink?.state,
            controllerState: state,
            lastFrameIndex: previewSink?.snapshot.lastFrameIndex,
            lastPresentationTime: previewSink?.snapshot.lastPresentationTime,
            lastErrorDescription: previewPipeline?.lastErrorDescription,
            sourceSnapshotSummaryText: source.sourceSnapshot.summaryText
        )
    }

    public var summaryText: String {
        summary.summaryText
    }

    public init(
        source: CameraSource,
        mode: Mode = .raw,
        processors: [FrameProcessor] = [],
        callbackQueue: DispatchQueue = .main,
        controlsSourceLifecycle: Bool = true,
        handler: PreviewSink.Handler? = nil
    ) {
        self.source = source
        self.controlsSourceLifecycle = controlsSourceLifecycle
        self.mode = mode
        self.previewLayer = source.previewLayer
        switch mode {
        case .raw:
            self.previewSink = nil
            self.previewPipeline = nil
        case .processed:
            let pipeline = PreviewPipeline(
                source: source,
                processors: processors,
                callbackQueue: callbackQueue,
                controlsSourceLifecycle: controlsSourceLifecycle,
                handler: handler ?? { _, _ in }
            )
            pipeline.previewSink.setFrameDeliveryCondition { [weak source] in source?.acceptsPreviewDelivery($0) ?? true }
            self.previewSink = CameraPreviewSink(sink: pipeline.previewSink)
            self.previewPipeline = pipeline
        }
    }

    public init(
        source: CameraSource,
        mode: Mode = .processed,
        processors: [FrameProcessor] = [],
        callbackQueue: DispatchQueue = .main,
        controlsSourceLifecycle: Bool = true,
        frameHandler: @escaping (MediaFrame) -> Void
    ) {
        self.source = source
        self.controlsSourceLifecycle = controlsSourceLifecycle
        self.mode = mode
        self.previewLayer = source.previewLayer
        if mode == .raw {
            self.previewSink = nil
            self.previewPipeline = nil
        } else {
            let pipeline = PreviewPipeline(source: source, processors: processors, callbackQueue: callbackQueue,
                controlsSourceLifecycle: controlsSourceLifecycle, frameHandler: frameHandler)
            pipeline.previewSink.setFrameDeliveryCondition { [weak source] in source?.acceptsPreviewDelivery($0) ?? true }
            self.previewSink = CameraPreviewSink(sink: pipeline.previewSink)
            self.previewPipeline = pipeline
        }
    }

    public func start() {
        controllerState = .running
        if mode == .raw && controlsSourceLifecycle { source.start() }
        else { previewPipeline?.start() }
    }

    public func pause() {
        controllerState = .paused
        if mode == .raw && controlsSourceLifecycle { source.pause() }
        else { previewPipeline?.pause() }
    }

    public func resume() {
        controllerState = .running
        if mode == .raw && controlsSourceLifecycle { source.resume() }
        else { previewPipeline?.resume() }
    }

    public func stop() {
        controllerState = .stopped
        if mode == .raw && controlsSourceLifecycle { source.stop() }
        else { previewPipeline?.stop() }
    }
}
#endif
