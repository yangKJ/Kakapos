//
//  FrameProcessor.swift
//  Kakapos
//
//  Created by Condy on 2026/6/21.
//

import Foundation

public protocol FrameProcessor {
    func process(_ frame: MediaFrame, completion: @escaping (Result<MediaFrame, Error>) -> Void)
}

public protocol FrameProcessingOperation: AnyObject, Sendable {
    func cancel()
}

public protocol CancellableFrameProcessor: FrameProcessor {
    @discardableResult
    func processCancellable(
        _ frame: MediaFrame,
        completion: @escaping (Result<MediaFrame, Error>) -> Void
    ) -> FrameProcessingOperation
}

public struct FrameProcessorCapabilities: Equatable, Sendable {
    public let acceptedPixelFormats: Set<FramePixelFormat>
    public let supportedDynamicRanges: Set<FrameDynamicRange>
    /// 描述处理结果是否保留输入色彩信息；这是供编排与诊断使用的事实字段，不参与输入准入。
    public let preservesColorInformation: Bool
    /// 每条处理链的帧并发上限；nil 保留由上游容量决定的并行方式。
    public let maximumConcurrentFrameCount: Int?

    public init(
        acceptedPixelFormats: Set<FramePixelFormat> = [],
        supportedDynamicRanges: Set<FrameDynamicRange> = [],
        preservesColorInformation: Bool = true,
        maximumConcurrentFrameCount: Int? = nil
    ) {
        self.maximumConcurrentFrameCount = maximumConcurrentFrameCount.map { max(1, $0) }
        self.acceptedPixelFormats = acceptedPixelFormats
        self.supportedDynamicRanges = supportedDynamicRanges
        self.preservesColorInformation = preservesColorInformation
    }

    public func accepts(_ format: FrameFormat) -> Bool {
        (acceptedPixelFormats.isEmpty || acceptedPixelFormats.contains(format.pixelFormat))
            && (supportedDynamicRanges.isEmpty || supportedDynamicRanges.contains(format.dynamicRange))
    }
}

public protocol FrameProcessorCapabilityProviding {
    var capabilities: FrameProcessorCapabilities { get }
}

public enum FrameProcessorCapabilityError: Error, Equatable {
    case unsupportedFormat(FrameFormat)
}

public final class FrameProcessingCancellation: FrameProcessingOperation, @unchecked Sendable {
    private let lock = NSLock()
    private var cancellation: (() -> Void)?

    public init(_ cancellation: @escaping () -> Void = {}) {
        self.cancellation = cancellation
    }

    public func cancel() {
        let action: (() -> Void)?
        lock.lock()
        action = cancellation
        cancellation = nil
        lock.unlock()
        action?()
    }
}

@discardableResult
public func processFrame(
    using processor: FrameProcessor,
    frame: MediaFrame,
    completion: @escaping (Result<MediaFrame, Error>) -> Void
) -> FrameProcessingOperation? {
    if let provider = processor as? FrameProcessorCapabilityProviding,
       let format = extractPixelBuffer(frame).map({ FrameFormat(pixelBuffer: $0) }) ?? frame.metadata.format,
       !provider.capabilities.accepts(format) {
        completion(.failure(FrameProcessorCapabilityError.unsupportedFormat(format)))
        return nil
    }
    let received = frame.metadata.receivedHostTimeSeconds
    let callbackLock = NSLock()
    var didComplete = false
    let once: (Result<MediaFrame, Error>) -> Void = { result in
        callbackLock.lock()
        guard !didComplete else { callbackLock.unlock(); return }
        didComplete = true
        callbackLock.unlock()
        completion(result.map { output in
            guard let received, output.metadata.receivedHostTimeSeconds != received else { return output }
            var output = output
            output.metadata.receivedHostTimeSeconds = received
            return output
        })
    }
    if let processor = processor as? CancellableFrameProcessor {
        return processor.processCancellable(frame, completion: once)
    }
    processor.process(frame, completion: once)
    return nil
}

public struct PassthroughFrameProcessor: FrameProcessor, FrameProcessorCapabilityProviding {
    public var capabilities: FrameProcessorCapabilities {
        FrameProcessorCapabilities(supportedDynamicRanges: [.standard, .hdr(.hlg), .hdr(.pq)])
    }
    public init() {}

    public func process(_ frame: MediaFrame, completion: @escaping (Result<MediaFrame, Error>) -> Void) {
        completion(.success(frame))
    }
}

public struct ClosureFrameProcessor: FrameProcessor {
    public typealias ProcessingBlock = (MediaFrame, @escaping (Result<MediaFrame, Error>) -> Void) -> Void

    private let block: ProcessingBlock

    public init(_ block: @escaping ProcessingBlock) {
        self.block = block
    }

    public func process(_ frame: MediaFrame, completion: @escaping (Result<MediaFrame, Error>) -> Void) {
        block(frame, completion)
    }
}
