import CoreMedia
import Foundation

/// Turns Annex B access units (start-code separated NAL units, as RTSP delivers them)
/// into CMSampleBuffers the system hardware decoder accepts.
final class SampleBuilder {
    enum Codec { case h264, hevc }

    private let codec: Codec
    private var vps: [UInt8] = []
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var formatIsStale = true
    private var format: CMVideoFormatDescription?
    private var nals: [(off: Int, len: Int)] = []

    init(codec: Codec) {
        self.codec = codec
    }

    /// Parameter sets announced out of band (SDP), if any.
    func ingestParameterSets(_ p: UnsafePointer<UInt8>, _ n: Int) {
        _ = scan(p, n)
    }

    func makeSample(_ p: UnsafePointer<UInt8>, _ n: Int) -> (sample: CMSampleBuffer, isKey: Bool)? {
        let (total, isKey) = scan(p, n)
        if formatIsStale { rebuildFormat() }
        guard let format, total > 0, let mem = malloc(total) else { return nil }

        let out = mem.assumingMemoryBound(to: UInt8.self)
        var w = 0
        for nal in nals {
            out[w] = UInt8(truncatingIfNeeded: nal.len >> 24)
            out[w + 1] = UInt8(truncatingIfNeeded: nal.len >> 16)
            out[w + 2] = UInt8(truncatingIfNeeded: nal.len >> 8)
            out[w + 3] = UInt8(truncatingIfNeeded: nal.len)
            memcpy(out + w + 4, p + nal.off, nal.len)
            w += 4 + nal.len
        }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: mem, blockLength: total,
            blockAllocator: kCFAllocatorMalloc, customBlockSource: nil,
            offsetToData: 0, dataLength: total, flags: 0, blockBufferOut: &block) == noErr,
            let block
        else {
            free(mem)
            return nil
        }

        var sample: CMSampleBuffer?
        var size = total
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample
        else { return nil }

        // Live view: show each frame as soon as it is decoded, no clock, no queue.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return (sample, isKey)
    }

    /// Splits the buffer into NAL units, absorbs parameter sets, and leaves the
    /// units that belong in the sample in `nals`. Returns the sample's byte size.
    private func scan(_ p: UnsafePointer<UInt8>, _ n: Int) -> (total: Int, isKey: Bool) {
        nals.removeAll(keepingCapacity: true)
        var total = 0
        var isKey = false

        func add(_ start: Int, _ end: Int) {
            var end = end
            while end > start && p[end - 1] == 0 { end -= 1 }
            let len = end - start
            guard len > 0 else { return }
            switch codec {
            case .h264:
                switch p[start] & 0x1f {
                case 7: store(&sps, p + start, len); return
                case 8: store(&pps, p + start, len); return
                case 9: return  // access unit delimiter
                case 5: isKey = true
                default: break
                }
            case .hevc:
                switch (p[start] >> 1) & 0x3f {
                case 32: store(&vps, p + start, len); return
                case 33: store(&sps, p + start, len); return
                case 34: store(&pps, p + start, len); return
                case 35: return  // access unit delimiter
                case 16...21: isKey = true
                default: break
                }
            }
            nals.append((start, len))
            total += 4 + len
        }

        var i = 0
        var start = -1
        while i + 2 < n {
            if p[i + 2] > 1 {
                i += 3
            } else if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                if start >= 0 { add(start, i) }
                start = i + 3
                i += 3
            } else {
                i += 1
            }
        }
        if start >= 0 { add(start, n) }
        return (total, isKey)
    }

    private func store(_ set: inout [UInt8], _ p: UnsafePointer<UInt8>, _ len: Int) {
        if set.count == len && set.withUnsafeBufferPointer({ memcmp($0.baseAddress, p, len) == 0 }) { return }
        set = Array(UnsafeBufferPointer(start: p, count: len))
        formatIsStale = true
    }

    private func rebuildFormat() {
        let sets: [[UInt8]] = codec == .h264 ? [sps, pps] : [vps, sps, pps]
        guard !sets.contains(where: \.isEmpty) else { return }
        formatIsStale = false
        format = nil

        // Copy into one stable allocation so the pointers stay valid for the call.
        let joined = sets.flatMap { $0 }
        joined.withUnsafeBufferPointer { buf in
            var pointers: [UnsafePointer<UInt8>] = []
            var offset = 0
            for set in sets {
                pointers.append(buf.baseAddress! + offset)
                offset += set.count
            }
            let sizes = sets.map(\.count)
            switch codec {
            case .h264:
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            case .hevc:
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
            }
        }
    }
}
