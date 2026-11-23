//
//  CameraDeviceController.swift
//  Kakapos
//
//  Created by Condy on 2026/6/22.
//

import Darwin
import Foundation
import KakaposMediaCore
import AVFoundation
import CoreGraphics

enum CameraWhiteBalanceReading {
    static func read<Value>(
        gains: SIMD3<Float>,
        maximumGain: Float,
        convert: () -> Value
    ) -> Value? {
        // 设备暂时返回的越界读数会让 AVFoundation 抛出 Objective-C 异常。
        guard maximumGain.isFinite, maximumGain >= 1,
              (1...maximumGain).contains(gains.x),
              (1...maximumGain).contains(gains.y),
              (1...maximumGain).contains(gains.z) else { return nil }
        return convert()
    }
}

#if canImport(UIKit) && !os(watchOS)
public enum CameraDeviceControlError: Error, LocalizedError, Equatable {
    case deviceUnavailable
    case unsupportedControl(String)
    case cannotLockDevice(String)
    case invalidZoomFactor(CGFloat)

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "Camera device unavailable"
        case .unsupportedControl(let description):
            return "Unsupported camera control: \(description)"
        case .cannotLockDevice(let description):
            return "Cannot lock camera device for \(description)"
        case .invalidZoomFactor(let zoomFactor):
            return "Invalid zoom factor \(zoomFactor)"
        }
    }
}

public final class CameraDeviceController {
    public struct DisplayZoomProfile: Equatable, Sendable {
        public let range: ClosedRange<CGFloat>
        public let nativeStops: [CGFloat]
        private let multiplier: CGFloat

        init(range: ClosedRange<CGFloat>, nativeStops: [CGFloat], multiplier: CGFloat = 1) {
            self.range = range
            self.nativeStops = nativeStops
            self.multiplier = multiplier
        }

        public func rawZoomFactor(forDisplay factor: CGFloat) -> CGFloat { factor / multiplier }
        public func displayZoomFactor(forRaw factor: CGFloat) -> CGFloat { factor * multiplier }

        static func mainLensMultiplier(index: Int, switchOverFactors: [CGFloat]) -> CGFloat? {
            let anchors = [CGFloat(1)] + switchOverFactors
            guard anchors.indices.contains(index), anchors[index].isFinite, anchors[index] > 0 else { return nil }
            return 1 / anchors[index]
        }
    }
    public typealias DeviceProvider = () -> AVCaptureDevice?
    public typealias PositionProvider = () -> CameraPosition

    public var eventHandler: ((CameraDeviceEvent) -> Void)?
    public private(set) var focusPoint: CGPoint?
    public private(set) var exposurePoint: CGPoint?
    public private(set) var preferredFlashMode: AVCaptureDevice.FlashMode = .off
    public private(set) var preferredDeviceType: CameraDeviceType?

    var sessionOwner: CameraSessionOwner?
    private let deviceProvider: DeviceProvider
    private let positionProvider: PositionProvider
    private let eventDispatcher = CameraEventDispatcher<CameraDeviceEvent>()

    public init(
        deviceProvider: @escaping DeviceProvider,
        positionProvider: @escaping PositionProvider
    ) {
        self.deviceProvider = deviceProvider
        self.positionProvider = positionProvider
    }

    @discardableResult
    public func addEventObserver(_ handler: @escaping (CameraDeviceEvent) -> Void) -> UUID {
        eventDispatcher.addObserver(handler)
    }

    public func removeEventObserver(_ token: UUID) {
        eventDispatcher.removeObserver(token)
    }

    public var snapshot: CameraDeviceSnapshot {
        guard let device = deviceProvider() else {
            return CameraDeviceSnapshot(
                position: positionProvider(),
                zoomFactor: 1,
                displayZoomFactor: 1,
                lensPosition: nil,
                exposureBias: nil,
                iso: nil,
                exposureDuration: nil,
                torchActive: false,
                flashAvailable: false,
                torchAvailable: false,
                focusPoint: focusPoint,
                exposurePoint: exposurePoint,
                focusMode: nil,
                exposureMode: nil,
                whiteBalanceMode: nil,
                activeDeviceType: nil,
                subjectAreaMonitoringEnabled: false,
                isAdjustingFocus: false,
                isAdjustingExposure: false,
                whiteBalanceGains: [],
                activeFormatDescription: nil,
                activeFrameRateRange: nil
            )
        }
        let frameRateRange = device.activeVideoMinFrameDuration.isValid && device.activeVideoMaxFrameDuration.isValid
            ? CameraFrameRateRange(
                minimumFramesPerSecond: device.activeVideoMaxFrameDuration.seconds > 0 ? 1 / device.activeVideoMaxFrameDuration.seconds : 0,
                maximumFramesPerSecond: device.activeVideoMinFrameDuration.seconds > 0 ? 1 / device.activeVideoMinFrameDuration.seconds : 0
            )
            : nil
        return CameraDeviceSnapshot(
            position: positionProvider(),
            zoomFactor: device.videoZoomFactor,
            displayZoomFactor: displayZoomFactor(for: device),
            lensPosition: device.isFocusModeSupported(.locked) ? device.lensPosition : nil,
            exposureBias: device.exposureTargetBias,
            iso: device.iso,
            exposureDuration: device.exposureDuration,
            torchActive: device.isTorchActive,
            flashAvailable: device.hasFlash,
            torchAvailable: device.hasTorch,
            focusPoint: focusPoint,
            exposurePoint: exposurePoint,
            focusMode: CameraFocusMode(device.focusMode),
            exposureMode: CameraExposureMode(device.exposureMode),
            whiteBalanceMode: CameraWhiteBalanceMode(device.whiteBalanceMode),
            activeDeviceType: device.deviceType.rawValue,
            subjectAreaMonitoringEnabled: device.isSubjectAreaChangeMonitoringEnabled,
            isAdjustingFocus: device.isAdjustingFocus,
            isAdjustingExposure: device.isAdjustingExposure,
            whiteBalanceGains: [
                device.deviceWhiteBalanceGains.redGain,
                device.deviceWhiteBalanceGains.greenGain,
                device.deviceWhiteBalanceGains.blueGain
            ],
            activeFormatDescription: "\(device.activeFormat.formatDescription)",
            activeFrameRateRange: frameRateRange
        )
    }

    private static let hardwareModelIdentifier: String? = {
        var system = utsname()
        guard uname(&system) == 0 else { return nil }
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    var primaryPhotoDeviceType: String? {
        guard let device = deviceProvider() else { return nil }
        guard device.isVirtualDevice else { return device.deviceType.rawValue }
        if #available(iOS 15.0, macCatalyst 15.0, tvOS 17.0, *) {
            return device.activePrimaryConstituent?.deviceType.rawValue
        }
        return nil
    }

    func hardwareObservation(at point: CameraHardwareObservation.Point) -> CameraHardwareObservation? {
        guard let device = deviceProvider() else { return nil }
        let gains = device.deviceWhiteBalanceGains
        let white = Self.readWhiteBalance(on: device, gains: gains)
        let primary: String?
        if #available(iOS 15.0, *) {
            primary = device.activePrimaryConstituent?.uniqueID
        } else {
            primary = nil
        }
        return CameraHardwareObservation(point: point, hostTimeSeconds: ProcessInfo.processInfo.systemUptime,
            iso: Double(device.iso), minimumISO: Double(device.activeFormat.minISO),
            exposureSeconds: device.exposureDuration.seconds, exposureBiasEV: Double(device.exposureTargetBias),
            fNumber: Double(device.lensAperture),
            temperatureKelvin: white.map { Double($0.temperature) } ?? 0,
            tint: white.map { Double($0.tint) } ?? 0,
            whiteBalanceGains: white.map { _ in [Double(gains.redGain), Double(gains.greenGain), Double(gains.blueGain)] } ?? [],
            whiteBalanceIsManual: device.whiteBalanceMode == .locked, torchActive: device.isTorchActive,
            deviceModelIdentifier: Self.hardwareModelIdentifier,
            cameraIdentifier: device.deviceType.rawValue + ":" + String(device.position.rawValue),
            zoomFactor: Double(device.videoZoomFactor), primaryCameraIdentifier: primary)
    }

    @discardableResult
    public func setZoomFactor(_ zoomFactor: CGFloat) throws -> CameraDeviceSnapshot {
        guard zoomFactor >= 1 else {
            throw CameraDeviceControlError.invalidZoomFactor(zoomFactor)
        }
        return try withLockedDevice(operation: "set zoom factor") { device in
            let resolved = min(max(zoomFactor, 1), device.activeFormat.videoMaxZoomFactor)
            device.videoZoomFactor = resolved
            emit(.zoomFactorChanged(resolved))
        }
    }

    /// 交互调度使用的压力分档；未知设备或不支持的平台保留nil。
    public var systemPressureLevel: Int? {
        #if os(iOS)
        guard let state = deviceProvider()?.systemPressureState else { return nil }
        switch state.level {
        case .nominal, .fair: return 0
        case .serious: return 1
        case .critical, .shutdown: return 2
        default: return nil
        }
        #else
        return nil
        #endif
    }

    public var exposureBiasRange: ClosedRange<Float>? {
        guard let device = deviceProvider() else { return nil }
        return device.minExposureTargetBias...device.maxExposureTargetBias
    }

    /// 界面倍率与设备倍率可能不同，例如三摄的设备 1 倍对应界面 0.5 倍。
    public var displayZoomRange: ClosedRange<CGFloat>? {
        guard let device = deviceProvider() else { return nil }
        let multiplier = displayZoomMultiplier(for: device)
        let minimum = device.minAvailableVideoZoomFactor
        let maximum = max(minimum, min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
        return (minimum * multiplier)...(maximum * multiplier)
    }

    public var displayZoomProfile: DisplayZoomProfile? {
        guard let device = deviceProvider() else { return nil }
        let multiplier = displayZoomMultiplier(for: device)
        let minimum = device.minAvailableVideoZoomFactor
        let maximum = max(minimum, min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
        let stops = nativeZoomStops(for: device).map { $0 * multiplier }
            .filter { $0 >= minimum * multiplier && $0 <= maximum * multiplier }
        let uniqueStops = stops.reduce(into: [CGFloat]()) { result, value in
            if result.allSatisfy({ abs($0 - value) > 0.001 }) { result.append(value) }
        }.sorted()
        return DisplayZoomProfile(
            range: (minimum * multiplier)...(maximum * multiplier),
            nativeStops: uniqueStops,
            multiplier: multiplier
        )
    }

    /// 输入与范围均为界面倍率；返回快照继续记录实际设备倍率。
    @discardableResult
    public func setDisplayZoomFactor(_ factor: CGFloat) throws -> CameraDeviceSnapshot {
        guard factor.isFinite, factor > 0 else { throw CameraDeviceControlError.invalidZoomFactor(factor) }
        return try withLockedDevice(operation: "set display zoom factor") { device in
            let multiplier = displayZoomMultiplier(for: device)
            let minimum = device.minAvailableVideoZoomFactor
            let maximum = max(minimum, min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
            let resolved = min(max(factor / multiplier, minimum), maximum)
            device.videoZoomFactor = resolved
            emit(.zoomFactorChanged(resolved))
        }
    }

    private func displayZoomMultiplier(for device: AVCaptureDevice) -> CGFloat {
        #if os(iOS) || os(tvOS) || targetEnvironment(macCatalyst)
        if #available(iOS 18, macCatalyst 14, tvOS 17, *) {
            let multiplier = device.displayVideoZoomFactorMultiplier
            if multiplier.isFinite, multiplier > 0 { return multiplier }
        }
        #endif
        #if os(iOS) || os(tvOS) || targetEnvironment(macCatalyst)
        if #available(iOS 13, macCatalyst 14, tvOS 17, *), device.isVirtualDevice,
           let wideIndex = device.constituentDevices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }) {
            let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
            if let multiplier = DisplayZoomProfile.mainLensMultiplier(index: wideIndex, switchOverFactors: switchOvers) {
                return multiplier
            }
        }
        #endif
        return 1
    }

    private func displayZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        device.videoZoomFactor * displayZoomMultiplier(for: device)
    }

    func displayZoomFactor(forRaw factor: CGFloat) -> CGFloat {
        deviceProvider().map { factor * displayZoomMultiplier(for: $0) } ?? factor
    }

    private func nativeZoomStops(for device: AVCaptureDevice) -> [CGFloat] {
        var values: [CGFloat] = [1]
        #if os(iOS) || os(tvOS) || targetEnvironment(macCatalyst)
        if #available(iOS 13, macCatalyst 14, tvOS 17, *) {
            values += device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        }
        #endif
        if #available(iOS 16, macOS 13, macCatalyst 16, tvOS 17, *) {
            values += device.activeFormat.secondaryNativeResolutionZoomFactors
        }
        return values.filter { $0.isFinite && $0 > 0 }
    }

    @discardableResult
    public func rampZoomFactor(to zoomFactor: CGFloat, rate: Float = 8) throws -> CameraDeviceSnapshot {
        guard zoomFactor >= 1 else {
            throw CameraDeviceControlError.invalidZoomFactor(zoomFactor)
        }
        return try withLockedDevice(operation: "ramp zoom factor") { device in
            let resolved = min(max(zoomFactor, 1), device.activeFormat.videoMaxZoomFactor)
            device.ramp(toVideoZoomFactor: resolved, withRate: rate)
            emit(.zoomFactorChanged(resolved))
        }
    }

    /// 取消后固定到读到的实际倍率，避免缓出继续改变拍摄构图。
    @discardableResult
    public func stopZoomRamp() throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "stop zoom ramp") { device in
            let actual = device.videoZoomFactor
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = actual
            emit(.zoomFactorChanged(actual))
        }
    }

    @discardableResult
    public func setFocusPoint(_ point: CGPoint, mode: CameraFocusMode? = nil) throws -> CameraDeviceSnapshot {
        focusPoint = point
        return try withLockedDevice(operation: "set focus point") { device in
            guard device.isFocusPointOfInterestSupported else {
                throw CameraDeviceControlError.unsupportedControl("focus point")
            }
            if let mode, device.isFocusModeSupported(mode.avFoundationMode) {
                device.focusMode = mode.avFoundationMode
            }
            device.focusPointOfInterest = point
            emit(.focusPointChanged(point))
        }
    }

    @discardableResult
    public func setExposurePoint(_ point: CGPoint, mode: CameraExposureMode? = nil) throws -> CameraDeviceSnapshot {
        exposurePoint = point
        return try withLockedDevice(operation: "set exposure point") { device in
            guard device.isExposurePointOfInterestSupported else {
                throw CameraDeviceControlError.unsupportedControl("exposure point")
            }
            if let mode, device.isExposureModeSupported(mode.avFoundationMode) {
                device.exposureMode = mode.avFoundationMode
            }
            device.exposurePointOfInterest = point
            emit(.exposurePointChanged(point))
        }
    }

    @discardableResult
    public func setExposureBias(_ bias: Float) throws -> CameraDeviceSnapshot {
        return try withLockedDevice(operation: "set exposure bias") { device in
            let resolved = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(resolved)
            emit(.exposureBiasChanged(resolved))
        }
    }

    @discardableResult
    public func setFocusMode(_ focusMode: CameraFocusMode) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set focus mode") { device in
            guard device.isFocusModeSupported(focusMode.avFoundationMode) else {
                throw CameraDeviceControlError.unsupportedControl("focus mode \(focusMode)")
            }
            device.focusMode = focusMode.avFoundationMode
            emit(.focusModeChanged(focusMode))
        }
    }

    @discardableResult
    public func setLensPosition(_ lensPosition: Float) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set lens position") { device in
            guard device.isLockingFocusWithCustomLensPositionSupported else {
                throw CameraDeviceControlError.unsupportedControl("lens position")
            }
            let resolved = min(max(lensPosition, 0), 1)
            device.setFocusModeLocked(lensPosition: resolved)
            emit(.lensPositionChanged(resolved))
            emit(.focusModeChanged(.locked))
        }
    }

    @discardableResult
    public func setExposureMode(_ exposureMode: CameraExposureMode) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set exposure mode") { device in
            guard device.isExposureModeSupported(exposureMode.avFoundationMode) else {
                throw CameraDeviceControlError.unsupportedControl("exposure mode \(exposureMode)")
            }
            device.exposureMode = exposureMode.avFoundationMode
            emit(.exposureModeChanged(exposureMode))
        }
    }

    @discardableResult
    public func setCustomExposure(duration: CMTime, iso: Float) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set custom exposure") { device in
            guard device.isExposureModeSupported(.custom) else {
                throw CameraDeviceControlError.unsupportedControl("custom exposure")
            }
            let resolvedISO = min(max(iso, device.activeFormat.minISO), device.activeFormat.maxISO)
            device.setExposureModeCustom(duration: duration, iso: resolvedISO)
            emit(.exposureModeChanged(.custom))
            emit(.exposureDurationChanged(duration))
            emit(.isoChanged(resolvedISO))
        }
    }

    @discardableResult
    public func setWhiteBalanceMode(_ whiteBalanceMode: CameraWhiteBalanceMode) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set white balance mode") { device in
            guard device.isWhiteBalanceModeSupported(whiteBalanceMode.avFoundationMode) else {
                throw CameraDeviceControlError.unsupportedControl("white balance mode \(whiteBalanceMode)")
            }
            device.whiteBalanceMode = whiteBalanceMode.avFoundationMode
            emit(.whiteBalanceModeChanged(whiteBalanceMode))
        }
    }

    @discardableResult
    public func lockWhiteBalanceGains(red: Float, green: Float, blue: Float) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "lock white balance gains") { device in
            guard device.isWhiteBalanceModeSupported(.locked) else {
                throw CameraDeviceControlError.unsupportedControl("white balance gains")
            }
            var gains = AVCaptureDevice.WhiteBalanceGains(
                redGain: red,
                greenGain: green,
                blueGain: blue
            )
            gains.redGain = min(max(1, gains.redGain), device.maxWhiteBalanceGain)
            gains.greenGain = min(max(1, gains.greenGain), device.maxWhiteBalanceGain)
            gains.blueGain = min(max(1, gains.blueGain), device.maxWhiteBalanceGain)
            device.setWhiteBalanceModeLocked(with: gains)
            emit(.whiteBalanceModeChanged(.locked))
            emit(.whiteBalanceGainsChanged([gains.redGain, gains.greenGain, gains.blueGain]))
        }
    }

    /// 色温和偏色由当前设备转换为增益，避免消费者复制相机标定数学。
    @discardableResult
    public func lockWhiteBalance(temperature: Float, tint: Float) throws -> CameraDeviceSnapshot {
        guard temperature.isFinite, tint.isFinite, (1000...15000).contains(temperature), (-200...200).contains(tint) else {
            throw CameraDeviceControlError.unsupportedControl("white balance temperature/tint")
        }
        return try withLockedDevice(operation: "lock white balance temperature/tint") { device in
            guard device.isWhiteBalanceModeSupported(.locked) else {
                throw CameraDeviceControlError.unsupportedControl("white balance temperature/tint")
            }
            var gains = device.deviceWhiteBalanceGains(for: .init(temperature: temperature, tint: tint))
            gains.redGain = min(max(1, gains.redGain), device.maxWhiteBalanceGain)
            gains.greenGain = min(max(1, gains.greenGain), device.maxWhiteBalanceGain)
            gains.blueGain = min(max(1, gains.blueGain), device.maxWhiteBalanceGain)
            device.setWhiteBalanceModeLocked(with: gains)
            emit(.whiteBalanceModeChanged(.locked))
            emit(.whiteBalanceGainsChanged([gains.redGain, gains.greenGain, gains.blueGain]))
        }
    }

    public var whiteBalanceTemperatureAndTint: (temperature: Float, tint: Float)? {
        guard let device = deviceProvider() else { return nil }
        return Self.readWhiteBalance(on: device, gains: device.deviceWhiteBalanceGains)
    }

    private static func readWhiteBalance(
        on device: AVCaptureDevice,
        gains: AVCaptureDevice.WhiteBalanceGains
    ) -> (temperature: Float, tint: Float)? {
        guard let values = CameraWhiteBalanceReading.read(
            gains: SIMD3(gains.redGain, gains.greenGain, gains.blueGain),
            maximumGain: device.maxWhiteBalanceGain,
            convert: { device.temperatureAndTintValues(for: gains) }
        ), values.temperature.isFinite, values.temperature > 0, values.tint.isFinite else { return nil }
        return (values.temperature, values.tint)
    }

    @discardableResult
    public func setSmoothAutoFocusEnabled(_ isEnabled: Bool) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "set smooth auto focus") { device in
            guard device.isSmoothAutoFocusSupported else {
                throw CameraDeviceControlError.unsupportedControl("smooth auto focus")
            }
            device.isSmoothAutoFocusEnabled = isEnabled
            emit(.smoothAutoFocusChanged(isEnabled))
        }
    }

    @discardableResult
    public func resetSubjectAreaMonitoring(enabled: Bool = true) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "reset subject area monitoring") { device in
            device.isSubjectAreaChangeMonitoringEnabled = enabled
            emit(.subjectAreaMonitoringChanged(enabled))
        }
    }

    @discardableResult
    public func setTorchActive(_ isActive: Bool, level: Float = AVCaptureDevice.maxAvailableTorchLevel) throws -> CameraDeviceSnapshot {
        return try withLockedDevice(operation: "set torch") { device in
            guard device.hasTorch else {
                throw CameraDeviceControlError.unsupportedControl("torch")
            }
            if isActive {
                try device.setTorchModeOn(level: min(max(level, 0), AVCaptureDevice.maxAvailableTorchLevel))
            } else {
                device.torchMode = .off
            }
            emit(.torchActiveChanged(isActive))
        }
    }

    @discardableResult
    public func setPreferredFlashMode(_ flashMode: AVCaptureDevice.FlashMode) -> CameraDeviceSnapshot {
        preferredFlashMode = flashMode
        emit(.flashModeChanged(flashMode))
        return snapshot
    }

    @discardableResult
    public func selectPreferredDeviceType(_ deviceType: CameraDeviceType) -> CameraDeviceSnapshot {
        preferredDeviceType = deviceType
        return snapshot
    }

    @discardableResult
    public func selectFrameRateRange(_ range: CameraFrameRateRange) throws -> CameraDeviceSnapshot {
        return try withLockedDevice(operation: "select frame rate range") { device in
            guard device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameRate <= range.minimumFramesPerSecond && $0.maxFrameRate >= range.maximumFramesPerSecond
            }) else { throw CameraDeviceControlError.unsupportedControl("frame rate range") }
            let durations = try range.frameDurations()
            device.activeVideoMinFrameDuration = durations.minimum
            device.activeVideoMaxFrameDuration = durations.maximum
            emit(.frameRateChanged(range))
        }
    }

    @discardableResult
    public func selectFormat(where matches: (AVCaptureDevice.Format) -> Bool) throws -> CameraDeviceSnapshot {
        return try withLockedDevice(operation: "select device format") { device in
            guard let format = device.formats.first(where: matches) else {
                throw CameraDeviceControlError.unsupportedControl("matching format")
            }
            device.activeFormat = format
            emit(.formatChanged("\(format.formatDescription)"))
        }
    }

    @discardableResult
    public func selectBestFormat(_ score: (AVCaptureDevice.Format) -> Int) throws -> CameraDeviceSnapshot {
        try withLockedDevice(operation: "select best device format") { device in
            let best = device.formats.max { score($0) < score($1) }
            guard let best else {
                throw CameraDeviceControlError.unsupportedControl("best format")
            }
            device.activeFormat = best
            emit(.formatChanged("\(best.formatDescription)"))
        }
    }

    public func notifySubjectAreaChanged() {
        emit(.subjectAreaChanged)
    }

    public func notifyCleanApertureChanged(_ aperture: CGRect) {
        emit(.cleanApertureChanged(aperture))
    }

    public func notifySystemPressureChanged(_ level: String) {
        emit(.systemPressureChanged(level))
    }

    public func refreshAdjustingState() {
        guard let device = deviceProvider() else { return }
        emit(.focusAdjustmentChanged(device.isAdjustingFocus))
        emit(.exposureAdjustmentChanged(device.isAdjustingExposure))
    }

    func emit(_ event: CameraDeviceEvent) {
        eventHandler?(event)
        eventDispatcher.emit(event)
    }

    private func withLockedDevice(
        operation: String,
        block: (AVCaptureDevice) throws -> Void
    ) throws -> CameraDeviceSnapshot {
        if let sessionOwner { return try sessionOwner.sync { try withLockedDeviceOnOwner(operation: operation, block: block) } }
        return try withLockedDeviceOnOwner(operation: operation, block: block)
    }
    private func withLockedDeviceOnOwner(operation: String, block: (AVCaptureDevice) throws -> Void) throws -> CameraDeviceSnapshot {
        guard let device = deviceProvider() else { throw CameraDeviceControlError.deviceUnavailable }
        do {
            try device.lockForConfiguration()
        } catch {
            throw CameraDeviceControlError.cannotLockDevice(operation)
        }
        defer { device.unlockForConfiguration() }
        try block(device)
        return snapshot
    }
}

public typealias CameraDisplayZoomProfile = CameraDeviceController.DisplayZoomProfile
#endif
