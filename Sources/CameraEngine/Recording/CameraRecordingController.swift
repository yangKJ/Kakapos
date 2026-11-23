//
//  CameraRecordingController.swift
//  Kakapos
//
//  Created by Condy on 2026/6/22.
//

import Foundation
import KakaposMediaCore
import AVFoundation

public final class CameraRecordingController {
    public let source: MediaSource
    public let recorderSink: RecorderSink
    public let pipeline: RecordingPipeline
    public var eventHandler: ((CameraRecordingEvent) -> Void)?
    public var stateChangedHandler: ((RecorderSink.State) -> Void)?
    public var durationChangedHandler: ((CMTime) -> Void)?
    public var finishHandler: ((Result<RecordedClip, Error>) -> Void)?

    private let eventDispatcher = CameraEventDispatcher<CameraRecordingEvent>()
    private let eventLock = NSLock()
    private var terminalEventSent = false
    private var startEventSent = false
    private var preparingEventSent = false

    public var state: RecorderSink.State {
        recorderSink.state
    }

    public var snapshot: RecordingPipeline.Snapshot {
        pipeline.snapshot
    }

    public var summary: RecordingPipeline.Summary {
        pipeline.summary
    }

    public var summaryText: String {
        pipeline.summaryText
    }

    public var outputURL: URL {
        recorderSink.outputURL
    }

    public var recordedClip: RecordedClip? {
        recorderSink.recordedClip
    }

    public var isRecordingActive: Bool {
        state == .preparing || state == .recording || state == .paused
    }

    public init(
        source: MediaSource,
        outputURL: URL,
        fileType: AVFileType = .mp4,
        processors: [FrameProcessor] = [],
        controlsSourceLifecycle: Bool = true
    ) throws {
        self.source = source
        self.pipeline = try RecordingPipeline(
            source: source,
            outputURL: outputURL,
            fileType: fileType,
            processors: processors,
            controlsSourceLifecycle: controlsSourceLifecycle
        )
        self.recorderSink = pipeline.recorderSink
        wireEvents()
    }

#if canImport(UIKit) && !os(watchOS)
    public convenience init(
        configuration: CameraSourceConfiguration = .init(),
        outputURL: URL,
        fileType: AVFileType = .mp4,
        processors: [FrameProcessor] = []
    ) throws {
        let pipeline = try RecordingPipeline(
            configuration: configuration,
            outputURL: outputURL,
            fileType: fileType,
            processors: processors
        )
        self.init(existingPipeline: pipeline)
    }
#endif

    init(existingPipeline: RecordingPipeline) {
        self.source = existingPipeline.source
        self.pipeline = existingPipeline
        self.recorderSink = existingPipeline.recorderSink
        wireEvents()
    }

    @discardableResult
    public func addEventObserver(_ handler: @escaping (CameraRecordingEvent) -> Void) -> UUID {
        eventDispatcher.addObserver(handler)
    }

    public func removeEventObserver(_ token: UUID) {
        eventDispatcher.removeObserver(token)
    }

    public func start() {
        recorderSink.prepareToRecord()
        pipeline.start()
    }

    public func pause() {
        recorderSink.pauseRecording()
    }

    public func resume() {
        recorderSink.resumeRecording()
    }

    public func stop() {
        pipeline.stop()
    }

    public func stopRecording(completion: @escaping (Result<RecordedClip, Error>) -> Void) {
        finishPipeline(notify: { $0.segments.last.map(CameraRecordingEvent.clipCompleted) }, completion: completion)
    }

    private func finishPipeline(notify: @escaping (RecordedClip) -> CameraRecordingEvent?,
                                completion: @escaping (Result<RecordedClip, Error>) -> Void) {
        let recorder = recorderSink
        pipeline.stop { [weak self] terminal in
            if case .failure(let error) = terminal {
                self?.emit(.didFail(error.localizedDescription))
                self?.finishHandler?(.failure(error))
                completion(.failure(error))
                return
            }
            recorder.finishRecording { [weak self] result in
                if case .success(let clip) = result, let event = notify(clip) { self?.emit(event) }
                self?.finishHandler?(result)
                completion(result)
            }
        }
    }

    public func cancel() {
        pipeline.cancel()
    }

    public func finishRecording(completion: @escaping (Result<RecordedClip, Error>) -> Void) {
        finishPipeline(notify: { .clipCountChanged($0.segments.count) }, completion: completion)
    }

    private func wireEvents() {
        recorderSink.durationChangedHandler = { [weak self] duration in
            self?.durationChangedHandler?(duration)
            self?.emit(.durationChanged(duration))
        }
        recorderSink.droppedFrameHandler = { [weak self] metadata in
            self?.emit(.droppedFrame(metadata))
        }

        recorderSink.stateChangedHandler = { [weak self] state in
            self?.stateChangedHandler?(state)
            switch state {
            case .preparing:
                self?.emit(.willStart)
            case .recording:
                self?.emit(.didStart)
            case .paused:
                self?.emit(.didPause)
            case .finishing:
                break
            case .finished:
                self?.emit(.didFinish)
            case .cancelled:
                if let self, self.pipeline.state == .failed { self.emit(.didFail(self.pipeline.lastErrorDescription ?? "录制处理失败")) }
                else { self?.emit(.didCancel) }
            case .failed:
                self?.emit(.didFail(self?.recorderSink.failureError?.localizedDescription ?? "录制失败"))
            case .idle:
                break
            }
        }
    }

    private func emit(_ event: CameraRecordingEvent) {
        eventLock.lock()
        switch event {
        case .didFinish, .didCancel, .didFail:
            guard !terminalEventSent else { eventLock.unlock(); return }
            terminalEventSent = true
        case .didStart:
            guard !startEventSent, !terminalEventSent else { eventLock.unlock(); return }
            startEventSent = true
        case .willStart:
            guard !preparingEventSent, !terminalEventSent else { eventLock.unlock(); return }
            preparingEventSent = true
        default: break
        }
        eventLock.unlock()
        eventHandler?(event)
        eventDispatcher.emit(event)
    }
}
