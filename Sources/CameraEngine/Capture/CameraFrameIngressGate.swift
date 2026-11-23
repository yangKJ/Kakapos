//
//  CameraFrameIngressGate.swift
//  Kakapos
//
//  Created by Condy on 2026/8/10.
//

import Foundation

public struct CameraFrameIngressSnapshot: Equatable, Sendable {
    public let maximumInFlightFrameCount: Int
    public let maximumInFlightAudioFrameCount: Int
    public let inFlightVideoFrameCount: Int
    public let inFlightAudioFrameCount: Int
    public let videoHighWaterMark: Int
    public let audioHighWaterMark: Int
    public let inFlightFrameCount: Int
    public let highWaterMark: Int
    public let droppedVideoFrameCount: Int
    public let droppedAudioFrameCount: Int

    public var droppedFrameCount: Int {
        droppedVideoFrameCount + droppedAudioFrameCount
    }
}

/// 每次运行来自 AVFoundation 的丢弃通知数。流不连续通知可能代表多个丢失样本。
public struct CameraCaptureOutputDrops: Equatable, Sendable {
    enum Reason { case late, outOfBuffers, discontinuity, unknown }

    public private(set) var late = 0
    public private(set) var outOfBuffers = 0
    public private(set) var discontinuity = 0
    public private(set) var unknown = 0

    public var total: Int { late + outOfBuffers + discontinuity + unknown }

    mutating func record(_ reason: Reason) {
        switch reason {
        case .late: late += 1
        case .outOfBuffers: outOfBuffers += 1
        case .discontinuity: discontinuity += 1
        case .unknown: unknown += 1
        }
    }
}

public struct CameraFrameDeliverySnapshot: Equatable, Sendable {
    public let receivedVideoFrameCount: Int
    public let videoBufferWidth: Int?
    public let videoBufferHeight: Int?
    public let videoBufferPixelFormat: UInt32?
    public let captureVideoDrops: CameraCaptureOutputDrops
    public let captureDepthDrops: CameraCaptureOutputDrops
    public let processingIngress: CameraFrameIngressSnapshot
    public let mainObserverIngress: CameraFrameIngressSnapshot
}

enum CameraFrameIngressMediaKind: Equatable {
    case video
    case audio
}

final class CameraFrameIngressGate {
    struct Token: Hashable {
        let generation: UInt64
        let identifier: UInt64
        let deliveryRevision: UInt64
    }

    private let lock = NSLock()
    private let maximumInFlightFrameCount: Int
    private let maximumInFlightAudioFrameCount: Int
    private var mediaKinds: [Token: CameraFrameIngressMediaKind] = [:]
    private var acceptingFrames = false
    private var generation: UInt64 = 0
    private var deliveryRevision: UInt64 = 0
    private var nextIdentifier: UInt64 = 0
    private var remainingBranchesByToken: [Token: Int] = [:]
    private var highWaterMark = 0
    private var videoHighWaterMark = 0
    private var audioHighWaterMark = 0
    private var droppedVideoFrameCount = 0
    private var droppedAudioFrameCount = 0

    init(maximumInFlightFrameCount: Int, maximumInFlightAudioFrameCount: Int = 12) {
        self.maximumInFlightFrameCount = max(1, maximumInFlightFrameCount)
        self.maximumInFlightAudioFrameCount = max(1, maximumInFlightAudioFrameCount)
    }

    var snapshot: CameraFrameIngressSnapshot {
        lock.lock()
        let snapshot = CameraFrameIngressSnapshot(
            maximumInFlightFrameCount: maximumInFlightFrameCount,
            maximumInFlightAudioFrameCount: maximumInFlightAudioFrameCount,
            inFlightVideoFrameCount: mediaKinds.values.filter { $0 == .video }.count,
            inFlightAudioFrameCount: mediaKinds.values.filter { $0 == .audio }.count,
            videoHighWaterMark: videoHighWaterMark,
            audioHighWaterMark: audioHighWaterMark,
            inFlightFrameCount: remainingBranchesByToken.count,
            highWaterMark: highWaterMark,
            droppedVideoFrameCount: droppedVideoFrameCount,
            droppedAudioFrameCount: droppedAudioFrameCount
        )
        lock.unlock()
        return snapshot
    }

    @discardableResult
    func reset() -> UInt64 {
        lock.lock()
        generation &+= 1
        acceptingFrames = true
        remainingBranchesByToken.removeAll(keepingCapacity: true)
        mediaKinds.removeAll(keepingCapacity: true)
        highWaterMark = 0
        videoHighWaterMark = 0
        audioHighWaterMark = 0
        droppedVideoFrameCount = 0
        droppedAudioFrameCount = 0
        let generation = generation
        lock.unlock()
        return generation
    }

    @discardableResult
    func rejectFurtherFrames() -> UInt64 {
        lock.lock()
        generation &+= 1
        acceptingFrames = false
        remainingBranchesByToken.removeAll(keepingCapacity: true)
        mediaKinds.removeAll(keepingCapacity: true)
        let generation = generation
        lock.unlock()
        return generation
    }

    func admit(mediaKind: CameraFrameIngressMediaKind, branchCount: Int) -> Token? {
        lock.lock()
        let capacity = mediaKind == .audio ? maximumInFlightAudioFrameCount : maximumInFlightFrameCount
        let count = mediaKinds.values.filter { $0 == mediaKind }.count
        guard acceptingFrames, count < capacity else {
            switch mediaKind {
            case .video:
                droppedVideoFrameCount += 1
            case .audio:
                droppedAudioFrameCount += 1
            }
            lock.unlock()
            return nil
        }
        nextIdentifier &+= 1
        let token = Token(generation: generation, identifier: nextIdentifier, deliveryRevision: deliveryRevision)
        remainingBranchesByToken[token] = max(1, branchCount)
        mediaKinds[token] = mediaKind
        if mediaKind == .audio { audioHighWaterMark = max(audioHighWaterMark, count + 1) }
        else { videoHighWaterMark = max(videoHighWaterMark, count + 1) }
        highWaterMark = max(highWaterMark, remainingBranchesByToken.count)
        lock.unlock()
        return token
    }

    func acceptsFrames(in expectedGeneration: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return acceptingFrames && expectedGeneration == generation
    }

    /// 保留运行代际和在途预算，直到每个旧帧实际归还自己的名额。
    func invalidateDeliveries() {
        lock.lock()
        deliveryRevision &+= 1
        lock.unlock()
    }

    func isActive(_ token: Token) -> Bool {
        lock.lock()
        let isActive = acceptingFrames
            && token.generation == generation
            && token.deliveryRevision == deliveryRevision
            && remainingBranchesByToken[token] != nil
        lock.unlock()
        return isActive
    }

    var currentGeneration: UInt64 {
        lock.lock(); defer { lock.unlock() }; return generation
    }

    func isCurrentGeneration(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        let isCurrent = expectedGeneration == generation
        lock.unlock()
        return isCurrent
    }

    func completeBranch(for token: Token) {
        lock.lock()
        guard token.generation == generation,
              let remainingBranches = remainingBranchesByToken[token] else {
            lock.unlock()
            return
        }
        if remainingBranches > 1 {
            remainingBranchesByToken[token] = remainingBranches - 1
        } else {
            remainingBranchesByToken[token] = nil
            mediaKinds[token] = nil
        }
        lock.unlock()
    }
}
