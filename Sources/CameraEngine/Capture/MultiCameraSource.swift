//
//  MultiCameraSource.swift
//  Kakapos
//
//  Created by Condy on 2026/6/22.
//

import Foundation
import KakaposMediaCore
import AVFoundation

#if canImport(UIKit) && !os(watchOS)
@available(iOS 13.0, *)
public final class MultiCameraSource: @unchecked Sendable {
    public enum StartError: LocalizedError, Equatable, Sendable {
        case unsupportedDevice
        case unsupportedDeviceCombination
        case hardwareBudgetExceeded

        public var errorDescription: String? {
            switch self {
            case .unsupportedDevice: return "This device does not support MultiCam."
            case .unsupportedDeviceCombination: return "This camera combination does not support simultaneous capture."
            case .hardwareBudgetExceeded: return "This MultiCam configuration exceeds the hardware budget."
            }
        }
    }

    public enum State: Equatable, Sendable {
        case idle, starting, running, partial, paused, stopped, failed
    }

    public struct BranchSnapshot {
        public let branchID: String
        public let position: CameraPosition
        public let stateDescription: String
        public let sourceSummaryText: String
        public let capabilitySummaryText: String

        public var summaryText: String {
            "\(branchID) state \(stateDescription) · \(sourceSummaryText) · capability \(capabilitySummaryText)"
        }
    }

    public struct Snapshot {
        public let isSupported: Bool
        public let unsupportedReason: String?
        public let state: State
        public let startError: StartError?
        public let hardwareCost: Float
        public let systemPressureCost: Float
        public let branches: [BranchSnapshot]
        public let advancedEventCount: Int
        public let latestAdvancedEventSummaryText: String
    }

    public let session: AVCaptureMultiCamSession
    public let frontSource: CameraSource
    public let backSource: CameraSource
    public let advancedOutput = CameraAdvancedOutput()
    private var frontAdvancedEventObserver: UUID?
    private var backAdvancedEventObserver: UUID?
    private var frontSessionObserver: UUID?
    private var backSessionObserver: UUID?
    private let statusLock = NSLock()
    private var startError: StartError?
    private var budget: (hardware: Float, pressure: Float) = (0, 0)

    public var state: State {
        statusLock.lock()
        let failed = startError != nil
        statusLock.unlock()
        return failed ? .failed : Self.aggregateState(front: frontSource.state, back: backSource.state)
    }

    public var snapshot: Snapshot {
        statusLock.lock()
        let (error, budget) = (startError, budget)
        statusLock.unlock()
        let front = frontSource.summary
        let back = backSource.summary
        return Snapshot(
            isSupported: Self.isSupported,
            unsupportedReason: Self.isSupported ? nil : StartError.unsupportedDevice.localizedDescription,
            state: error == nil ? Self.aggregateState(front: front.state, back: back.state) : .failed,
            startError: error,
            hardwareCost: budget.hardware,
            systemPressureCost: budget.pressure,
            branches: [
                BranchSnapshot(
                    branchID: "front",
                    position: .front,
                    stateDescription: String(describing: front.state),
                    sourceSummaryText: front.summaryText,
                    capabilitySummaryText: front.capabilitySnapshot.summaryText
                ),
                BranchSnapshot(
                    branchID: "back",
                    position: .back,
                    stateDescription: String(describing: back.state),
                    sourceSummaryText: back.summaryText,
                    capabilitySummaryText: back.capabilitySnapshot.summaryText
                )
            ],
            advancedEventCount: advancedOutput.eventCount,
            latestAdvancedEventSummaryText: advancedOutput.latestEventSummaryText
        )
    }

    public var summaryText: String {
        let currentSnapshot = snapshot
        let branchText = currentSnapshot.branches.map(\.summaryText).joined(separator: " · ")
        var text = "supported \(currentSnapshot.isSupported ? "yes" : "no")"
        if let unsupportedReason = currentSnapshot.unsupportedReason {
            text += " · reason \(unsupportedReason)"
        }
        text += " · \(branchText) · events \(currentSnapshot.advancedEventCount) · latest \(currentSnapshot.latestAdvancedEventSummaryText)"
        return text
    }

    public static var isSupported: Bool {
        AVCaptureMultiCamSession.isMultiCamSupported
    }

    public init(
        frontConfiguration: CameraCaptureConfiguration = .init(
            captureMode: .videoWithoutAudio,
            preferredPosition: .front,
            preferredDeviceTypes: [.wideAngle]
        ),
        backConfiguration: CameraCaptureConfiguration = .init(
            captureMode: .videoWithoutAudio,
            preferredPosition: .back,
            preferredDeviceTypes: [.wideAngle]
        )
    ) throws {
        self.session = AVCaptureMultiCamSession()
        self.frontSource = try CameraSource(session: session, configuration: frontConfiguration)
        self.backSource = try CameraSource(session: session, configuration: backConfiguration)
        frontSource.frameHandler = { [weak self] frame in
            self?.advancedOutput.emitMultiCamFrame(.init(branchID: "front", position: .front, frame: frame, connectionDescription: "front-camera"))
        }
        backSource.frameHandler = { [weak self] frame in
            self?.advancedOutput.emitMultiCamFrame(.init(branchID: "back", position: .back, frame: frame, connectionDescription: "back-camera"))
        }
        frontAdvancedEventObserver = frontSource.advancedOutput.addEventObserver { [weak self] event in
            self?.advancedOutput.emit(event)
        }
        backAdvancedEventObserver = backSource.advancedOutput.addEventObserver { [weak self] event in
            self?.advancedOutput.emit(event)
        }
        frontSessionObserver = observeBudgetChanges(from: frontSource)
        backSessionObserver = observeBudgetChanges(from: backSource)
    }

    deinit {
        if let frontSessionObserver { frontSource.removeSessionEventObserver(frontSessionObserver) }
        if let backSessionObserver { backSource.removeSessionEventObserver(backSessionObserver) }

        if let frontAdvancedEventObserver {
            frontSource.advancedOutput.removeEventObserver(frontAdvancedEventObserver)
        }
        if let backAdvancedEventObserver {
            backSource.advancedOutput.removeEventObserver(backAdvancedEventObserver)
        }
    }

    public func start() {
        let owner = frontSource.sessionOwner
        owner.queue.async {
            let preflight = self.preflightStart()
            self.setStartError(preflight)
            guard preflight == nil else { return }
            owner.batch(validating: {
                guard self.refreshBudget() > 1 else { return true }
                self.setStartError(.hardwareBudgetExceeded)
                self.frontSource.rejectMultiCamStart(StartError.hardwareBudgetExceeded)
                self.backSource.rejectMultiCamStart(StartError.hardwareBudgetExceeded)
                return false
            }) {
                self.frontSource.start()
                self.backSource.start()
            }
        }
    }

    private func setStartError(_ error: StartError?) {
        statusLock.lock()
        startError = error
        statusLock.unlock()
    }

    @discardableResult
    private func refreshBudget() -> Float {
        let hardware = session.hardwareCost
        let pressure = session.systemPressureCost
        statusLock.lock()
        budget = (hardware, pressure)
        statusLock.unlock()
        return hardware
    }

    private func observeBudgetChanges(from source: CameraSource) -> UUID {
        let owner = source.sessionOwner
        return source.addSessionEventObserver { [weak self] event in
            switch event {
            case .didStart, .positionChanged, .systemPressureChanged:
                owner.queue.async { [weak self] in self?.refreshBudget() }
            default:
                break
            }
        }
    }

    private func preflightStart() -> StartError? {
        guard Self.isSupported else { return .unsupportedDevice }
        guard let front = frontSource.candidateVideoDevice(), let back = backSource.candidateVideoDevice(), front != back else {
            return .unsupportedDeviceCombination
        }
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: Array(Set([front.deviceType, back.deviceType])),
            mediaType: .video, position: .unspecified)
        guard devices.supportedMultiCamDeviceSets.contains(where: { $0.contains(front) && $0.contains(back) }) else {
            return .unsupportedDeviceCombination
        }
        return nil
    }

    static func aggregateState(front: CameraSessionState, back: CameraSessionState) -> State {
        if front == .running, back == .running { return .running }
        if front == .running || back == .running { return .partial }
        if front == .starting || back == .starting || front == .recovering || back == .recovering { return .starting }
        if front == .paused || back == .paused { return .paused }
        if front == .error || back == .error || front == .unauthorized || back == .unauthorized { return .failed }
        if front == .stopped || back == .stopped { return .stopped }
        return .idle
    }

    public func pause() {
        frontSource.pause()
        backSource.pause()
    }

    public func resume() {
        frontSource.resume()
        backSource.resume()
    }

    public func stop() {
        frontSource.stop()
        backSource.stop()
    }

    public func cancel() {
        frontSource.cancel()
        backSource.cancel()
    }
}
#endif
