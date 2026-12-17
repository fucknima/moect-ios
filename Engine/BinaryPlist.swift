//
//  BinaryPlist.swift
//  Moect
//
//  Small binary plist ("bplist00") reader. We need it for WeChat's
//  mmsetting.archive, a keyed-archive plist whose UID references must stay
//  distinguishable from ordinary numbers. XML plists fall through to
//  PropertyListSerialization.
//

import Foundation

struct BplistUID: Hashable {
    let index: Int
}

enum BinaryPlist {
    static func parse(_ data: Data) -> Any? {
        let bytes = [UInt8](data)
        guard bytes.count >= 40 else { return nil }
        let magic = Array("bplist00".utf8)
        guard Array(bytes[0..<8]) == magic else {
            return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        }

        let trailerStart = bytes.count - 32
        let offsetIntSize = Int(bytes[trailerStart + 6])
        let objectRefSize = Int(bytes[trailerStart + 7])
        let numObjects = readUInt(bytes, trailerStart + 8, 8)
        let topObject = readUInt(bytes, trailerStart + 16, 8)
        let offsetTableOffset = readUInt(bytes, trailerStart + 24, 8)

        guard offsetIntSize > 0, offsetIntSize <= 8,
              objectRefSize > 0, objectRefSize <= 8,
              numObjects > 0, numObjects <= 1_000_000,
              offsetTableOffset < UInt64(bytes.count),
              offsetTableOffset + numObjects * UInt64(offsetIntSize) <= UInt64(bytes.count),
              topObject < numObjects else {
            return nil
        }

        var offsets: [Int] = []
        offsets.reserveCapacity(Int(numObjects))
        for index in 0..<Int(numObjects) {
            let position = Int(offsetTableOffset) + index * offsetIntSize
            offsets.append(Int(readUInt(bytes, position, offsetIntSize)))
        }

        var decoder = Decoder(bytes: bytes, offsets: offsets, objectRefSize: objectRefSize, budget: 250_000)
        return decoder.object(Int(topObject), depth: 0)
    }

    fileprivate static func readUInt(_ bytes: [UInt8], _ position: Int, _ size: Int) -> UInt64 {
        guard size > 0, position >= 0, position + size <= bytes.count else { return 0 }
        var value: UInt64 = 0
        for offset in 0..<min(size, 8) {
            value = (value << 8) | UInt64(bytes[position + offset])
        }
        return value
    }

    fileprivate struct Decoder {
        let bytes: [UInt8]
        let offsets: [Int]
        let objectRefSize: Int
        var budget: Int

        mutating func object(_ index: Int, depth: Int) -> Any? {
            guard index >= 0, index < offsets.count, depth < 64, budget > 0 else { return nil }
            budget -= 1
            let position = offsets[index]
            guard position >= 0, position < bytes.count else { return nil }
            let marker = bytes[position]
            let type = marker >> 4
            let info = Int(marker & 0x0F)

            switch type {
            case 0x0:
                if marker == 0x08 { return false }
                if marker == 0x09 { return true }
                return NSNull()
            case 0x1:
                let size = 1 << info
                guard size <= 16, position + 1 + size <= bytes.count else { return nil }
                if size == 8 {
                    let raw = BinaryPlist.readUInt(bytes, position + 1, 8)
                    return Int64(bitPattern: raw)
                }
                return Int64(BinaryPlist.readUInt(bytes, position + 1, size))
            case 0x2:
                let size = 1 << info
                guard position + 1 + size <= bytes.count else { return nil }
                if size == 4 {
                    let raw = UInt32(BinaryPlist.readUInt(bytes, position + 1, 4))
                    return Double(Float(bitPattern: raw))
                }
                if size == 8 {
                    let raw = BinaryPlist.readUInt(bytes, position + 1, 8)
                    return Double(bitPattern: raw)
                }
                return nil
            case 0x3:
                guard position + 9 <= bytes.count else { return nil }
                let raw = BinaryPlist.readUInt(bytes, position + 1, 8)
                let seconds = Double(bitPattern: raw)
                return Date(timeIntervalSinceReferenceDate: seconds)
            case 0x4:
                guard let (length, start) = BinaryPlist.length(info, bytes, position) else { return nil }
                guard length >= 0, start + length <= bytes.count else { return nil }
                return Data(bytes[start..<(start + length)])
            case 0x5:
                guard let (length, start) = BinaryPlist.length(info, bytes, position) else { return nil }
                guard length >= 0, start + length <= bytes.count else { return nil }
                return String(bytes: bytes[start..<(start + length)], encoding: .isoLatin1)
            case 0x6:
                guard let (length, start) = BinaryPlist.length(info, bytes, position) else { return nil }
                guard length >= 0, start + length * 2 <= bytes.count else { return nil }
                var units: [UInt16] = []
                units.reserveCapacity(length)
                for offset in 0..<length {
                    let value = (UInt16(bytes[start + offset * 2]) << 8) | UInt16(bytes[start + offset * 2 + 1])
                    units.append(value)
                }
                return String(utf16CodeUnits: units, count: units.count)
            case 0x8:
                let size = info + 1
                guard position + 1 + size <= bytes.count else { return nil }
                let value = BinaryPlist.readUInt(bytes, position + 1, size)
                return BplistUID(index: Int(value))
            case 0xA, 0xC:
                return array(info, bytes, position, depth: depth)
            case 0xD:
                return dictionary(info, bytes, position, depth: depth)
            default:
                return nil
            }
        }

        private mutating func array(_ info: Int, _ bytes: [UInt8], _ position: Int, depth: Int) -> [Any]? {
            let count: Int
            let start: Int
            if info == 0x0F {
                guard position + 1 < bytes.count, bytes[position + 1] >> 4 == 1 else { return nil }
                let size = 1 << Int(bytes[position + 1] & 0x0F)
                guard size <= 8, position + 2 + size <= bytes.count else { return nil }
                count = Int(BinaryPlist.readUInt(bytes, position + 2, size))
                start = position + 2 + size
            } else {
                count = info
                start = position + 1
            }
            guard count >= 0, count <= 500_000, start + count * objectRefSize <= bytes.count else { return nil }
            var result: [Any] = []
            result.reserveCapacity(count)
            for offset in 0..<count {
                let reference = Int(BinaryPlist.readUInt(bytes, start + offset * objectRefSize, objectRefSize))
                if let value = object(reference, depth: depth + 1) {
                    result.append(value)
                } else {
                    result.append(NSNull())
                }
            }
            return result
        }

        private mutating func dictionary(_ info: Int, _ bytes: [UInt8], _ position: Int, depth: Int) -> [String: Any]? {
            let count: Int
            let start: Int
            if info == 0x0F {
                guard position + 1 < bytes.count, bytes[position + 1] >> 4 == 1 else { return nil }
                let size = 1 << Int(bytes[position + 1] & 0x0F)
                guard size <= 8, position + 2 + size <= bytes.count else { return nil }
                count = Int(BinaryPlist.readUInt(bytes, position + 2, size))
                start = position + 2 + size
            } else {
                count = info
                start = position + 1
            }
            let refs = count * objectRefSize
            guard count >= 0, count <= 250_000, start + refs * 2 <= bytes.count else { return nil }
            var result: [String: Any] = [:]
            for offset in 0..<count {
                let keyRef = Int(BinaryPlist.readUInt(bytes, start + offset * objectRefSize, objectRefSize))
                let valueRef = Int(BinaryPlist.readUInt(bytes, start + refs + offset * objectRefSize, objectRefSize))
                let key = object(keyRef, depth: depth + 1)
                let value = object(valueRef, depth: depth + 1) ?? NSNull()
                let keyString: String
                if let string = key as? String {
                    keyString = string
                } else if let number = key as? Int64 {
                    keyString = String(number)
                } else {
                    continue
                }
                result[keyString] = value
            }
            return result
        }
    }

    private static func length(_ info: Int, _ bytes: [UInt8], _ position: Int) -> (Int, Int)? {
        if info < 0x0F {
            return (info, position + 1)
        }
        guard position + 1 < bytes.count else { return nil }
        let marker = bytes[position + 1]
        guard marker >> 4 == 1 else { return nil }
        let size = 1 << Int(marker & 0x0F)
        guard size <= 8, position + 2 + size <= bytes.count else { return nil }
        let value = readUInt(bytes, position + 2, size)
        guard value <= 100_000_000 else { return nil }
        return (Int(value), position + 2 + size)
    }
}
