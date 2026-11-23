import XCTest
import AVFoundation
import ImageIO
@testable import Kakapos
@testable import KakaposMediaCore
@testable import KakaposVideo
@testable import KakaposTimeline
@testable import KakaposCamera

final class CameraEngineTests: XCTestCase {
    #if canImport(UIKit) && !os(watchOS)
    func testDisplayZoomUsesTheActualWideLensAnchor() {
        typealias Profile = CameraDisplayZoomProfile
        XCTAssertEqual(Profile.mainLensMultiplier(index: 1, switchOverFactors: [2, 6]), 0.5)
        XCTAssertEqual(Profile.mainLensMultiplier(index: 0, switchOverFactors: [3]), 1)
        XCTAssertNil(Profile.mainLensMultiplier(index: 2, switchOverFactors: [3]))

        let profile = Profile(range: 0.5...5, nativeStops: [0.5, 1, 3], multiplier: 0.5)
        XCTAssertEqual(profile.rawZoomFactor(forDisplay: 3), 6)
        XCTAssertEqual(profile.displayZoomFactor(forRaw: 2), 1)
    }

    #endif

    func testPhotoHardwareBindingSurvivesResourceFactsEncoding() throws {
        let observation = CameraHardwareObservation(point: .photoRequest, hostTimeSeconds: 123,
            iso: 100, minimumISO: 50, exposureSeconds: 0.02, exposureBiasEV: 0, fNumber: 1.8,
            temperatureKelvin: 5500, tint: 0, whiteBalanceGains: [1, 1, 1],
            whiteBalanceIsManual: false, torchActive: false,
            deviceModelIdentifier: "test-device", cameraIdentifier: "test-camera", zoomFactor: 2)
        let facts = CameraPhotoCaptureFacts(metadata: [:], hardwareObservation: observation)
        let decoded = try JSONDecoder().decode(CameraPhotoCaptureFacts.self, from: JSONEncoder().encode(facts))
        XCTAssertEqual(decoded.hardwareObservation?.deviceModelIdentifier, "test-device")
        XCTAssertEqual(decoded.hardwareObservation?.cameraIdentifier, "test-camera")
        XCTAssertEqual(decoded.hardwareObservation?.zoomFactor, 2)
        XCTAssertNil(decoded.iso)
    }

    func testPhotoHardwareObservationKeepsRequestAndExifFactsSeparate() throws {
        let observation = CameraHardwareObservation(point: .photoRequest, hostTimeSeconds: 123,
            iso: 100, minimumISO: 50, exposureSeconds: 0.02, exposureBiasEV: 1, fNumber: 1.8,
            temperatureKelvin: 3200, tint: 5, whiteBalanceGains: [2, 1, 1.5],
            whiteBalanceIsManual: false, torchActive: false)
        let facts = CameraPhotoCaptureFacts(metadata: [kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifISOSpeedRatings as String: [800],
            kCGImagePropertyExifExposureTime as String: 0.01,
        ]], hardwareObservation: observation)
        XCTAssertEqual(facts.iso, 800)
        XCTAssertEqual(facts.exposureDurationSeconds, 0.01)
        XCTAssertEqual(facts.hardwareObservation?.iso, 100)
        XCTAssertEqual(facts.hardwareObservation?.point, .photoRequest)
        XCTAssertEqual(facts.hardwareObservation?.hostTimeSeconds, 123)
        XCTAssertNil(facts.flashFired)
        XCTAssertEqual(try JSONDecoder().decode(CameraPhotoCaptureFacts.self, from: JSONEncoder().encode(facts)), facts)
        let old = try JSONDecoder().decode(CameraPhotoCaptureFacts.self, from: Data("{}".utf8))
        XCTAssertNil(old.hardwareObservation)
    }

    func testPhotoFactsKeepExifAndResolvedFlashSeparate() throws {
        let metadata: [String: Any] = [kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifISOSpeedRatings as String: [400],
            kCGImagePropertyExifExposureTime as String: 0.01,
            kCGImagePropertyExifExposureBiasValue as String: -0.7,
            kCGImagePropertyExifFlash as String: 0,
            kCGImagePropertyExifWhiteBalance as String: 1,
        ]]
        let facts = CameraPhotoCaptureFacts(metadata: metadata, requestedFlashMode: 1,
            resolvedFlashEnabled: true, photoTimestampSeconds: 12)
        XCTAssertEqual(facts.iso, 400)
        XCTAssertEqual(facts.exposureDurationSeconds, 0.01)
        XCTAssertEqual(facts.exposureBiasEV, -0.7)
        XCTAssertEqual(facts.flashFired, false)
        XCTAssertEqual(facts.resolvedFlashEnabled, true)
        XCTAssertEqual(facts.flashSource, .photoExif)
        XCTAssertEqual(try JSONDecoder().decode(CameraPhotoCaptureFacts.self, from: JSONEncoder().encode(facts)), facts)
        let unknown = CameraPhotoCaptureFacts(metadata: [:], requestedFlashMode: 2)
        XCTAssertNil(unknown.iso)
        XCTAssertNil(unknown.flashFired)
        XCTAssertNil(unknown.flashSource)
        XCTAssertEqual(unknown.requestedFlashMode, 2)
        let resolved = CameraPhotoCaptureFacts(metadata: [:], requestedFlashMode: 1, resolvedFlashEnabled: false)
        XCTAssertEqual(resolved.flashFired, false)
        XCTAssertEqual(resolved.flashSource, .resolvedSettings)
        let invalid = CameraPhotoCaptureFacts(metadata: [kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifWhiteBalance as String: Double.greatestFiniteMagnitude,
        ]], requestedFlashMode: 0, photoTimestampSeconds: .nan)
        XCTAssertNil(invalid.whiteBalanceMode)
        XCTAssertNil(invalid.photoTimestampSeconds)
    }


    func testPhotoResourcesKeepDimensionsAndMetadataIndependent() throws {
        let processedMetadata: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFMake as String: "Device", kCGImagePropertyTIFFModel as String: "Model"],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2026:11:11 08:09:10",
                kCGImagePropertyExifOffsetTimeOriginal as String: "+08:00",
                kCGImagePropertyExifSubsecTimeOriginal as String: "005006",
                kCGImagePropertyExifDateTimeDigitized as String: "2026:11:11 09:10:11",
                kCGImagePropertyExifOffsetTimeDigitized as String: "+09:00",
                kCGImagePropertyExifSubsecTimeDigitized as String: "456",
                kCGImagePropertyExifFocalLenIn35mmFilm as String: 35,
                kCGImagePropertyExifDigitalZoomRatio as String: 2,
                kCGImagePropertyExifLensMake as String: "Optics",
                kCGImagePropertyExifLensSpecification as String: [2, 8, 1.8, 2.8],
                kCGImagePropertyExifMeteringMode as String: 5,
                kCGImagePropertyExifExposureProgram as String: 2,
            ]
        ]
        let processed = try CameraPhotoCaptureResource(encodedData: photoFixture(width: 40, height: 30), metadata: processedMetadata, origin: .nativePhoto)
        let requested = CGSize(width: 4000, height: 3000)
        let observed = try CameraPhotoCaptureResource(encodedData: photoFixture(width: 40, height: 30), metadata: [:], origin: .nativePhoto, requestedPixelDimensions: requested)
        XCTAssertNotEqual(observed.captureObservation?.requestedPixelDimensions, observed.pixelDimensions)
        XCTAssertEqual(observed.captureObservation?.encodedPixelDimensions, observed.pixelDimensions)
        var raw = try CameraPhotoCaptureResource(encodedData: photoFixture(width: 80, height: 60), metadata: [:], origin: .nativePhoto, isRaw: true)
        raw.publish(at: URL(fileURLWithPath: "/tmp/capture.dng"), retainingData: false)
        XCTAssertEqual(processed.pixelDimensions, CGSize(width: 40, height: 30))
        XCTAssertEqual(raw.pixelDimensions, CGSize(width: 80, height: 60))
        XCTAssertFalse(processed.isRaw)
        XCTAssertTrue(raw.isRaw)
        XCTAssertEqual(processed.facts.deviceMake, "Device")
        XCTAssertEqual(processed.facts.deviceModel, "Model")
        XCTAssertEqual(processed.facts.equivalentFocalLength35MM, 35)
        XCTAssertEqual(processed.facts.digitalZoomRatio, 2)
        XCTAssertEqual(processed.facts.lensSpecification, [2, 8, 1.8, 2.8])
        XCTAssertEqual(processed.facts.meteringMode, 5)
        XCTAssertEqual(processed.facts.exposureProgram, 2)
        XCTAssertEqual(processed.facts.dateTimeOriginal, "2026:11:11 08:09:10")
        XCTAssertEqual(processed.facts.offsetTimeOriginal, "+08:00")
        XCTAssertEqual(processed.facts.subsecTimeOriginal, "005006")
        XCTAssertEqual(processed.facts.dateTimeDigitized, "2026:11:11 09:10:11")
        XCTAssertEqual(processed.facts.offsetTimeDigitized, "+09:00")
        XCTAssertEqual(processed.facts.subsecTimeDigitized, "456")
        XCTAssertNil(processed.facts.requestedFlashMode)
        XCTAssertNil(raw.facts.dateTimeOriginal)
        let frame = try CameraPhotoCaptureResource(encodedData: photoFixture(width: 16, height: 9), metadata: [:], origin: .videoFrame)
        XCTAssertEqual(frame.uniformTypeIdentifier, "public.jpeg")
        XCTAssertNil(raw.data)
        XCTAssertNotNil(raw.fileURL)
        XCTAssertThrowsError(try CameraPhotoCaptureResource(encodedData: Data([1]), metadata: [:], origin: .nativePhoto))
        XCTAssertEqual(frame.origin, .videoFrame)
        XCTAssertNil(frame.facts.flashFired)
        XCTAssertEqual(try JSONDecoder().decode(CameraPhotoCaptureFacts.self, from: JSONEncoder().encode(processed.facts)), processed.facts)
    }

    private func photoFixture(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testZoomGateCoalescesRequestsAndStopInvalidatesPendingWork() throws {
        let gate = CameraZoomRequestGate()
        let old = try XCTUnwrap(gate.issue())
        let latest = try XCTUnwrap(gate.issue())
        XCTAssertFalse(gate.accepts(old))
        XCTAssertTrue(gate.accepts(latest))
        let stop = gate.setEnabled(false)
        XCTAssertFalse(gate.isEnabled)
        XCTAssertNil(gate.issue())
        XCTAssertFalse(gate.accepts(latest))
        XCTAssertTrue(gate.accepts(stop, requiresEnabled: false))
        _ = gate.setEnabled(true)
        XCTAssertFalse(gate.accepts(stop, requiresEnabled: false))
        XCTAssertTrue(gate.isEnabled)
        XCTAssertNotNil(gate.issue())
        XCTAssertGreaterThan(gate.discardedCount, 0)
    }

    func testCameraFrameIngressGateBoundsFramesBeforeAsyncDelivery() throws {
        let gate = CameraFrameIngressGate(maximumInFlightFrameCount: 2, maximumInFlightAudioFrameCount: 12)
        gate.reset()

        let videoToken = gate.admit(mediaKind: .video, branchCount: 2)
        let audioToken = gate.admit(mediaKind: .video, branchCount: 1)
        XCTAssertNotNil(videoToken)
        XCTAssertNotNil(audioToken)
        XCTAssertNil(gate.admit(mediaKind: .video, branchCount: 2))
        XCTAssertEqual(gate.snapshot.inFlightFrameCount, 2)
        XCTAssertEqual(gate.snapshot.highWaterMark, 2)
        XCTAssertEqual(gate.snapshot.droppedVideoFrameCount, 1)

        gate.completeBranch(for: try XCTUnwrap(videoToken))
        XCTAssertEqual(gate.snapshot.inFlightFrameCount, 2)
        gate.completeBranch(for: try XCTUnwrap(videoToken))
        XCTAssertEqual(gate.snapshot.inFlightFrameCount, 1)
        XCTAssertNotNil(gate.admit(mediaKind: .audio, branchCount: 1))
        XCTAssertEqual(gate.snapshot.highWaterMark, 2)
    }

    func testCameraFrameIngressGateInvalidatesOldGenerationAndTracksMediaDrops() throws {
        let gate = CameraFrameIngressGate(maximumInFlightFrameCount: 1, maximumInFlightAudioFrameCount: 12)
        let firstGeneration = gate.reset()
        let oldToken = try XCTUnwrap(gate.admit(mediaKind: .video, branchCount: 1))
        XCTAssertTrue(gate.isActive(oldToken))
        XCTAssertTrue(gate.isCurrentGeneration(firstGeneration))
        XCTAssertNil(gate.admit(mediaKind: .video, branchCount: 1))
        XCTAssertEqual(gate.snapshot.droppedVideoFrameCount, 1)

        let stoppedGeneration = gate.rejectFurtherFrames()
        XCTAssertFalse(gate.isActive(oldToken))
        XCTAssertTrue(gate.isCurrentGeneration(stoppedGeneration))
        XCTAssertEqual(gate.snapshot.inFlightFrameCount, 0)

        let nextGeneration = gate.reset()
        XCTAssertFalse(gate.isCurrentGeneration(stoppedGeneration))
        XCTAssertNotEqual(nextGeneration, firstGeneration)
        XCTAssertEqual(gate.snapshot.droppedFrameCount, 0)
    }

    func testPhotoPreviewResourceOptionsAreExplicit() {
        let defaults = CameraSourceConfiguration()
        #if os(iOS)
        let request = CameraPhotoCaptureRequest(outputDirectory: FileManager.default.temporaryDirectory, videoOrientation: .landscapeLeft)
        XCTAssertEqual(request.videoOrientation, .landscapeLeft)
        XCTAssertFalse(request.retainsEncodedData)
        let dataRequest = CameraPhotoCaptureRequest(outputDirectory: FileManager.default.temporaryDirectory, retainsEncodedData: true)
        XCTAssertTrue(dataRequest.retainsEncodedData)
        #endif
        XCTAssertFalse(defaults.discardsLateVideoFrames)
        XCTAssertFalse(defaults.photo.preparesMaximumDimensions)
        let preview = CameraSourceConfiguration(
            captureMode: .photo,
            discardsLateVideoFrames: true,
            maximumInFlightFrameCount: 2,
            photo: CameraPhotoConfiguration(preparesMaximumDimensions: true)
        )
        XCTAssertTrue(preview.discardsLateVideoFrames)
        XCTAssertTrue(preview.photo.preparesMaximumDimensions)
        XCTAssertEqual(preview.maximumInFlightFrameCount, 2)
    }

    func testCameraSourceConfigurationClampsIngressCapacity() {
        XCTAssertEqual(CameraSourceConfiguration(maximumInFlightFrameCount: 0).maximumInFlightFrameCount, 1)
        XCTAssertEqual(CameraSourceConfiguration(maximumInFlightFrameCount: 9).maximumInFlightFrameCount, 9)
    }

    func testCameraPositionAndVideoStabilizationModeAreCodable() throws {
        let payload = [
            "position": CameraPosition.front.rawValue,
            "stabilization": CameraVideoStabilizationMode.auto.rawValue
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: String]

        XCTAssertEqual(CameraPosition(rawValue: decoded?["position"] ?? ""), .front)
        XCTAssertEqual(CameraVideoStabilizationMode(rawValue: decoded?["stabilization"] ?? ""), .auto)
    }

    func testCameraCaptureConfigurationExposesAudioDeviceAndAdvancedSettings() {
        let configuration = CameraCaptureConfiguration(
            captureMode: .video,
            preferredPosition: .front,
            preferredDeviceTypes: [.trueDepth, .wideAngle],
            mirroringMode: .on,
            video: CameraVideoConfiguration(
                sessionPreset: .high,
                preferredFrameRateRange: CameraFrameRateRange(minimumFramesPerSecond: 24, maximumFramesPerSecond: 60)
            ),
            audio: CameraAudioConfiguration(sampleRate: 48_000, channelCount: 2, bitRate: 192_000, prefersIndependentSession: true),
            photo: CameraPhotoConfiguration(deliversDepthData: true, deliversPortraitEffectsMatte: true),
            advanced: CameraAdvancedCaptureSettings(
                metadataObjectTypes: [.qr, .face],
                enablesDepthData: true,
                enablesPortraitEffectsMatte: true,
                enablesARFrameSource: true,
                enablesMultiCam: true
            )
        )

        XCTAssertEqual(configuration.device.preferredPosition, .front)
        XCTAssertEqual(configuration.device.preferredDeviceTypes, [.trueDepth, .wideAngle])
        XCTAssertEqual(configuration.device.mirroringMode, .on)
        XCTAssertEqual(configuration.audio.sampleRate, 48_000)
        XCTAssertEqual(configuration.audio.channelCount, 2)
        XCTAssertTrue(configuration.audio.prefersIndependentSession)
        XCTAssertEqual(configuration.advanced.metadataObjectTypes, [.qr, .face])
        XCTAssertTrue(configuration.advanced.enablesDepthData)
        XCTAssertTrue(configuration.advanced.enablesPortraitEffectsMatte)
        XCTAssertTrue(configuration.advanced.enablesARFrameSource)
        XCTAssertTrue(configuration.advanced.enablesMultiCam)
    }

    func testCameraSnapshotsAndAdvancedEventsExposeReadableSummaries() throws {
        let capability = CameraCapabilitySnapshot(
            supportsAudioCapture: true,
            supportsPhotoCapture: true,
            supportsMetadataObjects: .supported,
            supportsDepthData: .unsupported,
            supportsPortraitEffectsMatte: .supported,
            supportsARFrameSource: .unknown,
            supportsMultiCam: .supported,
            supportsTorch: .supported,
            supportsFlash: .unsupported,
            currentPosition: .front,
            isMirrored: true,
            activeVideoDimensions: CGSize(width: 1920, height: 1080)
        )
        XCTAssertTrue(capability.summaryText.contains("audio yes"))
        XCTAssertTrue(capability.summaryText.contains("metadata supported"))
        XCTAssertTrue(capability.summaryText.contains("position front"))
        XCTAssertTrue(capability.summaryText.contains("size 1920x1080"))
        XCTAssertEqual(capability.status(for: .metadataObjects), .supported)
        XCTAssertEqual(capability.status(for: .depth), .unsupported)
        XCTAssertEqual(capability.gateStatuses[.multicam], .supported)

        let device = CameraDeviceSnapshot(
            position: .back,
            zoomFactor: 2,
            lensPosition: 0.4,
            exposureBias: 1,
            iso: 120,
            exposureDuration: CMTime(value: 1, timescale: 120),
            torchActive: true,
            flashAvailable: true,
            torchAvailable: true,
            focusPoint: CGPoint(x: 0.2, y: 0.8),
            exposurePoint: CGPoint(x: 0.3, y: 0.7),
            focusMode: .locked,
            exposureMode: .custom,
            whiteBalanceMode: .locked,
            activeDeviceType: "wideAngle",
            subjectAreaMonitoringEnabled: true,
            isAdjustingFocus: false,
            isAdjustingExposure: false,
            whiteBalanceGains: [1.1, 1.2, 1.3],
            activeFormatDescription: "format-desc",
            activeFrameRateRange: .init(minimumFramesPerSecond: 24, maximumFramesPerSecond: 60)
        )
        XCTAssertTrue(device.summaryText.contains("zoom 2.00x"))
        XCTAssertTrue(device.summaryText.contains("torch on"))
        XCTAssertTrue(device.summaryText.contains("iso 120.0"))
        XCTAssertTrue(device.summaryText.contains("whiteBalance locked"))
        XCTAssertTrue(device.summaryText.contains("fps 24.0-60.0"))
        XCTAssertTrue(device.summaryText.contains("format format-desc"))

        let advancedOutput = CameraAdvancedOutput()
        var receivedKinds: [CameraAdvancedEvent.Kind] = []
        var observerKinds: [CameraAdvancedEvent.Kind] = []
        advancedOutput.eventHandler = { receivedKinds.append($0.kind) }
        _ = advancedOutput.addEventObserver { observerKinds.append($0.kind) }
        advancedOutput.emitMetadataObjects(.init(objects: [], timestamp: CMTime(seconds: 3, preferredTimescale: 600)))
        advancedOutput.emitDepthData(.init(timestamp: CMTime(seconds: 5, preferredTimescale: 600)))
        let pixelBuffer = try makeCameraTestPixelBuffer(width: 8, height: 8)
        let frame = PixelBufferFrame(
            pixelBuffer: pixelBuffer,
            metadata: FrameMetadata(
                presentationTime: CMTime(seconds: 6, preferredTimescale: 600),
                sourceTime: CMTime(seconds: 6, preferredTimescale: 600),
                frameIndex: 0
            )
        )
        advancedOutput.emit(.arFrame(.init(
            frame: frame,
            timestamp: CMTime(seconds: 6, preferredTimescale: 600),
            includesAudio: true
        )))

        XCTAssertEqual(receivedKinds, [.metadataObjects, .depthData, .arFrame])
        XCTAssertEqual(observerKinds, [.metadataObjects, .depthData, .arFrame])
        XCTAssertEqual(advancedOutput.eventCount, 3)
        XCTAssertEqual(advancedOutput.latestEventKind, .arFrame)
        XCTAssertEqual(advancedOutput.latestEventSummaryText, "arFrame presentation 6.00s · audio yes")
        advancedOutput.reset()
        XCTAssertEqual(advancedOutput.eventCount, 0)
        XCTAssertNil(advancedOutput.latestEventKind)
        XCTAssertEqual(
            CameraAdvancedEvent.depthData(.init(timestamp: CMTime(seconds: 5, preferredTimescale: 600))).summaryText,
            "depthData synchronized no · timestamp 5.00s"
        )
    }

    @MainActor
    func testCameraRecordingControllerStopsAndFinishesGenericSource() throws {
        let frame = PixelBufferFrame(
            pixelBuffer: try makeCameraTestPixelBuffer(width: 16, height: 16),
            metadata: FrameMetadata(
                presentationTime: CMTime(seconds: 0, preferredTimescale: 600),
                duration: CMTime(value: 1, timescale: 30),
                sourceTime: CMTime(seconds: 0, preferredTimescale: 600),
                frameIndex: 0
            )
        )
        let source = CameraTestSource(frames: [frame])
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let controller = try CameraRecordingController(
            source: source,
            outputURL: outputURL
        )

        var states: [RecorderSink.State] = []
        var events: [String] = []
        controller.stateChangedHandler = { states.append($0) }
        controller.eventHandler = { event in
            switch event {
            case .willStart:
                events.append("willStart")
            case .didStart:
                events.append("start")
            case .didPause:
                events.append("pause")
            case .didResume:
                events.append("resume")
            case .didFinish:
                events.append("finish")
            case .didCancel:
                events.append("cancel")
            case .didFail(let description):
                events.append("fail:\(description)")
            case .clipCompleted(let clip):
                events.append("segment:\(clip.index)")
            case .clipCountChanged(let count):
                events.append("clips:\(count)")
            case .durationChanged(let duration):
                events.append(String(format: "duration:%.2f", duration.seconds))
            case .droppedFrame(let metadata):
                events.append("drop:\(metadata.frameIndex ?? -1)")
            }
        }

        controller.start()

        let expectation = expectation(description: "stop recording")
        var finishedClip: RecordedClip?
        controller.stopRecording { result in
            if case .success(let clip) = result {
                finishedClip = clip
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)

        XCTAssertEqual(controller.state, .finished)
        XCTAssertTrue(controller.summaryText.contains("recorder finished"))
        XCTAssertTrue(states.contains(.recording))
        XCTAssertTrue(states.contains(.finished))
        XCTAssertTrue(events.contains("start"))
        XCTAssertTrue(events.contains("finish"))
        XCTAssertEqual(finishedClip?.outputURL, outputURL)
        XCTAssertEqual(controller.recordedClip?.outputURL, outputURL)
        XCTAssertNotNil(controller.recordedClip?.makeAssetSource())
        XCTAssertNotNil(controller.recordedClip?.makeTimelinePipeline())
        XCTAssertNotNil(controller.recordedClip?.makeExportJob(outputURL: outputURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")))
        XCTAssertNotNil(controller.recordedClip?.makeExportTask(outputURL: outputURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")))
#if canImport(UIKit) || os(macOS)
        XCTAssertNotNil(controller.recordedClip?.makePlayerFrameSource())
        XCTAssertNotNil(controller.recordedClip?.makePreviewPipeline { _, _ in })
#endif
    }

    #if canImport(UIKit) && !os(watchOS)
    func testCameraDeviceControllerReturnsUnavailableSnapshotAndStoresPreferredFlashMode() {
        let controller = CameraDeviceController(
            deviceProvider: { nil },
            positionProvider: { .front }
        )

        let initialSnapshot = controller.snapshot
        XCTAssertEqual(initialSnapshot.position, .front)
        XCTAssertEqual(initialSnapshot.zoomFactor, 1)
        XCTAssertFalse(initialSnapshot.flashAvailable)
        XCTAssertFalse(initialSnapshot.torchAvailable)

        let updatedSnapshot = controller.setPreferredFlashMode(.on)
        XCTAssertEqual(controller.preferredFlashMode, .on)
        XCTAssertEqual(updatedSnapshot.position, .front)
    }

    func testCameraSourceConfigurationWithDevicePersistsControlPreferences() {
        let configuration = CameraSourceConfiguration.cameraDefaults()
            .withDevice {
                var device = $0
                device.focusMode = .locked
                device.exposureMode = .custom
                device.whiteBalanceMode = .locked
                device.initialZoomFactor = 2
                device.enablesSmoothAutoFocus = false
                device.subjectAreaMonitoringEnabled = false
                return device
            }

        XCTAssertEqual(configuration.device.focusMode, .locked)
        XCTAssertEqual(configuration.device.exposureMode, .custom)
        XCTAssertEqual(configuration.device.whiteBalanceMode, .locked)
        XCTAssertEqual(configuration.device.initialZoomFactor, 2)
        XCTAssertFalse(configuration.device.enablesSmoothAutoFocus)
        XCTAssertFalse(configuration.device.subjectAreaMonitoringEnabled)
    }
#endif

#if canImport(UIKit) && !os(watchOS)
    func testCameraEngineBuildsPreviewAndRecordingControllers() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )

        XCTAssertTrue(engine.previewLayer === engine.source.previewLayer)
        XCTAssertEqual(engine.snapshot.captureMode, .videoWithoutAudio)
        XCTAssertTrue(engine.summaryText.contains("mode videoWithoutAudio"))

        let previewController = engine.makePreviewController(mode: .processed, processors: [])
        XCTAssertEqual(previewController.mode, .processed)
        XCTAssertNotNil(previewController.previewPipeline)
        XCTAssertNotNil(previewController.previewSink)
        XCTAssertTrue(previewController.previewLayer === engine.source.previewLayer)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let recordingController = try engine.makeRecordingController(outputURL: outputURL)
        XCTAssertTrue(recordingController.source === engine.source)
        XCTAssertTrue(recordingController.pipeline.cameraSource === engine.source)
        XCTAssertEqual(engine.deviceSnapshot.position, engine.source.currentPosition)
        XCTAssertTrue(engine.capabilitySummaryText.contains("position"))
        XCTAssertNotNil(engine.previewSummaryText)
        XCTAssertNotNil(engine.recordingSummaryText)
    }

    func testCameraPreviewControllerSummarizesModeAndSourceState() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        let previewController = engine.makePreviewController(mode: .processed, processors: [])

        XCTAssertEqual(previewController.state, .idle)
        XCTAssertTrue(previewController.summaryText.contains("mode processed"))
        XCTAssertTrue(previewController.summaryText.contains("state idle"))
        XCTAssertTrue(previewController.summaryText.contains("source state"))
    }

    func testCameraEngineRebuildsTerminalProcessedPreviewPipeline() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        let firstController = engine.makePreviewController(mode: .processed, processors: [])
        let firstPipeline = try XCTUnwrap(firstController.previewPipeline)

        firstController.stop()
        let secondController = engine.startPreview(mode: .processed, processors: [])
        let secondPipeline = try XCTUnwrap(secondController.previewPipeline)

        XCTAssertFalse(firstController === secondController)
        XCTAssertFalse(firstPipeline === secondPipeline)
        XCTAssertEqual(firstController.state, .stopped)
        XCTAssertEqual(secondController.state, .running)
        XCTAssertEqual(firstPipeline.state, .finished)
        XCTAssertEqual(secondPipeline.state, .running)
    }

    func testCameraEngineRebuildsProcessedPreviewAfterProcessorFailure() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        let processingFailed = expectation(description: "processed preview fails")
        let processor = ClosureFrameProcessor { _, completion in
            processingFailed.fulfill()
            completion(.failure(NSError(domain: "CameraPreviewFailure", code: 1)))
        }
        let firstController = engine.makePreviewController(mode: .processed, processors: [processor])
        let firstPipeline = try XCTUnwrap(firstController.previewPipeline)
        let sampleBuffer = try makeCameraSampleBuffer(
            width: 16,
            height: 16,
            presentationTime: .zero
        )

        firstController.start()
        engine.source._setStateForTesting(.running)
        engine.source._emitForTesting(sampleBuffer: sampleBuffer, mediaType: .video)
        wait(for: [processingFailed], timeout: 1)

        XCTAssertEqual(firstController.state, .failed)
        let secondController = engine.startPreview(mode: .processed, processors: [])
        let secondPipeline = try XCTUnwrap(secondController.previewPipeline)

        XCTAssertFalse(firstController === secondController)
        XCTAssertFalse(firstPipeline === secondPipeline)
        XCTAssertEqual(secondController.state, .running)
    }

    func testCameraEngineStopRecordingFailsWithoutRecordingController() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        let expectation = expectation(description: "missing recording controller")
        var receivedError: Error?

        engine.stopRecording { result in
            if case .failure(let error) = result {
                receivedError = error
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 1)
        XCTAssertEqual(receivedError as? CameraEngineError, .recordingControllerUnavailable)
        XCTAssertNil(engine.recordedClip)
    }

    func testCameraEngineDiagnosticsSnapshotAggregatesCurrentState() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        _ = engine.makePreviewController(mode: .processed, processors: [])

        let diagnostics = engine.diagnosticsSnapshot
        XCTAssertTrue(diagnostics.sessionSummaryText.contains("mode videoWithoutAudio"))
        XCTAssertTrue(diagnostics.deviceSummaryText.contains("position"))
        XCTAssertTrue(diagnostics.capabilitySummaryText.contains("position"))
        XCTAssertTrue(diagnostics.advancedEventSummaryText.contains("No advanced camera events yet"))
        XCTAssertEqual(diagnostics.capabilityGateStatuses[.metadataObjects], engine.capabilitySnapshot.supportsMetadataObjects)
    }

    func testCameraEngineRecentEventsRemainBoundedWithConcurrentCallbacks() throws {
        nonisolated(unsafe) let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )

        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            for _ in 0..<500 {
                engine.deviceController.notifySubjectAreaChanged()
                _ = engine.recentEvents.count
            }
        }

        XCTAssertEqual(engine.recentEvents.count, 20)
        XCTAssertEqual(engine.diagnosticsSnapshot.recentEvents, engine.recentEvents)
    }

    func testCameraEngineDiagnosticsDoNotOverrideExternalSourceHandlers() throws {
        let engine = try CameraEngine(
            configuration: CameraCaptureConfiguration(captureMode: .videoWithoutAudio)
        )
        var receivedEvents: [CameraSessionEvent] = []
        let delivered = expectation(description: "主线程诊断与外部事件已投递")
        engine.source.sessionEventHandler = { event in
            receivedEvents.append(event)
            DispatchQueue.main.async { delivered.fulfill() }
        }

        engine.source._handleLifecycleActionForTesting(.didStartRunning)
        wait(for: [delivered], timeout: 2)
        XCTAssertEqual(receivedEvents, [.didStart])
        XCTAssertTrue(engine.diagnosticsSnapshot.recentEvents.contains("didStart"))
    }

    #if canImport(ARKit) && (os(iOS) || os(visionOS))
    @available(iOS 13.0, *)
    func testARFrameSourceSummaryTracksSupportAndAudioFlag() {
        let source = ARFrameSource(configuration: .init(includesAudio: true))
        XCTAssertTrue(source.summaryText.contains("supported yes"))
        XCTAssertTrue(source.summaryText.contains("audio yes"))
        XCTAssertTrue(source.summaryText.contains("events 0"))
        XCTAssertEqual(source.snapshot.includesAudio, true)
        XCTAssertEqual(source.snapshot.advancedEventCount, 0)
    }
    #endif

    #if canImport(UIKit) && !os(watchOS)
    @available(iOS 13.0, *)
    func testMultiCameraSnapshotIncludesUnsupportedReasonAndBranchSummaries() throws {
        let multiCamera = try MultiCameraSource()
        multiCamera.frontSource.advancedOutput.emitMetadataObjects(.init(objects: [], timestamp: CMTime(seconds: 2, preferredTimescale: 600)))
        let snapshot = multiCamera.snapshot

        XCTAssertEqual(snapshot.branches.count, 2)
        if snapshot.isSupported == false {
            XCTAssertNotNil(snapshot.unsupportedReason)
        }
        XCTAssertEqual(multiCamera.advancedOutput.eventCount, 1)
        XCTAssertEqual(multiCamera.advancedOutput.latestEventKind, .metadataObjects)
        XCTAssertTrue(multiCamera.summaryText.contains("events"))
        XCTAssertTrue(snapshot.branches[0].summaryText.contains("capability"))
    }
    #endif

    func testRecordingPipelineCameraSourceSnapshotCarriesCapabilitySnapshot() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let pipeline = try RecordingPipeline(
            configuration: .init(
                captureMode: .videoWithoutAudio,
                advanced: .init(metadataObjectTypes: [.face], enablesDepthData: true)
            ),
            outputURL: outputURL
        )

        let snapshot = try XCTUnwrap(pipeline.cameraSource?.snapshot)
        XCTAssertEqual(snapshot.capabilitySnapshot.supportsMetadataObjects, .supported)
        XCTAssertNotEqual(snapshot.capabilitySnapshot.supportsDepthData, .unknown)
    }
#endif
}

private final class CameraTestSource: MediaSource {
    weak var delegate: MediaSourceDelegate?
    private let frames: [MediaFrame]

    init(frames: [MediaFrame]) {
        self.frames = frames
    }

    func start() {
        frames.forEach { delegate?.mediaSource(self, didOutput: $0) }
        delegate?.mediaSourceDidFinish(self)
    }

    func pause() {}
    func resume() {}
    func stop() {}
    func cancel() {}
}

private func makeCameraTestPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_32BGRA,
        nil,
        &pixelBuffer
    )
    XCTAssertEqual(status, kCVReturnSuccess)
    return try XCTUnwrap(pixelBuffer)
}

#if canImport(UIKit) && !os(watchOS)
private func makeCameraSampleBuffer(
    width: Int,
    height: Int,
    presentationTime: CMTime
) throws -> CMSampleBuffer {
    let pixelBuffer = try makeCameraTestPixelBuffer(width: width, height: height)
    var formatDescription: CMVideoFormatDescription?
    let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pixelBuffer,
        formatDescriptionOut: &formatDescription
    )
    XCTAssertEqual(formatStatus, noErr)
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 30),
        presentationTimeStamp: presentationTime,
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pixelBuffer,
        formatDescription: try XCTUnwrap(formatDescription),
        sampleTiming: &timing,
        sampleBufferOut: &sampleBuffer
    )
    XCTAssertEqual(sampleStatus, noErr)
    return try XCTUnwrap(sampleBuffer)
}
#endif
