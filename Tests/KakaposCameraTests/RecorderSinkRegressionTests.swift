import XCTest
import AVFoundation
import AudioToolbox
import CoreVideo
@testable import Kakapos
@testable import KakaposMediaCore
@testable import KakaposCamera
@testable import KakaposVideo

final class RecorderSinkRegressionTests: XCTestCase {

    func testAudioAndVideoWithEqualTimestampsDoNotPadEachOther() async throws {
        let url = makeOutputURL()
        let sink = try RecorderSink(outputURL: url, configuration: .init(includesAudio: true))
        for index in 0..<6 {
            let time = CMTime(value: Int64(index), timescale: 30)
            let video = PixelBufferFrame(pixelBuffer: try makePixelBuffer(), metadata: FrameMetadata(presentationTime: time, duration: CMTime(value: 1, timescale: 30)))
            let audio = SampleBufferFrame(sampleBuffer: try makeAudioSampleBuffer(at: time))
            let delivered = expectation(description: "同时间音画完成")
            delivered.expectedFulfillmentCount = 2
            sink.consume(video) { result in
                if case .failure(let error) = result { XCTFail("视频写入失败：\(error)") }
                delivered.fulfill()
            }
            sink.consume(audio) { result in
                if case .failure(let error) = result { XCTFail("音频写入失败：\(error)") }
                delivered.fulfill()
            }
            await fulfillment(of: [delivered], timeout: 2)
            try await Task.sleep(nanoseconds: 34_000_000)
        }
        XCTAssertEqual(sink.snapshot.lastPresentationTime?.seconds ?? -1, 5.0 / 30, accuracy: 0.0001)
        XCTAssertEqual(sink.recordingCadence.videoFrameCount, 6)
        XCTAssertEqual(sink.recordingCadence.audioSampleBufferCount, 6)
        XCTAssertEqual(sink.recordingCadence.audioVideoStartOffsetSeconds ?? -1, 0, accuracy: 0.0001)
        let finished = expectation(description: "同时间录制完成")
        sink.finishRecording { result in
            if case .failure(let error) = result { XCTFail("录制收尾失败：\(error)") }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertEqual(duration.seconds, 0.2, accuracy: 0.05)
    }

    func testAudioOnlyRecordingFinishesWithoutVideoFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-only-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try RecorderSink(
            outputURL: url, fileType: .m4a,
            configuration: .init(includesVideo: false, includesAudio: true)
        )
        let appended = expectation(description: "音频帧完成")
        sink.consume(SampleBufferFrame(sampleBuffer: try makeAudioSampleBuffer(at: .zero))) { result in
            if case .failure(let error) = result { XCTFail("纯音频写入失败：\(error)") }
            appended.fulfill()
        }
        await fulfillment(of: [appended], timeout: 2)
        let finished = expectation(description: "纯音频录制完成")
        sink.finishRecording { result in
            if case .failure(let error) = result { XCTFail("纯音频收尾失败：\(error)") }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(sink.state, .finished)
        let asset = AVURLAsset(url: url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1)
        XCTAssertTrue(video.isEmpty)
    }

    func testFirstVideoFrameRegistersInputBeforeStartingWriter() throws {
        let outputURL = makeOutputURL()
        let sink = try RecorderSink(outputURL: outputURL)
        let frame = PixelBufferFrame(
            pixelBuffer: try makePixelBuffer(),
            metadata: FrameMetadata(presentationTime: .zero)
        )
        let appended = expectation(description: "first video frame appended")
        let finished = expectation(description: "recording finished")

        sink.consume(frame) { result in
            if case .failure(let error) = result {
                XCTFail("First frame should start a valid writer session: \(error)")
            }
            appended.fulfill()
        }
        wait(for: [appended], timeout: 2)

        sink.finishRecording { result in
            if case .failure(let error) = result {
                XCTFail("A recording with its first video frame must finish: \(error)")
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)

        XCTAssertEqual(sink.state, .finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testFinishWithoutFramesFailsClosed() throws {
        let outputURL = makeOutputURL()
        let sink = try RecorderSink(outputURL: outputURL)
        let finished = expectation(description: "empty recording rejected")

        sink.finishRecording { result in
            switch result {
            case .success:
                XCTFail("Recorder must not create a success result without media")
            case .failure(let error as RecorderSink.RecorderError):
                XCTAssertEqual(error.localizedDescription, RecorderSink.RecorderError.noRecordedMedia.localizedDescription)
            case .failure(let error):
                XCTFail("Unexpected empty-recording error: \(error)")
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)

        XCTAssertEqual(sink.state, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testLateFramesAfterCancelAndFinishAreIgnored() throws {
        let pixelBuffer = try makePixelBuffer()
        let first = PixelBufferFrame(pixelBuffer: pixelBuffer, metadata: FrameMetadata(presentationTime: .zero))
        let late = PixelBufferFrame(
            pixelBuffer: pixelBuffer,
            metadata: FrameMetadata(presentationTime: CMTime(value: 1, timescale: 30))
        )

        let cancelledSink = try RecorderSink(outputURL: makeOutputURL())
        let cancelledFirstFrame = expectation(description: "cancelled sink first frame")
        cancelledSink.consume(first) { _ in cancelledFirstFrame.fulfill() }
        wait(for: [cancelledFirstFrame], timeout: 2)
        let cancelled = expectation(description: "cancelled sink enters cancellation state")
        cancelledSink.stateChangedHandler = { state in
            if state == .cancelled {
                cancelled.fulfill()
            }
        }
        cancelledSink.cancel()
        wait(for: [cancelled], timeout: 2)
        let cancellation = expectation(description: "cancelled sink ignores late frame")
        cancelledSink.consume(late) { result in
            if case .failure(let error) = result {
                XCTFail("Late frame after cancellation should be ignored: \(error)")
            }
            cancellation.fulfill()
        }
        wait(for: [cancellation], timeout: 2)
        XCTAssertEqual(cancelledSink.state, .cancelled)

        let finishedSink = try RecorderSink(outputURL: makeOutputURL())
        let finishedFirstFrame = expectation(description: "finished sink first frame")
        finishedSink.consume(first) { _ in finishedFirstFrame.fulfill() }
        wait(for: [finishedFirstFrame], timeout: 2)
        let finished = expectation(description: "finished sink completes")
        finishedSink.finishRecording { result in
            if case .failure(let error) = result {
                XCTFail("Recording should finish before testing late frames: \(error)")
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)

        let lateAfterFinish = expectation(description: "finished sink ignores late frame")
        finishedSink.consume(late) { result in
            if case .failure(let error) = result {
                XCTFail("Late frame after finish should be ignored: \(error)")
            }
            lateAfterFinish.fulfill()
        }
        wait(for: [lateAfterFinish], timeout: 2)
        XCTAssertEqual(finishedSink.state, .finished)
    }

    func testVideoFirstRecordingAcceptsLaterAudioWhenConfigured() async throws {
        let outputURL = makeOutputURL()
        let sink = try RecorderSink(
            outputURL: outputURL,
            configuration: .init(includesAudio: true)
        )
        let pixelBuffer = try makePixelBuffer()
        let videoFrame = PixelBufferFrame(
            pixelBuffer: pixelBuffer,
            metadata: FrameMetadata(presentationTime: .zero)
        )
        let audioFrame = SampleBufferFrame(
            sampleBuffer: try makeAudioSampleBuffer(at: CMTime(value: 1, timescale: 30))
        )
        let consumed = expectation(description: "video and later audio consumed")
        consumed.expectedFulfillmentCount = 2

        sink.consume(videoFrame) { result in
            if case .failure(let error) = result {
                XCTFail("Video-first frame should not lock out the configured audio input: \(error)")
            }
            consumed.fulfill()
        }
        sink.consume(audioFrame) { result in
            if case .failure(let error) = result {
                XCTFail("Later audio should use the input registered before writing started: \(error)")
            }
            consumed.fulfill()
        }
        await fulfillment(of: [consumed], timeout: 2)

        let finished = expectation(description: "audio recording finished")
        sink.finishRecording { result in
            if case .failure(let error) = result {
                XCTFail("Audio recording should finish successfully: \(error)")
            }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertEqual(sink.state, .finished)
        let audioTracks: [AVAssetTrack]
        if #available(iOS 15, tvOS 15, macOS 12, watchOS 8, *) {
            audioTracks = try await AVAsset(url: outputURL).loadTracks(withMediaType: .audio)
        } else {
            audioTracks = AVAsset(url: outputURL).tracks(withMediaType: .audio)
        }
        XCTAssertFalse(audioTracks.isEmpty)
    }

    func testRepeatedFinishCallsShareOneTerminalResult() throws {
        let sink = try RecorderSink(outputURL: makeOutputURL())
        let firstFrame = expectation(description: "first frame")
        sink.consume(
            PixelBufferFrame(
                pixelBuffer: try makePixelBuffer(),
                metadata: FrameMetadata(presentationTime: .zero)
            )
        ) { _ in firstFrame.fulfill() }
        wait(for: [firstFrame], timeout: 2)

        let finished = expectation(description: "both finish callers resolved")
        finished.expectedFulfillmentCount = 2
        for _ in 0..<2 {
            sink.finishRecording { result in
                if case .failure(let error) = result {
                    XCTFail("Repeated finish callers should share the same success: \(error)")
                }
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(sink.state, .finished)
    }

    func testDestinationReservationUnifiesDirectoryAliasesAndReleasesOnCancellation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("recordings", isDirectory: true)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        let original = directory.appendingPathComponent("recording.mp4")
        let throughAlias = alias.appendingPathComponent("recording.mp4")
        let sink = try RecorderSink(outputURL: original)
        XCTAssertThrowsError(try RecorderSink(outputURL: throughAlias)) { error in
            guard case RecorderSink.RecorderError.outputURLInUse = error else {
                return XCTFail("需要返回目标路径占用错误：\(error)")
            }
        }

        let done = expectation(description: "取消完成")
        sink.cancel()
        sink.finishRecording { _ in done.fulfill() }
        wait(for: [done], timeout: 4)
        XCTAssertEqual(sink.state, .cancelled)
        XCTAssertNoThrow(try RecorderSink(outputURL: throughAlias))
    }

    #if DEBUG
    func testDestinationReservationProtectsExistingFileUntilFinalizationCompletes() throws {
        let output = makeOutputURL()
        defer { try? FileManager.default.removeItem(at: output) }
        let previous = Data([1, 2, 3])
        try previous.write(to: output)
        let sink = try RecorderSink(outputURL: output)
        let consumed = expectation(description: "尾帧已受理")
        sink.consume(PixelBufferFrame(pixelBuffer: try makePixelBuffer(), metadata: .init(presentationTime: .zero))) { result in
            if case .failure(let error) = result { XCTFail(error.localizedDescription) }
            consumed.fulfill()
        }
        wait(for: [consumed], timeout: 4)

        let finalizing = expectation(description: "已进入封装")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        sink._willFinishWritingForTesting = {
            finalizing.fulfill()
            _ = gate.wait(timeout: .now() + 8)
        }
        let finished = expectation(description: "成片成功发布")
        sink.finishRecording { result in
            if case .failure(let error) = result { XCTFail(error.localizedDescription) }
            finished.fulfill()
        }
        wait(for: [finalizing], timeout: 5)
        XCTAssertThrowsError(try RecorderSink(outputURL: output)) { error in
            guard case RecorderSink.RecorderError.outputURLInUse = error else {
                return XCTFail("需要返回目标路径占用错误：\(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: output), previous)

        gate.signal()
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(sink.state, .finished)
        let published = try Data(contentsOf: output)
        XCTAssertNotEqual(published, previous)
        let replacement = try RecorderSink(outputURL: output)
        XCTAssertEqual(try Data(contentsOf: output), published)
        replacement.cancel()
    }

    func testWriterDeadlinesResolveStopWhileWriterQueueIsBlocked() throws {
        for sealingFile in [false, true] {
            let output = makeOutputURL()
            let previous = Data([4, 5, 6])
            try previous.write(to: output)
            defer { try? FileManager.default.removeItem(at: output) }
            let sink = try RecorderSink(outputURL: output, configuration: .init(
                videoDrainTimeout: sealingFile ? 5 : 0.15, finishWritingTimeout: 0.15))
            var states: [RecorderSink.State] = []
            let terminalState = expectation(description: "发布失败终态")
            sink.stateChangedHandler = { state in
                states.append(state)
                if state == .failed { terminalState.fulfill() }
            }
            let blocked = expectation(description: "writer 队列已阻塞")
            let guardRelease = DispatchSemaphore(value: 0)
            defer { guardRelease.signal() }
            let blockWriter = {
                blocked.fulfill()
                _ = guardRelease.wait(timeout: .now() + 5)
            }
            if sealingFile { sink._willFinishWritingForTesting = blockWriter }
            else { sink.durationChangedHandler = { _ in blockWriter() } }
            let accepted = expectation(description: "已受理帧")
            sink.consume(PixelBufferFrame(pixelBuffer: try makePixelBuffer(), metadata: .init(presentationTime: .zero))) { _ in
                accepted.fulfill()
            }
            if sealingFile { wait(for: [accepted], timeout: 2) }
            else { wait(for: [blocked], timeout: 2) }

            let stopped = expectation(description: "独立超时线程交付停止结果")
            stopped.expectedFulfillmentCount = 2
            for _ in 0..<2 {
                sink.finishRecording { result in
                    switch result {
                    case .failure(RecorderSink.RecorderError.finishWritingTimedOut): XCTAssertTrue(sealingFile)
                    case .failure(RecorderSink.RecorderError.videoDrainTimedOut): XCTAssertFalse(sealingFile)
                    default: XCTFail("停止结果不符：\(result)")
                    }
                    stopped.fulfill()
                }
            }
            if sealingFile { wait(for: [blocked], timeout: 2) }
            wait(for: [stopped, terminalState], timeout: 2)
            XCTAssertEqual(states, sealingFile ? [.preparing, .recording, .finishing, .failed] : [.preparing, .recording, .failed])
            let replayed = expectation(description: "阻塞期间复用已交付的终态")
            sink.finishRecording { result in
                switch result {
                case .failure(RecorderSink.RecorderError.finishWritingTimedOut): XCTAssertTrue(sealingFile)
                case .failure(RecorderSink.RecorderError.videoDrainTimedOut): XCTAssertFalse(sealingFile)
                default: XCTFail("重复停止结果不符：\(result)")
                }
                replayed.fulfill()
            }
            wait(for: [replayed], timeout: 2)
            XCTAssertEqual(sink.state, .failed)
            XCTAssertEqual(try Data(contentsOf: output), previous)
            XCTAssertNil(sink.recordedClip)
            let replacement = try RecorderSink(outputURL: output)
            guardRelease.signal()
            if !sealingFile { wait(for: [accepted], timeout: 2) }
            replacement.cancel()
        }
    }

    func testRecordingTimeoutsResolveBothCallersAndPreservePreviousFile() throws {
        for missingFinalizationCallback in [false, true] {
            let output = makeOutputURL()
            let priorFile = Data([1, 2, 3])
            try priorFile.write(to: output)
            defer { try? FileManager.default.removeItem(at: output) }
            let sink = try RecorderSink(outputURL: output, configuration: .init(
                videoDrainTimeout: missingFinalizationCallback ? 5 : 0.05, finishWritingTimeout: 0.05))
            sink._holdVideoDrainForTesting = !missingFinalizationCallback
            var delayedCallback: (@Sendable () -> Void)?
            if missingFinalizationCallback {
                sink._finishWritingForTesting = { delayedCallback = $0 }
            }
            let consumed = expectation(description: "尾帧已经被接纳")
            sink.consume(PixelBufferFrame(pixelBuffer: try makePixelBuffer(), metadata: .init(presentationTime: .zero))) {
                if case .failure(let error) = $0 { XCTFail(String(describing: error)) }
                consumed.fulfill()
            }
            wait(for: [consumed], timeout: 2)

            let stopped = expectation(description: "两个停止请求各收到一次失败")
            stopped.expectedFulfillmentCount = 2
            for _ in 0..<2 {
                sink.finishRecording { result in
                    switch result {
                    case .failure(RecorderSink.RecorderError.finishWritingTimedOut): XCTAssertTrue(missingFinalizationCallback)
                    case .failure(RecorderSink.RecorderError.videoDrainTimedOut): XCTAssertFalse(missingFinalizationCallback)
                    default: XCTFail("未交付期望的超时结果：\(result)")
                    }
                    stopped.fulfill()
                }
            }
            wait(for: [stopped], timeout: 8)
            delayedCallback?()
            XCTAssertEqual(sink.snapshot.state, .failed)
            XCTAssertEqual(try Data(contentsOf: output), priorFile)
            XCTAssertNil(sink.recordedClip)
        }
    }
    #endif

    func testCancelDuringFinishKeepsCancelledTerminalState() throws {
        #if DEBUG
        let sink = try RecorderSink(outputURL: makeOutputURL())
        let firstFrame = expectation(description: "first frame")
        sink.consume(
            PixelBufferFrame(
                pixelBuffer: try makePixelBuffer(),
                metadata: FrameMetadata(presentationTime: .zero)
            )
        ) { _ in firstFrame.fulfill() }
        wait(for: [firstFrame], timeout: 2)

        sink._willFinishWritingForTesting = { [weak sink] in sink?.cancel() }
        let finishCallbacks = expectation(description: "finish callers cancelled exactly once")
        finishCallbacks.expectedFulfillmentCount = 2
        for _ in 0..<2 {
            sink.finishRecording { result in
                if case .success = result {
                    XCTFail("Cancellation during finish must not publish a successful artifact")
                }
                finishCallbacks.fulfill()
            }
        }

        wait(for: [finishCallbacks], timeout: 5)
        XCTAssertEqual(sink.state, .cancelled)
        XCTAssertNil(sink.recordedClip)
        #else
        throw XCTSkip("Release 不提供 Writer 收尾注入钩子；该确定性时序场景在 Debug 验证。")
        #endif
    }

    func testUnsupportedVideoPayloadFailsInsteadOfReportingDeliverySuccess() throws {
        struct UnsupportedFrame: MediaFrame {
            var metadata = FrameMetadata(presentationTime: .zero)
        }
        let sink = try RecorderSink(outputURL: makeOutputURL())
        let rejected = expectation(description: "不支持的视频帧明确失败")
        sink.consume(UnsupportedFrame()) { result in
            guard case .failure(let error as RecorderSink.RecorderError) = result,
                  case .unsupportedVideoPayload = error else {
                XCTFail("无像素缓冲区的帧不能报告录制成功")
                rejected.fulfill()
                return
            }
            rejected.fulfill()
        }
        wait(for: [rejected], timeout: 2)
        XCTAssertEqual(sink.state, .failed)
        XCTAssertNil(sink.recordedClip)
    }

    func testHDRRecorderRejectsH264BeforeCreatingOutput() throws {
        XCTAssertThrowsError(try RecorderSink(outputURL: makeOutputURL(),
            configuration: .init(codec: .h264, colorPolicy: .hdrHLG))) { error in
            guard case VideoExportProfileError.incompatibleHDRCodec = error else { return XCTFail("HDR必须拒绝H264") }
        }
    }

    func testHDRRecorderRejectsSDRPixels() throws {
        let sink = try RecorderSink(outputURL: makeOutputURL(), configuration: .init(codec: .hevc, colorPolicy: .hdrHLG))
        let done = expectation(description: "HDR录制拒绝SDR像素")
        sink.consume(PixelBufferFrame(pixelBuffer: try makePixelBuffer(), metadata: FrameMetadata(presentationTime: .zero))) {
            if case .success = $0 { XCTFail("SDR像素不能以HDR元数据冒充成功") }
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(sink.state, .failed)
    }

    func testHDRRecorderWritesHLGMain10Artifact() throws {
        var raw: CVPixelBuffer?
        CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &raw)
        let buffer = try XCTUnwrap(raw)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let pointer = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(to: UInt16.self)
            let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane) / 2
            pointer.initialize(repeating: UInt16(plane == 0 ? 800 : 512) << 6, count: count)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        let url = makeOutputURL()
        let sink = try RecorderSink(outputURL: url, configuration: .init(codec: .hevc, colorPolicy: .hdrHLG))
        let appended = expectation(description: "HLG首帧录入")
        sink.consume(PixelBufferFrame(pixelBuffer: buffer,
            metadata: FrameMetadata(presentationTime: .zero, duration: CMTime(value: 1, timescale: 30)))) {
            if case .failure(let error) = $0 { XCTFail("HLG首帧失败：\(error)") }
            appended.fulfill()
        }
        wait(for: [appended], timeout: 5)
        let finished = expectation(description: "HLG文件收尾")
        sink.finishRecording {
            if case .failure(let error) = $0 { XCTFail("HLG收尾失败：\(error)") }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 10)
        let profile = try VideoAssetProfileInspector().inspect(AVURLAsset(url: url))
        XCTAssertEqual(profile.frameFormat.dynamicRange, .hdr(.hlg))
        let reader = try AVAssetReader(asset: AVURLAsset(url: url))
        let track = try XCTUnwrap(reader.asset.tracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let sample = try XCTUnwrap(output.copyNextSampleBuffer())
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    private func makeOutputURL() -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: outputURL)
        }
        return outputURL
    }

    private func makePixelBuffer() throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            32,
            32,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw NSError(domain: "RecorderSinkRegressionTests", code: Int(status))
        }
        return pixelBuffer
    }

    private func makeAudioSampleBuffer(at presentationTime: CMTime) throws -> CMSampleBuffer {
        let sampleRate: Float64 = 44_100
        let sampleCount: CMItemCount = 1_024
        let bytesPerSample = MemoryLayout<Int16>.size
        var streamDescription = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerSample),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerSample),
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &streamDescription,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else {
            throw NSError(domain: "RecorderSinkRegressionTests.AudioFormat", code: Int(formatStatus))
        }

        let dataLength = Int(sampleCount) * bytesPerSample
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataLength,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw NSError(domain: "RecorderSinkRegressionTests.AudioBlock", code: Int(blockStatus))
        }

        let silence = [UInt8](repeating: 0, count: dataLength)
        let replaceStatus = silence.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: dataLength
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            throw NSError(domain: "RecorderSinkRegressionTests.AudioData", code: Int(replaceStatus))
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = bytesPerSample
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: sampleCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw NSError(domain: "RecorderSinkRegressionTests.AudioSample", code: Int(sampleStatus))
        }
        return sampleBuffer
    }
}
