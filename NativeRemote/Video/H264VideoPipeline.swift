import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics

/// Decodes the stream's Annex-B access units with a hardware-required
/// VideoToolbox session and enqueues each decoded CVPixelBuffer as a
/// display-immediately CMSampleBuffer on an AVSampleBufferDisplayLayer.
///
/// Changes to parameters, waiting-for-IDR state and the decoder live in
/// `queue`. The display layer and its backpressure state are touched only on
/// the main queue. Decoded pictures are dropped (not queued) when the display
/// layer is not ready, so latency does not grow under load; the decoder keeps
/// its reference chain and the next decoded picture can still be displayed.
/// Input backpressure keeps at most one waiting access unit and one active
/// decode worker. If decoding falls behind, queued/waiting delta frames are
/// dropped and decoding resumes on the next keyframe (so no broken reference
/// chain is fed to VideoToolbox and no closure backlog can build up).
final class H264VideoPipeline {
    let displayLayer: AVSampleBufferDisplayLayer

    /// Called on the main queue with the dimensions parsed from SPS.
    var onFormat: ((CGSize) -> Void)?
    /// Called on the main queue after the first picture of a stream generation
    /// has been accepted by the display layer.
    var onFirstFrame: (() -> Void)?
    /// Called on the main queue for non-recoverable decode/display failures.
    var onFatalError: ((String) -> Void)?

    private let queue = DispatchQueue(
        label: "com.dsh.phonecontrol.native.video-pipeline",
        qos: .userInitiated
    )

    private struct PendingAccessUnit {
        let accessUnit: Data
        let isKeyframe: Bool
        let generation: UInt64
    }

    /// Shared by URLSession's callback queue (`submit`), the pipeline worker
    /// (`drainAccessUnits`) and reset. Never hold this lock while decoding.
    private let inputStateLock = NSLock()
    private var pendingAccessUnit: PendingAccessUnit?
    private var workerBusy = false
    private var dropUntilKeyframe = false
    private var accessUnitGeneration: UInt64 = 0

    // State owned by `queue`.
    private var decoderSession: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private var frameIndex: Int64 = 0
    private var waitingForSync = true
    private var reportedFatal = false

    // State owned by the main queue.
    private var displayHasImage = false
    private var displayReportedFailure = false
    private var pendingDisplaySample: CMSampleBuffer?
    private var displayDrainScheduled = false

    init() {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.masksToBounds = true
        // Default is true on iOS, but set it explicitly for clarity.
        layer.preventsDisplaySleepDuringVideoPlayback = true
        self.displayLayer = layer
    }

    deinit {
        if let session = decoderSession {
            VTDecompressionSessionInvalidate(session)
        }
    }

    /// Drops all decoder/format state and clears the display layer. New frames
    /// are ignored until a keyframe carrying (or following) SPS/PPS arrives.
    /// Call before starting a new HTTP stream generation.
    func reset() {
        inputStateLock.lock()
        accessUnitGeneration &+= 1
        pendingAccessUnit = nil
        dropUntilKeyframe = false
        workerBusy = false
        // Enqueue while still holding the lock, before a new-generation submit
        // can enqueue its worker: decoder/format teardown always runs first.
        queue.async { [weak self] in
            self?.resetOnQueue()
        }
        inputStateLock.unlock()
    }

    /// Runs on the pipeline queue after all older queued work. Shared input
    /// state was already cleared immediately in `reset()`.
    private func resetOnQueue() {
        invalidateDecoderLocked()
        formatDescription = nil
        sps = nil
        pps = nil
        frameIndex = 0
        waitingForSync = true
        reportedFatal = false

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let layer = self.displayLayer
            layer.flush()
            layer.flushAndRemoveImage()
            self.displayHasImage = false
            self.displayReportedFailure = false
            self.pendingDisplaySample = nil
        }
    }

    /// Submits one Annex-B access unit. Safe to call from any thread; only
    /// small state under `inputStateLock` is touched here, never decoding.
    ///
    /// At most one access unit waits while one worker decodes. If a third
    /// frame arrives while a waiting frame already exists, we are behind:
    /// discard the waiting frame and the incoming delta, set
    /// `dropUntilKeyframe`, and resume only on the next IDR keyframe. A
    /// keyframe arriving while overloaded replaces the waiting slot.
    func submit(accessUnit: Data, isKeyframe: Bool) {
        var shouldStartWorker = false
        var workerGeneration: UInt64 = 0

        inputStateLock.lock()
        let generation = accessUnitGeneration
        if workerBusy {
            if pendingAccessUnit != nil {
                // Two buffered/active frames already in front of this one:
                // drop the waiting frame and this delta, then skip to the
                // next keyframe so the decoder reference chain stays valid.
                if isKeyframe {
                    pendingAccessUnit = PendingAccessUnit(
                        accessUnit: accessUnit,
                        isKeyframe: true,
                        generation: generation
                    )
                    dropUntilKeyframe = false
                } else {
                    pendingAccessUnit = nil
                    dropUntilKeyframe = true
                }
            } else if dropUntilKeyframe {
                if isKeyframe {
                    pendingAccessUnit = PendingAccessUnit(
                        accessUnit: accessUnit,
                        isKeyframe: true,
                        generation: generation
                    )
                    dropUntilKeyframe = false
                }
            } else {
                // Worker has one frame in flight and the slot is empty: keep
                // exactly one newer frame waiting. This is normal buffering.
                pendingAccessUnit = PendingAccessUnit(
                    accessUnit: accessUnit,
                    isKeyframe: isKeyframe,
                    generation: generation
                )
            }
        } else if dropUntilKeyframe {
            if isKeyframe {
                dropUntilKeyframe = false
                pendingAccessUnit = PendingAccessUnit(
                    accessUnit: accessUnit,
                    isKeyframe: true,
                    generation: generation
                )
                workerBusy = true
                shouldStartWorker = true
                workerGeneration = generation
            }
        } else {
            pendingAccessUnit = PendingAccessUnit(
                accessUnit: accessUnit,
                isKeyframe: isKeyframe,
                generation: generation
            )
            workerBusy = true
            shouldStartWorker = true
            workerGeneration = generation
        }
        inputStateLock.unlock()

        if shouldStartWorker {
            queue.async { [weak self] in
                self?.drainAccessUnits(for: workerGeneration)
            }
        }
    }

    /// Single pipeline-queue worker. Drains the one waiting slot, decodes it
    /// synchronously, then checks the slot again. A reset changes the
    /// generation; any old worker exits without touching the new generation's
    /// `workerBusy` flag or pending frame.
    private func drainAccessUnits(for generation: UInt64) {
        while true {
            var next: PendingAccessUnit?

            inputStateLock.lock()
            if generation != accessUnitGeneration {
                inputStateLock.unlock()
                return
            }
            if let queued = pendingAccessUnit, queued.generation == generation {
                next = queued
                pendingAccessUnit = nil
            } else {
                // No more work for this generation. Setting busy=false under
                // the same lock as submit prevents a lost wake-up/race.
                workerBusy = false
                inputStateLock.unlock()
                return
            }
            inputStateLock.unlock()

            if let next = next {
                autoreleasepool {
                    self.decodeLocked(
                        accessUnit: next.accessUnit,
                        isKeyframe: next.isKeyframe
                    )
                }
            }
        }
    }

    // MARK: - Decoder queue

    private func decodeLocked(accessUnit: Data, isKeyframe: Bool) {
        guard !reportedFatal else { return }

        let nalUnits = AnnexBParser.nalUnits(in: accessUnit)
        guard !nalUnits.isEmpty else { return }

        var newSPS: Data?
        var newPPS: Data?
        for nal in nalUnits {
            switch nal.type {
            case 7: newSPS = nal.data
            case 8: newPPS = nal.data
            default: break
            }
        }

        let containsIDR = nalUnits.contains { $0.type == 5 }
        let containsVCL = containsIDR || nalUnits.contains { $0.type == 1 }
        guard containsVCL else { return }

        var parametersChanged = false
        if let newSPS = newSPS, newSPS != sps {
            sps = newSPS
            parametersChanged = true
        }
        if let newPPS = newPPS, newPPS != pps {
            pps = newPPS
            parametersChanged = true
        }

        // Do not signal a new format on a delta frame: invalidate the decoder,
        // keep the new parameter sets, then resume on the following IDR.
        if parametersChanged, !containsIDR {
            if formatDescription != nil || decoderSession != nil {
                invalidateDecoderLocked()
                waitingForSync = true
            }
            return
        }
        if waitingForSync, !containsIDR { return }

        if formatDescription == nil || parametersChanged {
            guard let currentSPS = sps,
                  let currentPPS = pps,
                  let newFormat = makeFormatDescription(sps: currentSPS, pps: currentPPS)
            else {
                failFatalLocked("无法从 SPS/PPS 创建 H.264 解码格式。")
                return
            }

            invalidateDecoderLocked()
            formatDescription = newFormat
            waitingForSync = true

            let dimensions = CMVideoFormatDescriptionGetDimensions(newFormat)
            if dimensions.width > 0, dimensions.height > 0 {
                let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
                DispatchQueue.main.async { [weak self] in
                    self?.onFormat?(size)
                }
            }
            // Old queued compressed input/display pictures belong to the old
            // format. Keep the current still image for now; flush queued
            // pictures without blanking the view.
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.displayLayer.flush()
                self.displayHasImage = false
                self.pendingDisplaySample = nil
            }
        }

        if decoderSession == nil {
            guard let format = formatDescription,
                  let session = makeDecoderLocked(format: format)
            else {
                failFatalLocked(
                    "无法创建 VideoToolbox 硬件 H.264 解码会话。该 SPS/level 可能不被 A10 支持，或解码资源不足。"
                )
                return
            }
            decoderSession = session
            waitingForSync = true
        }

        if waitingForSync {
            guard containsIDR else { return }
            waitingForSync = false
        }

        guard let format = formatDescription, let session = decoderSession else { return }

        // Pack VCL NAL units (IDR / non-IDR slices, in stream order) into one
        // AVCC sample with a four-byte big-endian length before each NAL.
        // SPS/PPS are represented by the format description; AUD/SEI/filler
        // are not needed by the decoder and are deliberately omitted.
        var avcc = Data()
        for nal in nalUnits where nal.type == 5 || nal.type == 1 {
            var length = UInt32(nal.data.count).bigEndian
            avcc.append(Data(bytes: &length, count: MemoryLayout<UInt32>.size))
            avcc.append(nal.data)
        }
        guard !avcc.isEmpty else { return }

        frameIndex &+= 1
        let presentationTime = CMTime(value: frameIndex, timescale: 60)
        guard let sampleBuffer = makeInputSampleBuffer(
            avcc: avcc,
            format: format,
            presentationTime: presentationTime,
            isSync: containsIDR
        ) else {
            failFatalLocked("无法创建 H.264 输入样本缓冲区。")
            return
        }

        // No asynchronous-decompression flag: the hardware decoder completes
        // in order and invokes the output callback on this same serial queue.
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: VTDecodeFrameFlags(rawValue: 0),
            frameRefcon: nil,
            infoFlagsOut: nil
        )
        if status != noErr {
            failFatalLocked("VideoToolbox 解码调用失败（OSStatus \(status)）。")
        }
    }

    private func failFatalLocked(_ message: String) {
        guard !reportedFatal else { return }
        reportedFatal = true
        waitingForSync = true
        DispatchQueue.main.async { [weak self] in
            self?.onFatalError?(message)
        }
    }

    private func invalidateDecoderLocked() {
        if let session = decoderSession {
            VTDecompressionSessionInvalidate(session)
        }
        decoderSession = nil
    }

    // MARK: - VideoToolbox callback

    private func decoderOutput(
        status: OSStatus,
        infoFlags: VTDecodeInfoFlags,
        imageBuffer: CVImageBuffer?,
        presentationTimeStamp: CMTime
    ) {
        guard status == noErr else {
            queue.async { [weak self] in
                self?.failFatalLocked("VideoToolbox 硬件解码失败（OSStatus \(status)）。")
            }
            return
        }
        guard let imageBuffer = imageBuffer else { return }

        guard let displaySample = makeDisplaySampleBuffer(
            imageBuffer: imageBuffer,
            presentationTimeStamp: presentationTimeStamp
        ) else { return }
        enqueueDisplaySample(displaySample)
    }

    private func enqueueDisplaySample(_ sampleBuffer: CMSampleBuffer) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.displayReportedFailure else { return }
            // Keep only the newest not-yet-presented picture. If the main
            // thread is briefly busy, the next turn of the run loop presents
            // the newest image instead of draining a backlog of stale ones.
            self.pendingDisplaySample = sampleBuffer
            guard !self.displayDrainScheduled else { return }
            self.displayDrainScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.displayDrainScheduled = false
                self.drainPendingDisplaySample()
            }
        }
    }

    private func drainPendingDisplaySample() {
        guard !displayReportedFailure, let sampleBuffer = pendingDisplaySample else { return }
        pendingDisplaySample = nil

        let layer = displayLayer
        if case .failed = layer.status {
            reportDisplayFailure()
            return
        }
        // Enqueuing while not ready is documented as safe but should not be
        // done without bound. Allow exactly the first picture after a reset /
        // format change to kick-start the layer, then drop newer decoded
        // pictures until the layer reports ready again. The explicit VT
        // session's reference chain is unaffected by dropping already-decoded
        // output pictures, so later pictures remain decodable.
        guard layer.isReadyForMoreMediaData || !displayHasImage else {
            return
        }

        layer.enqueue(sampleBuffer)
        if case .failed = layer.status {
            reportDisplayFailure()
            return
        }
        if !displayHasImage {
            displayHasImage = true
            onFirstFrame?()
        }
    }

    private func reportDisplayFailure() {
        guard !displayReportedFailure else { return }
        displayReportedFailure = true
        displayHasImage = false
        pendingDisplaySample = nil
        displayLayer.flush()
        let reason = displayLayer.error?.localizedDescription ?? "未知错误"
        onFatalError?("视频显示层错误：\(reason)")
    }

    // MARK: - Sample buffer construction

    private func makeFormatDescription(sps: Data, pps: Data) -> CMFormatDescription? {
        var description: CMFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsBytes -> OSStatus in
            guard let spsBase = spsBytes.bindMemory(to: UInt8.self).baseAddress else {
                return -1
            }
            return pps.withUnsafeBytes { ppsBytes -> OSStatus in
                guard let ppsBase = ppsBytes.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                var pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                var sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &pointers,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: Int32(4),
                    formatDescriptionOut: &description
                )
            }
        }
        guard status == noErr else { return nil }
        return description
    }

    private func makeDecoderLocked(format: CMFormatDescription) -> VTDecompressionSession? {
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refCon, _, status, infoFlags, imageBuffer, presentationTimeStamp, _ in
                guard let refCon = refCon else { return }
                let pipeline = Unmanaged<H264VideoPipeline>
                    .fromOpaque(refCon)
                    .takeUnretainedValue()
                pipeline.decoderOutput(
                    status: status,
                    infoFlags: infoFlags,
                    imageBuffer: imageBuffer,
                    presentationTimeStamp: presentationTimeStamp
                )
            },
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        // Require gives us the A10 hardware decoder. This intentionally fails
        // rather than silently falling back to software if none is available.
        let decoderSpecification: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true
        ]
        let ioSurfaceProperties: [String: Any] = [:]
        let pixelBufferAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: ioSurfaceProperties,
            kCVPixelBufferMetalCompatibilityKey: true
        ]

        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: decoderSpecification as CFDictionary,
            imageBufferAttributes: pixelBufferAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &session
        )
        guard status == noErr else { return nil }
        return session
    }

    private func makeInputSampleBuffer(
        avcc: Data,
        format: CMFormatDescription,
        presentationTime: CMTime,
        isSync: Bool
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let blockBuffer = blockBuffer else { return nil }

        status = avcc.withUnsafeBytes { bytes -> OSStatus in
            guard let baseAddress = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
        }
        guard status == noErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = avcc.count
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer = sampleBuffer else { return nil }

        if !isSync {
            setBooleanSampleAttachment(kCMSampleAttachmentKey_NotSync, on: sampleBuffer)
        }
        return sampleBuffer
    }

    private func makeDisplaySampleBuffer(
        imageBuffer: CVImageBuffer,
        presentationTimeStamp: CMTime
    ) -> CMSampleBuffer? {
        var imageFormat: CMVideoFormatDescription?
        var status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: imageBuffer,
            formatDescriptionOut: &imageFormat
        )
        guard status == noErr, let imageFormat = imageFormat else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: imageBuffer,
            formatDescription: imageFormat,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer = sampleBuffer else { return nil }

        // This is the compressed-sample attachment key recognized by
        // AVSampleBufferDisplayLayer. With it the picture is shown as soon as
        // it is decodable instead of being scheduled from the timebase/PTS.
        setBooleanSampleAttachment(kCMSampleAttachmentKey_DisplayImmediately, on: sampleBuffer)
        return sampleBuffer
    }

    /// Sets a sample attachment whose value is `kCFBooleanTrue`. Keeping the
    /// constant inline avoids depending on how an SDK imports the CFBoolean
    /// IUO when passed through a Swift helper parameter.
    private func setBooleanSampleAttachment(_ key: CFString, on sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: true
        ), CFArrayGetCount(attachments) > 0 else { return }

        let dictionary = unsafeBitCast(
            CFArrayGetValueAtIndex(attachments, 0),
            to: CFMutableDictionary.self
        )
        CFDictionarySetValue(
            dictionary,
            Unmanaged.passUnretained(key).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
        )
    }
}
