import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

/// Decodes H.264 / HEVC Annex-B access units from moonlight-common-c into Metal-compatible NV12 CVPixelBuffers.
final class VideoToolboxDecoder {
    private var codec: RePadVideoCodec = .H264
    private var formatDesc: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    private var cachedVPS: Data?
    private var cachedSPS: Data?
    private var cachedPPS: Data?

    private let onFrame: (CVPixelBuffer, Double) -> Void

    init(onFrame: @escaping (CVPixelBuffer, Double) -> Void) {
        self.onFrame = onFrame
    }

    deinit {
        reset()
    }

    func configure(codec: RePadVideoCodec) {
        reset()
        self.codec = codec
    }

    func reset() {
        if let s = session {
            VTDecompressionSessionInvalidate(s)
            session = nil
        }
        formatDesc = nil
        cachedVPS = nil
        cachedSPS = nil
        cachedPPS = nil
    }

    /// Submit one Annex-B access unit. Returns `false` if an IDR refresh is needed.
    func decode(annexBData: Data, isKeyFrame: Bool) -> Bool {
        let nalus = splitAnnexBNALUs(annexBData)
        if nalus.isEmpty { return true }

        var paramSetsChanged = false
        var sliceNALUs: [Data] = []
        sliceNALUs.reserveCapacity(nalus.count)

        for nalu in nalus {
            guard let firstByte = nalu.first else { continue }
            if codec == .H264 {
                let naluType = firstByte & 0x1F
                switch naluType {
                case 7: // SPS
                    if cachedSPS != nalu {
                        cachedSPS = nalu
                        paramSetsChanged = true
                    }
                case 8: // PPS
                    if cachedPPS != nalu {
                        cachedPPS = nalu
                        paramSetsChanged = true
                    }
                case 6, 9: // SEI, AUD (skip)
                    continue
                default:
                    sliceNALUs.append(nalu)
                }
            } else {
                let naluType = (firstByte >> 1) & 0x3F
                switch naluType {
                case 32: // VPS
                    if cachedVPS != nalu {
                        cachedVPS = nalu
                        paramSetsChanged = true
                    }
                case 33: // SPS
                    if cachedSPS != nalu {
                        cachedSPS = nalu
                        paramSetsChanged = true
                    }
                case 34: // PPS
                    if cachedPPS != nalu {
                        cachedPPS = nalu
                        paramSetsChanged = true
                    }
                case 35, 39, 40: // AUD, SEI
                    continue
                default:
                    sliceNALUs.append(nalu)
                }
            }
        }

        if paramSetsChanged || session == nil {
            if !rebuildSession() {
                return !isKeyFrame ? false : true
            }
        }

        guard let session = session, let formatDesc = formatDesc, !sliceNALUs.isEmpty else {
            return session != nil
        }

        // Convert slice NALUs into 4-byte big-endian length-prefixed AVCC/HVCC buffer
        let totalBytes = sliceNALUs.reduce(0) { $0 + 4 + $1.count }
        var avcc = Data(capacity: totalBytes)
        for nalu in sliceNALUs {
            var lengthBE = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &lengthBE) { avcc.append(contentsOf: $0) }
            avcc.append(nalu)
        }

        var blockBuffer: CMBlockBuffer?
        let status1 = avcc.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            var bb: CMBlockBuffer?
            let st = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: totalBytes,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: totalBytes,
                flags: 0,
                blockBufferOut: &bb
            )
            guard st == kCMBlockBufferNoErr, let created = bb else { return st }
            let cp = CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: created,
                offsetIntoDestination: 0,
                dataLength: totalBytes
            )
            blockBuffer = created
            return cp
        }
        guard status1 == kCMBlockBufferNoErr, let blockBuffer else { return true }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = totalBytes
        let status2 = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status2 == noErr, let sampleBuffer else { return true }

        // Mark sample buffer for immediate low-latency display (no reordering delay)
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        var flagsOut = VTDecodeInfoFlags()
        let decodeStart = CACurrentMediaTime()
        // Empty flags = zero temporal buffering / immediate decode for lowest possible latency
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: &flagsOut
        ) { [weak self] status, _, imageBuffer, _, _ in
            guard status == noErr, let pixelBuffer = imageBuffer else { return }
            let decodeMs = (CACurrentMediaTime() - decodeStart) * 1000.0
            self?.onFrame(pixelBuffer, decodeMs)
        }

        if decodeStatus == kVTInvalidSessionErr || decodeStatus == kVTVideoDecoderMalfunctionErr {
            reset()
            return false // Request fresh IDR
        }
        return true
    }

    private func rebuildSession() -> Bool {
        var newDesc: CMVideoFormatDescription?
        let status: OSStatus

        if codec == .H264 {
            guard let sps = cachedSPS, let pps = cachedPPS else { return false }
            status = sps.withUnsafeBytes { spsBuf in
                pps.withUnsafeBytes { ppsBuf in
                    let ptrs = [
                        spsBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                        ppsBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    ]
                    let sizes = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: ptrs,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &newDesc
                    )
                }
            }
        } else {
            guard let vps = cachedVPS, let sps = cachedSPS, let pps = cachedPPS else { return false }
            status = vps.withUnsafeBytes { vpsBuf in
                sps.withUnsafeBytes { spsBuf in
                    pps.withUnsafeBytes { ppsBuf in
                        let ptrs = [
                            vpsBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            spsBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            ppsBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                        ]
                        let sizes = [vps.count, sps.count, pps.count]
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: ptrs,
                            parameterSetSizes: sizes,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &newDesc
                        )
                    }
                }
            }
        }

        guard status == noErr, let desc = newDesc else { return false }

        if let existing = session {
            if VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: desc) {
                formatDesc = desc
                return true
            }
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }

        let dstAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var decoderSpec: [String: Any] = [:]
        if #available(iOS 17.0, *) {
            decoderSpec[kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String] = true
        }
        var newSession: VTDecompressionSession?
        let sStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: decoderSpec.isEmpty ? nil : (decoderSpec as CFDictionary),
            imageBufferAttributes: dstAttrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        guard sStatus == noErr, let created = newSession else { return false }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_MaximizePowerEfficiency, value: kCFBooleanFalse)

        formatDesc = desc
        session = created
        return true
    }

    private func splitAnnexBNALUs(_ data: Data) -> [Data] {
        var result: [Data] = []
        let count = data.count
        guard count >= 4 else { return result }

        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            var naluStart = -1

            while i < count {
                var startCodeLen = 0
                if i + 3 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    startCodeLen = 4
                } else if i + 2 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                    startCodeLen = 3
                }

                if startCodeLen > 0 {
                    if naluStart >= 0 && i > naluStart {
                        result.append(Data(bytes: raw.baseAddress!.advanced(by: naluStart), count: i - naluStart))
                    }
                    i += startCodeLen
                    naluStart = i
                } else {
                    i += 1
                }
            }

            if naluStart >= 0 && count > naluStart {
                result.append(Data(bytes: raw.baseAddress!.advanced(by: naluStart), count: count - naluStart))
            }
        }
        return result
    }
}
