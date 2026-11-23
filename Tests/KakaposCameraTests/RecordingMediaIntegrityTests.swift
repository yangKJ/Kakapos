// 作者：Condy
#if os(macOS)
import AudioToolbox
import AVFoundation
import CoreVideo
import XCTest
@testable import KakaposCamera
import KakaposMediaCore
import KakaposTimeline
import KakaposVideo

final class RecordingMediaIntegrityTests: XCTestCase {
    private var files: [URL] = []
    override func tearDown() { files.forEach { try? FileManager.default.removeItem(at: $0) }; super.tearDown() }
    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
    private func url(_ suffix: String = "mp4") -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + suffix); files.append(value); return value
    }
    private func video(_ seconds: Double, duration: Double = 1.0 / 30) throws -> PixelBufferFrame {
        var value: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &value), kCVReturnSuccess)
        let buffer = try XCTUnwrap(value); CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 128, CVPixelBufferGetBytesPerRow(buffer) * 64); CVPixelBufferUnlockBaseAddress(buffer, [])
        return PixelBufferFrame(pixelBuffer: buffer, metadata: .init(presentationTime: time(seconds), duration: time(duration)))
    }
    private func audio(_ seconds: Double) throws -> SampleBufferFrame {
        var asbd = AudioStreamBasicDescription(mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?; var block: CMBlockBuffer?; var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format), noErr)
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 2048,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 2048, flags: 0, blockBufferOut: &block), noErr)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: try XCTUnwrap(block), offsetIntoDestination: 0, dataLength: 2048)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100), presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 44_100), decodeTimeStamp: .invalid)
        var size = 2
        XCTAssertEqual(CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1024,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample), noErr)
        return SampleBufferFrame(sampleBuffer: try XCTUnwrap(sample))
    }
    private func append(_ frame: MediaFrame, to sink: RecorderSink) {
        let end = Date().addingTimeInterval(3)
        while !sink._videoInputReadyForTesting && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
        let done = expectation(description: "帧接收")
        sink.consume(frame) { result in if case .failure(let error) = result { XCTFail("\(error)") }; done.fulfill() }
        wait(for: [done], timeout: 5)
    }
    private func finish(_ sink: RecorderSink) throws -> RecordedClip {
        let done = expectation(description: "真实录制收尾"); var value: RecordedClip?
        sink.finishRecording { result in
            switch result { case .success(let clip): value = clip; case .failure(let error): XCTFail("\(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 10); return try XCTUnwrap(value)
    }
    private func count(_ url: URL) throws -> Int {
        let asset = AVURLAsset(url: url); let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first), outputSettings: nil)
        reader.add(output); XCTAssertTrue(reader.startReading()); var count = 0
        while let sample = output.copyNextSampleBuffer() { count += CMSampleBufferGetNumSamples(sample) }
        XCTAssertEqual(reader.status, .completed); return count
    }
    func testCallbacksCanReadSnapshotPauseResumeAndFinishWithoutDeadlock() throws {
        let sink = try RecorderSink(outputURL: url()); let done = expectation(description: "回调控制完成")
        var controlled = false
        sink.durationChangedHandler = { [weak sink] _ in
            guard let sink, !controlled else { return }; controlled = true
            XCTAssertEqual(sink.snapshot.state, .recording)
            sink.pauseRecording(); XCTAssertEqual(sink.snapshot.state, .paused)
            sink.resumeRecording(); XCTAssertEqual(sink.snapshot.state, .recording)
            sink.finishRecording { result in
                if case .failure(let error) = result { XCTFail("\(error)") }
                XCTAssertEqual(sink.snapshot.state, .finished); done.fulfill()
            }
        }
        append(try video(0), to: sink); wait(for: [done], timeout: 10); XCTAssertTrue(controlled)
    }
    func testRepeatedPauseMatrixPreservesVFRAndNonzeroOrigin() throws {
        for origin in [0.0, 60.0] { for explicit in [false, true] {
            let sink = try RecorderSink(outputURL: url())
            for phase in 0..<3 {
                let raw = origin + Double(phase) * 1.1
                for offset in [0.0, 1.0 / 30, phase == 2 ? 1.0 / 30 + 0.5 : 2.0 / 30] {
                    let before = sink.snapshot.lastPresentationTime
                    append(try video(raw + offset), to: sink)
                    if phase == 2 && offset > 0.5, let before { XCTAssertEqual((sink.snapshot.lastPresentationTime! - before).seconds, 0.5, accuracy: 0.0001) }
                }
                if phase < 2 {
                    if explicit { sink.pauseRecording(at: time(raw + 0.1)) } else { sink.pauseRecording() }
                    XCTAssertGreaterThanOrEqual(sink.snapshot.pausedAt!.seconds, origin)
                    sink.resumeRecording()
                }
            }
            let clip = try finish(sink)
            XCTAssertEqual(sink.recordingCadence.videoFrameCount, 9); XCTAssertEqual(sink.recordingCadence.droppedVideoFrames, 0)
            XCTAssertEqual(clip.duration.seconds, 0.2 + 0.5 + 2.0 / 30, accuracy: 0.0001)
            XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.002)
        } }
    }
    func testRecordingSessionClockMatrixDoesNotAccumulateOldOffsets() {
        for origin in [0.0, 60.0] { for pauses in [0, 1, 2, 10] { for fps in [24, 30, 60] { for vfr in [false, true] {
            let session = RecordingSession(); let step = 1.0 / Double(fps); let active = 3 * step + (vfr ? 0.5 : 0)
            var raw = origin
            for phase in 0...pauses {
                if phase > 0 { session.resume(at: time(raw)) }
                for offset in [0.0, step, 2 * step + (vfr ? 0.5 : 0)] { session.markVideoFrame(at: session.normalizedTime(for: time(raw + offset)), duration: time(step)) }
                let end = raw + active
                session.pause(at: time(end)); session.finalizeCurrentClipIfNeeded(preferredEndTime: session.normalizedTime(for: time(end)))
                raw = end + 1.25
            }
            XCTAssertEqual(session.snapshot().totalDuration.seconds, Double(pauses + 1) * active, accuracy: 0.0002)
            XCTAssertEqual(session.clips.count, pauses + 1)
        } } } }
    }
    func testAllFramesAndDurationsSurviveRecordedClipBridge() throws {
        for origin in [0.0, 60.0] { for frames in [1, 2, 30] {
            let sink = try RecorderSink(outputURL: url())
            for index in 0..<frames { append(try video(origin + Double(index) / 30), to: sink) }
            let clip = try finish(sink)
            XCTAssertEqual(clip.duration.seconds, Double(frames) / 30, accuracy: 0.0001)
            XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.002)
            XCTAssertNotNil(clip.generatedPreviewImage(at: clip.thumbnailTime ?? .zero))
            let output = url(); let job = try XCTUnwrap(clip.makeExportJob(outputURL: output, renderSize: CGSize(width: 64, height: 64)))
            let done = expectation(description: "录制桥接导出")
            job.export { result in if case .failure(let error) = result { XCTFail("\(error)") }; done.fulfill() }
            wait(for: [done], timeout: 10)
            XCTAssertEqual(try count(sink.outputURL), frames); XCTAssertEqual(try count(output), frames)
        } }
    }
    func testResumeAlignmentPreservesAudioOffsetRegardlessOfArrivalOrder() throws {
        for audioFirst in [true, false] {
            let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
            for phase in 0..<2 {
                let raw = Double(phase) * 10
                let frames: [MediaFrame] = audioFirst ? [try audio(raw + 0.01), try video(raw)] : [try video(raw), try audio(raw + 0.01)]
                for frame in frames { append(frame, to: sink) }
                if phase == 0 { sink.pauseRecording(); sink.resumeRecording() }
            }
            let clip = try finish(sink)
            XCTAssertEqual(sink.recordingCadence.videoFrameCount, 2); XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 2)
            XCTAssertEqual(sink.recordingCadence.audioVideoStartOffsetSeconds ?? -1, 0.01, accuracy: 0.0001)
            XCTAssertTrue(clip.containsAudio); XCTAssertTrue(clip.containsVideo)
            XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.005)
        }
    }
    func testAudioOnlyDurationIncludesLastBufferAndMaximumDuration() throws {
        let sink = try RecorderSink(outputURL: url("m4a"), fileType: .m4a, configuration: .init(includesVideo: false, includesAudio: true))
        sink.maximumDuration = CMTime(value: 2048, timescale: 44_100)
        append(try audio(60), to: sink); append(try audio(60 + 1024.0 / 44_100), to: sink)
        let clip = try finish(sink)
        XCTAssertEqual(clip.duration.seconds, 2048.0 / 44_100, accuracy: 0.0001)
        XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.005)
    }
    func testAudioTailRemainsAvailableToTimelineBridge() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        append(try video(0), to: sink); append(try audio(0), to: sink)
        append(try video(1.0 / 30), to: sink)
        for index in 1..<6 { append(try audio(Double(index) * 1024 / 44_100), to: sink) }
        let clip = try finish(sink)
        let compiled = try XCTUnwrap(clip.makeTimelinePipeline(renderSize: CGSize(width: 64, height: 64))).compile()
        XCTAssertTrue(compiled.isValid, "\(compiled.diagnostics)")
        XCTAssertGreaterThan(clip.duration.seconds, 2.0 / 30)
        XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.005)
    }
    func testControllerEventsAreAuthoritativeAndExactlyOnce() throws {
        let source = ManualCameraSource(); let controller = try CameraRecordingController(source: source, outputURL: url())
        var starts = 0; var finishes = 0; let finished = expectation(description: "真实完成事件")
        controller.eventHandler = { [weak controller] event in
            switch event {
            case .didStart: starts += 1
            case .didFinish:
                finishes += 1; XCTAssertEqual(controller?.state, .finished); XCTAssertNotNil(controller?.recordedClip); finished.fulfill()
            default: break
            }
        }
        controller.start(); controller.start(); XCTAssertEqual(controller.state, .preparing); XCTAssertEqual(starts, 0); XCTAssertEqual(source.starts, 1)
        append(try video(0), to: controller.recorderSink)
        let done = expectation(description: "控制器返回结果")
        controller.stopRecording { result in if case .failure(let error) = result { XCTFail("\(error)") }; done.fulfill() }
        wait(for: [done, finished], timeout: 10); XCTAssertEqual(starts, 1); XCTAssertEqual(finishes, 1)
    }
    func testRecorderReleasesAfterFinishAndCancel() throws {
        for cancelled in [false, true] {
            var sink: RecorderSink? = try RecorderSink(outputURL: url())
            weak var weakSink = sink
            append(try video(0), to: sink!)
            if cancelled {
                sink?.cancel()
                let done = expectation(description: "取消收口")
                sink?.finishRecording { _ in done.fulfill() }; wait(for: [done], timeout: 5)
            } else { _ = try finish(sink!) }
            sink = nil
            let end = Date().addingTimeInterval(2)
            while weakSink != nil && Date() < end { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
            XCTAssertNil(weakSink)
        }
    }
    func testStopDeadlineRejectsLateFramesEvenWhenProcessorCancellationBlocks() throws {
        let source = ManualCameraSource()
        let output = url()
        let previous = Data([1, 2, 3])
        try previous.write(to: output)
        let entered = expectation(description: "处理器已受理")
        let cancelling = expectation(description: "进入处理器的阻塞取消")
        let releaseCancellation = DispatchSemaphore(value: 0)
        defer { releaseCancellation.signal() }
        let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() }, onCancel: {
            cancelling.fulfill()
            _ = releaseCancellation.wait(timeout: .now() + 5)
        })
        let pipeline = try RecordingPipeline(source: source, outputURL: output,
            processors: [processor], sourceDrainTimeout: 0.15)
        pipeline.start()
        source.delegate?.mediaSource(source, didOutput: try video(0))
        wait(for: [entered], timeout: 2)

        let stopped = expectation(description: "两个停止请求返回同一个超时")
        stopped.expectedFulfillmentCount = 2
        for _ in 0..<2 {
            pipeline.stop { result in
                if case .failure(MediaCoreError.sourceDrainTimedOut) = result {} else { XCTFail("\(result)") }
                stopped.fulfill()
            }
        }
        wait(for: [stopped, cancelling], timeout: 2)
        XCTAssertEqual(pipeline.state, .failed)
        let deadline = Date().addingTimeInterval(2)
        while pipeline.recorderSink.state != .cancelled, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertEqual(pipeline.recorderSink.state, .cancelled)

        let replacement = try RecorderSink(outputURL: output)
        processor.completeAll()
        XCTAssertEqual(try Data(contentsOf: output), previous)
        replacement.cancel()
    }

    func testSourceTerminationStartsDrainDeadlineBeforeProcessorCompletes() throws {
        let source = ManualCameraSource()
        let entered = expectation(description: "处理器已受理")
        let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() })
        let pipeline = try RecordingPipeline(source: source, outputURL: url(),
            processors: [processor], sourceDrainTimeout: 0.15)
        let failed = expectation(description: "源端停止触发排空超时")
        pipeline.pipeline.errorHandler = { error in
            if case MediaCoreError.sourceDrainTimedOut = error {} else { XCTFail(error.localizedDescription) }
            failed.fulfill()
        }
        pipeline.start()
        source.delegate?.mediaSource(source, didOutput: try video(0))
        wait(for: [entered], timeout: 2)
        source.stop()
        wait(for: [failed], timeout: 2)
        XCTAssertEqual(pipeline.state, .failed)
        processor.completeAll()
    }

    func testSmallVideoAdmissionBudgetKeepsAudioIndependentAndPublishesAcceptedFrames() throws {
        let source = ManualCameraSource()
        let output = url()
        let entered = expectation(description: "只接纳预算内的两帧")
        entered.expectedFulfillmentCount = 2
        let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() })
        let pipeline = try RecordingPipeline(source: source, outputURL: output, processors: [processor],
            recorderConfiguration: .init(includesAudio: true), maximumInFlightVideoFrames: 2)
        XCTAssertEqual(pipeline.maximumInFlightVideoFrames, 2)
        pipeline.start()
        for index in 0..<8 {
            source.delegate?.mediaSource(source, didOutput: try video(Double(index) / 30))
        }
        source.delegate?.mediaSource(source, didOutput: try audio(0.01))
        wait(for: [entered], timeout: 2)
        XCTAssertEqual(pipeline.pipeline.droppedSourceFrameCount, 6)
        processor.completeAll()

        let stopped = expectation(description: "输出包含已接纳的视频和音频")
        pipeline.stop { result in
            if case .failure(let error) = result { XCTFail(error.localizedDescription) }
            stopped.fulfill()
        }
        wait(for: [stopped], timeout: 5)
        XCTAssertEqual(try count(output), 2)
        XCTAssertEqual(pipeline.recorderSink.recordedClip?.recordingCadence?.audioSampleBufferCount, 1)
    }

    func testVideoBudgetBoundsRetained4KP010SourceFrames() throws {
        for capacity in [6, 2] {
            let source = ManualCameraSource()
            let entered = expectation(description: "接纳 \(capacity) 个 4K 源帧")
            entered.expectedFulfillmentCount = capacity
            let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() })
            let pipeline = try RecordingPipeline(source: source, outputURL: url(),
                processors: [processor], maximumInFlightVideoFrames: capacity)
            pipeline.start()
            defer { pipeline.cancel(); processor.completeAll() }

            var frames: [WeakRecordingSourceFrame] = []
            for index in 0..<8 {
                try autoreleasepool {
                    var buffer: CVPixelBuffer?
                    let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
                    let status = CVPixelBufferCreate(nil, 3840, 2160, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, attributes, &buffer)
                    XCTAssertEqual(status, kCVReturnSuccess)
                    let frame = OwnedRecordingSourceFrame(try XCTUnwrap(buffer), at: time(Double(index) / 30))
                    frames.append(WeakRecordingSourceFrame(value: frame))
                    source.delegate?.mediaSource(source, didOutput: frame)
                }
            }
            wait(for: [entered], timeout: 2)
            let retainedCount = frames.filter { $0.value != nil }.count
            let retainedBytes = frames.compactMap { $0.value.map { CVPixelBufferGetDataSize($0.buffer) } }.reduce(0, +)
            XCTAssertEqual(retainedCount, capacity)
            XCTAssertEqual(pipeline.pipeline.droppedSourceFrameCount, 8 - capacity)
            XCTAssertGreaterThan(retainedBytes, 0)
            print("4K P010 在途预算 \(capacity)，持有源帧 \(retainedCount)，缓冲字节 \(retainedBytes)")
        }
    }

    func testAsynchronousSinkFailureUsesPipelineFailureTerminalOnlyOnce() throws {
        enum Failure: Error { case injected }
        let source = ManualCameraSource(); let pipeline = try RecordingPipeline(source: source, outputURL: url())
        let failed = expectation(description: "异步编码错误")
        let cleanedUp = expectation(description: "源端后台清理完成")
        source.onCancel = { cleanedUp.fulfill() }
        pipeline.pipeline.errorHandler = { error in XCTAssertTrue(error is Failure); failed.fulfill() }
        pipeline.start()
        pipeline.recorderSink.notifyRuntimeFailure(Failure.injected)
        pipeline.recorderSink.notifyRuntimeFailure(Failure.injected)
        wait(for: [failed, cleanedUp], timeout: 5)
        XCTAssertEqual(pipeline.state, .failed); XCTAssertEqual(source.cancels, 1)
    }

    func testBlockingRuntimeErrorObserverDoesNotDelayAnyStopResult() throws {
        let source = ManualCameraSource()
        let output = url()
        let previous = Data([4, 2])
        try previous.write(to: output)
        let recording = try RecordingPipeline(source: source, outputURL: output,
            recorderConfiguration: .init(includesAudio: false, videoDrainTimeout: 0.12),
            sourceDrainTimeout: 0.08)
        let observerEntered = expectation(description: "公开错误观察者阻塞")
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        recording.recorderSink.runtimeErrorHandler = { error in
            if case RecorderSink.RecorderError.noRecordedMedia = error {} else { XCTFail("\(error)") }
            observerEntered.fulfill()
            _ = unblock.wait(timeout: .now() + 5)
        }

        let initial = expectation(description: "已登记的两次停录都收到写入失败")
        initial.expectedFulfillmentCount = 2
        recording.start()
        for _ in 0..<2 {
            recording.stop { result in
                XCTAssertTrue(Thread.isMainThread)
                if case .failure(RecorderSink.RecorderError.noRecordedMedia) = result {} else { XCTFail("\(result)") }
                initial.fulfill()
            }
        }
        wait(for: [initial, observerEntered], timeout: 2)
        XCTAssertEqual(recording.recorderSink.state, .failed)
        XCTAssertEqual(recording.state, .failed)

        let replayed = expectation(description: "低层重读同一终态")
        recording.recorderSink.finishRecording { result in
            if case .failure(RecorderSink.RecorderError.noRecordedMedia) = result {} else { XCTFail("\(result)") }
            replayed.fulfill()
        }
        wait(for: [replayed], timeout: 2)
        XCTAssertEqual(try Data(contentsOf: output), previous)
    }

    func testBoundedStopPublishesTheFirstFailureOrCancellationBeforeProcessorCleanupReturns() throws {
        enum Failure: Error { case injected }
        for terminalState: MediaPipeline.State in [.failed, .cancelled] {
            for stopFirst in [false, true] {
                let source = ManualCameraSource()
                let entered = expectation(description: "处理器已接纳")
                let cleaning = expectation(description: "外部取消已阻塞")
                let release = DispatchSemaphore(value: 0)
                defer { release.signal() }
                let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() }, onCancel: {
                    cleaning.fulfill()
                    _ = release.wait(timeout: .now() + 5)
                })
                let recording = try RecordingPipeline(source: source, outputURL: url(),
                    processors: [processor], sourceDrainTimeout: 1)
                recording.start()
                source.delegate?.mediaSource(source, didOutput: try video(0))
                wait(for: [entered], timeout: 2)
                let finished = expectation(description: "首个终态在释放清理之前交付")
                finished.expectedFulfillmentCount = 2
                let askToStop = {
                    recording.stop { result in
                        XCTAssertTrue(Thread.isMainThread)
                        XCTAssertEqual(recording.state, terminalState)
                        switch (terminalState, result) {
                        case (.failed, .failure(Failure.injected)),
                             (.cancelled, .failure(MediaCoreError.processingCancelled)): break
                        default: XCTFail("终态错误被替换：\(result)")
                        }
                        finished.fulfill()
                    }
                }
                if stopFirst { askToStop() }
                let pipeline = recording.pipeline
                DispatchQueue.global(qos: .userInitiated).async {
                    if terminalState == .failed { pipeline.fail(with: Failure.injected) }
                    else { pipeline.cancel() }
                }
                wait(for: [cleaning], timeout: 2)
                if !stopFirst {
                    askToStop()
                }
                askToStop()
                wait(for: [finished], timeout: 0.8)
                processor.completeAll()
                XCTAssertFalse(FileManager.default.fileExists(atPath: recording.recorderSink.outputURL.path))
            }
        }
    }

    func testDurationLimitSealsOnlyRecorderAcceptedFramesAndReplaysTheSameClip() throws {
        for sharedSource in [false, true] {
            for stopFirst in [false, true] {
                let source = ManualCameraSource()
                let output = url()
                let entered = expectation(description: "含截点帧在内的两帧都已接纳")
                entered.expectedFulfillmentCount = 2
                let cancelled = expectation(description: "未抵达录制器的帧已取消")
                let release = DispatchSemaphore(value: 0)
                defer { release.signal() }
                let processor = DeferredRecordingProcessor(onFrame: { entered.fulfill() }, onCancel: {
                    cancelled.fulfill()
                    _ = release.wait(timeout: .now() + 5)
                })
                let recording = try RecordingPipeline(source: source, outputURL: output, processors: [processor],
                    controlsSourceLifecycle: !sharedSource, sourceDrainTimeout: 1)
                let sourceStopped = sharedSource ? nil : expectation(description: "独占的源随录制结束")
                if let sourceStopped { source.onStop = { sourceStopped.fulfill() } }
                let controller = CameraRecordingController(existingPipeline: recording)
                controller.recorderSink.maximumDuration = time(0.02)
                controller.start()
                source.delegate?.mediaSource(source, didOutput: try video(0))
                source.delegate?.mediaSource(source, didOutput: try video(1))
                wait(for: [entered], timeout: 2)

                let firstStop = stopFirst ? expectation(description: "手动停录与时限共用成片") : nil
                if let firstStop {
                    controller.stopRecording { result in
                        XCTAssertEqual(try? result.get().outputURL, output)
                        firstStop.fulfill()
                    }
                }
                let finished = expectation(description: "录制管线自动进入完成")
                recording.pipeline.stateHandler = { if $0 == .finished { finished.fulfill() } }
                processor.completeFirst()
                wait(for: [finished, cancelled] + [firstStop, sourceStopped].compactMap { $0 }, timeout: 5)
                XCTAssertEqual(recording.state, .finished)
                XCTAssertEqual(controller.state, .finished)
                XCTAssertEqual(try count(output), 1)

                processor.completeAll()
                source.delegate?.mediaSource(source, didOutput: try video(2))
                let replayed = expectation(description: "两种入口返回同一个已发布的片段")
                replayed.expectedFulfillmentCount = 2
                let expected = try XCTUnwrap(controller.recordedClip)
                let match: (Result<RecordedClip, Error>) -> Void = { result in
                    XCTAssertEqual(try? result.get().outputURL, expected.outputURL)
                    XCTAssertEqual(try? result.get().duration, expected.duration)
                    replayed.fulfill()
                }
                controller.stopRecording(completion: match)
                controller.finishRecording(completion: match)
                wait(for: [replayed], timeout: 2)
                XCTAssertEqual(source.stops, sharedSource ? 0 : 1)
                XCTAssertEqual(try count(output), 1)
            }
        }
    }

    func testFrameTimeoutPublishesOriginalErrorBeforeBlockingOperationCancellation() throws {
        let source = ManualCameraSource()
        let cleaning = expectation(description: "处理器正在阻塞清理")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let processor = DeferredRecordingProcessor(onFrame: {}, onCancel: {
            cleaning.fulfill()
            _ = release.wait(timeout: .now() + 5)
        })
        let recording = try RecordingPipeline(source: source, outputURL: url(), processors: [processor],
            frameProcessingTimeout: 0.15, sourceDrainTimeout: 2)
        recording.start()
        source.delegate?.mediaSource(source, didOutput: try video(0))
        wait(for: [cleaning], timeout: 3)
        let stopped = expectation(description: "等待停录无需等待处理器清理")
        recording.stop { result in
            if case .failure(MediaCoreError.frameProcessingTimedOut) = result {} else { XCTFail("\(result)") }
            stopped.fulfill()
        }
        wait(for: [stopped], timeout: 0.8)
        XCTAssertEqual(recording.state, .failed)
    }

    #if DEBUG
    func testDurationLimitSharesWriterFailureAndKeepsExistingDestination() throws {
        let source = ManualCameraSource()
        let output = url()
        let previous = Data([0, 1, 2])
        try previous.write(to: output)
        let recording = try RecordingPipeline(source: source, outputURL: output,
            recorderConfiguration: .init(includesAudio: false, videoDrainTimeout: 0.15))
        recording.recorderSink.maximumDuration = time(0.02)
        recording.recorderSink._holdVideoDrainForTesting = true
        let failed = expectation(description: "自动封装进入写入失败终态")
        recording.pipeline.stateHandler = { if $0 == .failed { failed.fulfill() } }
        recording.start()
        source.delegate?.mediaSource(source, didOutput: try video(0))
        wait(for: [failed], timeout: 3)
        let stopped = expectation(description: "手动停录收到自动封装的原始错误")
        CameraRecordingController(existingPipeline: recording).stopRecording { result in
            if case .failure(RecorderSink.RecorderError.videoDrainTimedOut) = result {} else { XCTFail("\(result)") }
            stopped.fulfill()
        }
        wait(for: [stopped], timeout: 2)
        XCTAssertNil(recording.recorderSink.recordedClip)
        XCTAssertEqual(try Data(contentsOf: output), previous)
    }
    #endif
}

private final class OwnedRecordingSourceFrame: MediaFrame {
    let buffer: CVPixelBuffer
    var metadata: FrameMetadata

    init(_ buffer: CVPixelBuffer, at time: CMTime) {
        self.buffer = buffer
        self.metadata = FrameMetadata(presentationTime: time)
    }
}

private struct WeakRecordingSourceFrame {
    weak var value: OwnedRecordingSourceFrame?
}

private final class DeferredRecordingProcessor: CancellableFrameProcessor {
    private let lock = NSLock()
    private let onFrame: () -> Void
    private let onCancel: () -> Void
    private var pending: [(MediaFrame, (Result<MediaFrame, Error>) -> Void)] = []

    init(onFrame: @escaping () -> Void, onCancel: @escaping () -> Void = {}) {
        self.onFrame = onFrame
        self.onCancel = onCancel
    }

    func process(_ frame: MediaFrame, completion: @escaping (Result<MediaFrame, Error>) -> Void) {
        _ = processCancellable(frame, completion: completion)
    }

    func processCancellable(
        _ frame: MediaFrame,
        completion: @escaping (Result<MediaFrame, Error>) -> Void
    ) -> FrameProcessingOperation {
        lock.lock()
        pending.append((frame, completion))
        lock.unlock()
        onFrame()
        return FrameProcessingCancellation(onCancel)
    }

    func completeAll() {
        lock.lock()
        let accepted = pending
        pending.removeAll()
        lock.unlock()
        accepted.forEach { $0.1(.success($0.0)) }
    }

    func completeFirst() {
        lock.lock()
        let first = pending.removeFirst()
        lock.unlock()
        first.1(.success(first.0))
    }
}

private final class ManualCameraSource: MediaSource {
    weak var delegate: MediaSourceDelegate?
    private let lock = NSLock()
    private var stopCount = 0
    private var cancelCount = 0
    var starts = 0
    var stops: Int { lock.lock(); defer { lock.unlock() }; return stopCount }
    var cancels: Int { lock.lock(); defer { lock.unlock() }; return cancelCount }
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    func start() { starts += 1 }
    func pause() {}
    func resume() {}
    func stop() {
        lock.lock(); stopCount += 1; lock.unlock()
        delegate?.mediaSourceDidFinish(self)
        onStop?()
    }
    func cancel() {
        lock.lock(); cancelCount += 1; lock.unlock()
        onCancel?()
    }
}
extension RecordingMediaIntegrityTests {
    func testAudioOnlyResumeDrainsAcceptedPacketsAtFinish() throws {
        for origin in [0.0, 60.0] {
            let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
            append(try video(origin), to: sink)
            append(try audio(origin + 0.01), to: sink)
            sink.pauseRecording()
            sink.resumeRecording()
            append(try audio(origin + 1), to: sink)
            append(try audio(origin + 1 + 1024.0 / 44_100), to: sink)
            let clip = try finish(sink)
            XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 3)
            XCTAssertEqual(sink.recordingCadence.droppedAudioBuffers, 0)
            XCTAssertEqual(clip.segments.count, 2)
            XCTAssertEqual(clip.duration.seconds, 1.0 / 30 + 2048.0 / 44_100, accuracy: 0.001)
            XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.003)
            XCTAssertNotNil(AVURLAsset(url: sink.outputURL).tracks(withMediaType: .audio).first)
        }
    }

    func testAudioOnlyResumeTimerDrainsBeforeBudgetExhaustion() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        append(try video(0), to: sink)
        append(try audio(0.01), to: sink)
        sink.pauseRecording()
        sink.resumeRecording()
        append(try audio(1), to: sink)
        let end = Date().addingTimeInterval(2)
        while sink.recordingCadence.audioSampleBufferCount < 2 && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 2)
        for index in 1..<13 {
            let ready = Date().addingTimeInterval(2)
            while !sink._audioInputReadyForTesting && Date() < ready { Thread.sleep(forTimeInterval: 0.001) }
            append(try audio(1 + Double(index) * 1024.0 / 44_100), to: sink)
        }
        let clip = try finish(sink)
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 14)
        XCTAssertEqual(sink.recordingCadence.droppedAudioBuffers, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sink.outputURL.path))
    }

    func testLateVideoOverlappingAudioResumeBoundaryRetainsValidFrame() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        append(try video(0), to: sink)
        append(try audio(0.01), to: sink)
        sink.pauseRecording()
        sink.resumeRecording()
        append(try audio(1.01), to: sink)
        let end = Date().addingTimeInterval(2)
        while sink.recordingCadence.audioSampleBufferCount < 2 && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
        append(try video(1), to: sink)
        let clip = try finish(sink)
        XCTAssertEqual(sink.recordingCadence.videoFrameCount, 2)
        XCTAssertEqual(try count(sink.outputURL), 2)
        XCTAssertEqual(sink.recordingCadence.droppedVideoFrames, 0)
        XCTAssertEqual(AVURLAsset(url: sink.outputURL).duration.seconds, clip.duration.seconds, accuracy: 0.003)
    }

    func testCameraStartupAudioIsBoundedAndClosesOnFirstVideo() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        sink.trimsCaptureStartupAudio = true
        let packetDuration = 1024.0 / 44_100
        for index in 0..<140 {
            append(try audio(Double(index) * packetDuration), to: sink)
        }
        XCTAssertEqual(sink.startupAudioPrerollTrimmedCount, 12)
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 0)
        append(try video(0.1), to: sink)
        XCTAssertEqual(sink.recordingCadence.videoFrameCount, 0)
        append(try video(3.3), to: sink)
        append(try audio(3.31), to: sink)
        let clip = try finish(sink)
        XCTAssertEqual(sink.startupAudioPrerollTrimmedCount, 140)
        XCTAssertEqual(clip.recordingCadence?.videoFrameCount, 1)
        XCTAssertEqual(clip.recordingCadence?.audioSampleBufferCount, 1)
        XCTAssertEqual(clip.recordingCadence?.droppedAudioBuffers, 0)
        XCTAssertEqual(try XCTUnwrap(clip.recordingCadence?.audioVideoStartOffsetSeconds), 0.01, accuracy: 0.002)
    }

    func testInitialAudioPrefixStillRequiresVideoAndRetainsOverflowFailure() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        for index in 0..<13 {
            let done = expectation(description: "初始音频预算")
            sink.consume(try audio(Double(index) * 1024.0 / 44_100)) { result in
                if index == 12 {
                    guard case .failure(MediaCoreError.audioDeliveryOverflow) = result else { return XCTFail("真实溢出不能静默成功") }
                } else if case .failure(let error) = result { XCTFail("\(error)") }
                done.fulfill()
            }
            wait(for: [done], timeout: 3)
        }
        XCTAssertEqual(sink.state, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.outputURL.path))
    }

    func testVideoOnlyResumeCanFinishWithExistingAudioTrack() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        append(try video(0), to: sink)
        append(try audio(0.01), to: sink)
        sink.pauseRecording()
        sink.resumeRecording()
        append(try video(1), to: sink)
        let clip = try finish(sink)
        XCTAssertEqual(sink.recordingCadence.videoFrameCount, 2)
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 1)
        XCTAssertEqual(try count(sink.outputURL), 2)
    }

    func testAudioOnlyResumeCancellationResolvesAndRemovesFile() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        append(try video(0), to: sink)
        append(try audio(0.01), to: sink)
        sink.pauseRecording()
        sink.resumeRecording()
        append(try audio(1), to: sink)
        sink.cancel()
        let done = expectation(description: "恢复暂存取消")
        sink.finishRecording { result in
            if case .success = result { XCTFail("取消不能交付成功") }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(sink.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.outputURL.path))
    }

    func testResumedAudioTriggersMaximumDurationWithNoNewVideo() throws {
        let sink = try RecorderSink(outputURL: url(), configuration: .init(includesAudio: true))
        sink.maximumDuration = time(0.07)
        append(try video(0), to: sink)
        append(try audio(0.01), to: sink)
        sink.pauseRecording()
        sink.resumeRecording()
        append(try audio(1), to: sink)
        append(try audio(1 + 1024.0 / 44_100), to: sink)
        let end = Date().addingTimeInterval(5)
        while sink.state != .finished && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
        XCTAssertEqual(sink.state, .finished)
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 3)
        XCTAssertGreaterThanOrEqual(sink.recordedClip?.duration.seconds ?? 0, 0.07)
    }
}
#endif

#if os(macOS)
extension RecordingMediaIntegrityTests {
    func testOwnedSourceStopCannotBlockMainThreadTerminalDelivery() throws {
        let source = ManualCameraSource()
        let entered = expectation(description: "源已收到停录")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        source.onStop = { entered.fulfill(); _ = release.wait(timeout: .now() + 3) }
        let recording = try RecordingPipeline(source: source, outputURL: url(), sourceDrainTimeout: 0.1)
        recording.start()
        let stopped = expectation(description: "源仍阻塞时主线程已收到超时")
        recording.stop { result in
            XCTAssertTrue(Thread.isMainThread)
            if case .failure(MediaCoreError.sourceDrainTimedOut) = result {} else { XCTFail("\(result)") }
            stopped.fulfill()
        }
        wait(for: [entered, stopped], timeout: 2)
        XCTAssertEqual(recording.state, .failed)
    }

    func testAuxiliarySinkFailureCannotReplaceAnAlreadyPublishedClip() throws {
        let source = ManualCameraSource()
        let output = url()
        let recording = try RecordingPipeline(source: source, outputURL: output,
            recorderConfiguration: .init(includesAudio: false))
        let auxiliary = DeferredRecorderTestSink()
        recording.pipeline.sinks.append(auxiliary)
        recording.start()
        let first = expectation(description: "首帧已交付")
        try XCTUnwrap(source.delegate).mediaSource(source, didOutput: try video(0)) { _ in first.fulfill() }
        wait(for: [first], timeout: 3)
        let stopped = expectation(description: "辅助输出失败后仍交付已提交的成片")
        recording.stop { result in
            if case .failure = result { XCTFail("辅助输出不能覆盖已发布录像的结果") }
            stopped.fulfill()
        }
        let writer = expectation(description: "录像文件先完成发布")
        recording.recorderSink.finishRecording { result in
            XCTAssertEqual(try? result.get().outputURL, output)
            writer.fulfill()
        }
        wait(for: [writer], timeout: 4)
        auxiliary.fail()
        wait(for: [stopped], timeout: 2)
        XCTAssertEqual(recording.state, .finished)
        XCTAssertEqual(try count(output), 1)
    }

    func testAcceptedFailedFramePreventsPublicationWithoutFormattingItsError() throws {
        let source = ManualCameraSource()
        let output = url()
        let original = Data([4, 2])
        try original.write(to: output)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let error = UnformattedRecorderTestError(release: release)
        let processor = ClosureFrameProcessor { frame, complete in
            if frame.metadata.presentationTime == .zero { complete(.success(frame)) }
            else { complete(.failure(error)) }
        }
        let recording = try RecordingPipeline(source: source, outputURL: output, processors: [processor],
            recorderConfiguration: .init(includesAudio: false), sourceDrainTimeout: 0.5)
        recording.start()
        let delegate = try XCTUnwrap(source.delegate)
        let first = expectation(description: "首帧已进入录制器")
        delegate.mediaSource(source, didOutput: try video(0)) { result in
            if case .failure(let error) = result { XCTFail("\(error)") }
            first.fulfill()
        }
        wait(for: [first], timeout: 4)
        delegate.mediaSource(source, didOutput: try video(0.033))
        let stopped = expectation(description: "停录返回失败帧的原始错误")
        recording.stop { result in
            if case .failure(is UnformattedRecorderTestError) = result {} else { XCTFail("丢失了已接纳帧的原始错误") }
            stopped.fulfill()
        }
        wait(for: [stopped], timeout: 2)
        XCTAssertEqual(recording.state, .failed)
        XCTAssertNil(recording.recorderSink.recordedClip)
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    #if DEBUG
    func testRecordingCancellationAndFilePublicationUseTheSameDecision() throws {
        for cancelBeforePublication in [true, false] {
            let source = ManualCameraSource()
            let output = url()
            let original = Data([4, 2])
            try original.write(to: output)
            let recording = try RecordingPipeline(source: source, outputURL: output,
                recorderConfiguration: .init(includesAudio: false))
            let controller = CameraRecordingController(existingPipeline: recording)
            controller.start()
            let first = expectation(description: "首帧已进入写入器")
            try XCTUnwrap(source.delegate).mediaSource(source, didOutput: try video(0)) { result in
                if case .failure(let error) = result { XCTFail("\(error)") }
                first.fulfill()
            }
            wait(for: [first], timeout: 4)

            let finishing = expectation(description: "写入器等待提交许可")
            let releaseWriter = DispatchSemaphore(value: 0)
            recording.recorderSink._willFinishWritingForTesting = {
                finishing.fulfill(); _ = releaseWriter.wait(timeout: .now() + 4)
            }
            let observerEntered = expectation(description: "首个低层观察者收到结果后阻塞")
            let releaseObserver = DispatchSemaphore(value: 0)
            defer { releaseWriter.signal(); releaseObserver.signal() }
            controller.recorderSink.finishRecording { result in
                XCTAssertEqual((try? result.get().outputURL) != nil, !cancelBeforePublication)
                observerEntered.fulfill()
                _ = releaseObserver.wait(timeout: .now() + 4)
            }
            wait(for: [finishing], timeout: 3)
            let stopped = expectation(description: "控制器不等待第三方观察者")
            controller.stopRecording { result in
                if cancelBeforePublication {
                    if case .failure(MediaCoreError.processingCancelled) = result {} else { XCTFail("\(result)") }
                } else {
                    XCTAssertEqual(try? result.get().outputURL, output)
                }
                stopped.fulfill()
            }
            if cancelBeforePublication { controller.cancel() }
            releaseWriter.signal()
            wait(for: [observerEntered], timeout: 4)
            if !cancelBeforePublication { controller.cancel() }
            wait(for: [stopped], timeout: 2)
            XCTAssertEqual(recording.state, cancelBeforePublication ? .cancelled : .finished)
            if cancelBeforePublication { XCTAssertEqual(try Data(contentsOf: output), original) }
            else { XCTAssertEqual(try count(output), 1) }
        }
    }
    #endif
}

private struct UnformattedRecorderTestError: CustomNSError {
    static let errorDomain = "UnformattedRecorderTestError"
    let release: DispatchSemaphore
    var errorCode: Int {
        _ = release.wait(timeout: .now() + 3)
        return 41
    }
}

private final class DeferredRecorderTestSink: MediaSink {
    private let lock = NSLock()
    private var complete: ((Result<Void, Error>) -> Void)?
    private var hasFailed = false
    private enum Failure: Error { case auxiliary }

    func consume(_ frame: MediaFrame, completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func finish(completion: @escaping (Result<Void, Error>) -> Void) {
        lock.lock()
        if !hasFailed { complete = completion; lock.unlock(); return }
        lock.unlock()
        completion(.failure(Failure.auxiliary))
    }
    func fail() {
        lock.lock()
        hasFailed = true
        let completion = complete
        complete = nil
        lock.unlock()
        completion?(.failure(Failure.auxiliary))
    }
}
#endif
