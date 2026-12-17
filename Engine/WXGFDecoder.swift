//
//  WXGFDecoder.swift
//  Moect
//
//  Newer WeChat builds store full-size chat images in its own "wxgf"
//  container: a small header followed by one or more length-prefixed HEVC
//  Annex-B partitions. UIImage can't open it, so decode the largest HEVC
//  partition with VideoToolbox and hand back a UIImage.
//
//  Container layout (same on iOS and desktop):
//    [ "wxgf" ][ header length byte ... header ]
//    partition: [4-byte big-endian size][00 00 00 01 HEVC Annex-B ...] x N
//

import Foundation
import UIKit
import VideoToolbox
import CoreMedia
import CoreVideo

enum WXGFDecoder {
    static func isWXGF(_ head: Data) -> Bool {
        head.count >= 4 && head.prefix(4) == Data("wxgf".utf8)
    }

    static func decode(_ data: Data) -> UIImage? {
        let parts = partitions(data)
        guard !parts.isEmpty else { return nil }
        // Stills: one dominant partition. Alpha images: [mask, picture]; the
        // picture is the larger one. Animated stickers: first frame from the
        // largest partition is still a sensible thumbnail.
        if let best = parts.max(by: { $0.count < $1.count }), let image = decodeHEVC(best) {
            return image
        }
        if parts.count > 1 {
            let joined = parts.reduce(into: Data()) { $0.append($1) }
            return decodeHEVC(joined)
        }
        return nil
    }

    /// Splits a wxgf container into its HEVC Annex-B partitions.
    static func partitions(_ data: Data) -> [Data] {
        guard isWXGF(data), data.count > 16 else { return [] }
        let bytes = [UInt8](data)
        let headerLength = Int(bytes[4])
        guard headerLength >= 8, headerLength < bytes.count else { return [] }
        var parts: [Data] = []
        var pos = headerLength
        while pos + 4 < bytes.count {
            var idx = pos
            var found = -1
            while idx + 4 <= bytes.count {
                if bytes[idx] == 0, bytes[idx + 1] == 0, bytes[idx + 2] == 0, bytes[idx + 3] == 1 {
                    found = idx
                    break
                }
                idx += 1
            }
            guard found >= 4 else { break }
            let ls = found - 4
            let length = (Int(bytes[ls]) << 24) | (Int(bytes[ls + 1]) << 16) | (Int(bytes[ls + 2]) << 8) | Int(bytes[ls + 3])
            guard length > 0, found + length <= bytes.count else {
                pos = found + 1
                continue
            }
            parts.append(Data(bytes[found..<(found + length)]))
            pos = found + length
        }
        return parts
    }

    // MARK: - HEVC via VideoToolbox

    private static func annexBNALUnits(_ stream: Data) -> [Data] {
        let bytes = [UInt8](stream)
        var units: [Data] = []
        var currentStart: Int?
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                let startCodeStart = (i > 0 && bytes[i - 1] == 0) ? i - 1 : i
                if let cs = currentStart, startCodeStart > cs {
                    var unit = Data(bytes[cs..<startCodeStart])
                    while unit.count > 2, unit.last == 0 { unit.removeLast() }
                    if unit.count > 2 { units.append(unit) }
                }
                currentStart = i + 3
                i += 3
            } else {
                i += 1
            }
        }
        if let cs = currentStart, cs < bytes.count {
            var unit = Data(bytes[cs..<bytes.count])
            while unit.count > 2, unit.last == 0 { unit.removeLast() }
            if unit.count > 2 { units.append(unit) }
        }
        return units
    }

    private static func decodeHEVC(_ stream: Data) -> UIImage? {
        let units = annexBNALUnits(stream)
        guard !units.isEmpty else { return nil }

        var vps: Data?
        var sps: Data?
        var pps: Data?
        var avcc = Data()
        for unit in units where unit.count >= 2 {
            let nalType = (unit[unit.startIndex] >> 1) & 0x3F
            switch nalType {
            case 32: if vps == nil { vps = unit }
            case 33: if sps == nil { sps = unit }
            case 34: if pps == nil { pps = unit }
            default: break
            }
            var length = UInt32(unit.count).bigEndian
            Swift.withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(unit)
        }
        guard let vps, let sps, let pps, !avcc.isEmpty else { return nil }

        var formatDescription: CMFormatDescription?
        let made: OSStatus = vps.withUnsafeBytes { vp in
            sps.withUnsafeBytes { sp in
                pps.withUnsafeBytes { pp in
                    guard let vptr = vp.bindMemory(to: UInt8.self).baseAddress,
                          let sptr = sp.bindMemory(to: UInt8.self).baseAddress,
                          let pptr = pp.bindMemory(to: UInt8.self).baseAddress else { return OSStatus(-1) }
                    var pointers: [UnsafePointer<UInt8>] = [vptr, sptr, pptr]
                    var sizes: [Int] = [vps.count, sps.count, pps.count]
                    return pointers.withUnsafeBufferPointer { pointerBuffer in
                        sizes.withUnsafeBufferPointer { sizeBuffer in
                            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                                allocator: kCFAllocatorDefault,
                                parameterSetCount: 3,
                                parameterSetPointers: pointerBuffer.baseAddress!,
                                parameterSetSizes: sizeBuffer.baseAddress!,
                                nalUnitHeaderLength: 4,
                                extensions: nil,
                                formatDescriptionOut: &formatDescription)
                        }
                    }
                }
            }
        }
        guard made == noErr, let formatDescription else { return nil }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: [],
            blockBufferOut: &blockBuffer)
        guard blockStatus == noErr, let blockBuffer else { return nil }

        let replaceStatus: OSStatus = avcc.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard replaceStatus == noErr else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sampleSize = avcc.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer)
        guard sampleStatus == noErr, let sampleBuffer else { return nil }

        var session: VTDecompressionSession?
        let sessionStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &session)
        guard sessionStatus == noErr, let session else { return nil }
        defer { VTDecompressionSessionInvalidate(session) }

        var decoded: CVPixelBuffer?
        let decodeStatus = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sampleBuffer, flags: [], infoFlagsOut: nil) { status, _, imageBuffer, _, _ in
            if status == noErr {
                decoded = imageBuffer
            }
        }
        guard decodeStatus == noErr else { return nil }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard let decoded else { return nil }

        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(decoded, options: nil, imageOut: &cgImage)
        guard let cgImage else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
