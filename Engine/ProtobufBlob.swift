//
//  ProtobufBlob.swift
//  Moect
//
//  WeChat stores several pieces of metadata (contact remarks, chat-room
//  members, session cell data) as protobuf wire-format blobs with no schema.
//  This little reader keeps field number -> values so callers can address
//  fields like "3" or "1.1.1".
//

import Foundation

enum PBValue: Equatable {
    case varint(UInt64)
    case fixed64(UInt64)
    case bytes(Data)
    case fixed32(UInt32)
}

struct ProtobufBlob {
    private(set) var fields: [Int: [PBValue]] = [:]

    init(_ data: Data) {
        var index = data.startIndex
        let end = data.endIndex
        while index < end {
            guard let (tag, next) = ProtobufBlob.readVarint(data, index, end) else { break }
            index = next
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if field == 0 { break }
            switch wire {
            case 0:
                guard let (value, after) = ProtobufBlob.readVarint(data, index, end) else { return }
                index = after
                fields[field, default: []].append(.varint(value))
            case 1:
                guard index + 8 <= end else { return }
                var value: UInt64 = 0
                for offset in 0..<8 {
                    value |= UInt64(data[index + offset]) << UInt64(8 * offset)
                }
                index += 8
                fields[field, default: []].append(.fixed64(value))
            case 2:
                guard let (length, after) = ProtobufBlob.readVarint(data, index, end) else { return }
                let remaining = UInt64(end - after)
                guard length <= remaining else { return }
                let size = Int(length)
                let bytes = data.subdata(in: after..<(after + size))
                index = after + size
                fields[field, default: []].append(.bytes(bytes))
            case 5:
                guard index + 4 <= end else { return }
                var value: UInt32 = 0
                for offset in 0..<4 {
                    value |= UInt32(data[index + offset]) << UInt32(8 * offset)
                }
                index += 4
                fields[field, default: []].append(.fixed32(value))
            default:
                // Groups (3/4) and unknown wire types are not used by the
                // fields we read; stop instead of guessing.
                return
            }
        }
    }

    init() {}

    private static func readVarint(_ data: Data, _ start: Int, _ end: Int) -> (UInt64, Int)? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var index = start
        while index < end && shift < 64 {
            let byte = data[index]
            result |= UInt64(byte & 0x7F) << shift
            index += 1
            if byte & 0x80 == 0 {
                return (result, index)
            }
            shift += 7
        }
        return nil
    }

    var isEmpty: Bool { fields.isEmpty }

    func value(_ field: Int) -> PBValue? {
        fields[field]?.first
    }

    func values(_ field: Int) -> [PBValue] {
        fields[field] ?? []
    }

    func bytes(_ field: Int) -> Data? {
        if case .bytes(let data)? = value(field) { return data }
        return nil
    }

    func string(_ field: Int) -> String? {
        guard let data = bytes(field) else { return nil }
        let value = String(data: data, encoding: .utf8) ?? ""
        return value.isEmpty ? nil : value
    }

    func varint(_ field: Int) -> UInt64? {
        switch value(field) {
        case .varint(let value)?: return value
        case .fixed64(let value)?: return value
        case .fixed32(let value)?: return UInt64(value)
        default: return nil
        }
    }

    func int(_ field: Int) -> Int64? {
        guard let value = varint(field) else { return nil }
        return Int64(truncatingIfNeeded: value)
    }

    func nested(_ field: Int) -> ProtobufBlob? {
        guard let data = bytes(field) else { return nil }
        return ProtobufBlob(data)
    }

    func nestedValues(_ field: Int) -> [ProtobufBlob] {
        values(field).compactMap { value in
            if case .bytes(let data) = value {
                return ProtobufBlob(data)
            }
            return nil
        }
    }

    func pathValue(_ path: [Int]) -> PBValue? {
        guard let first = path.first else { return nil }
        guard path.count > 1 else { return value(first) }
        guard let child = nested(first) else { return nil }
        return child.pathValue(Array(path.dropFirst()))
    }

    func pathBytes(_ path: [Int]) -> Data? {
        if case .bytes(let data)? = pathValue(path) { return data }
        return nil
    }

    func pathString(_ path: [Int]) -> String? {
        guard let data = pathBytes(path), !data.isEmpty else { return nil }
        let value = String(data: data, encoding: .utf8) ?? ""
        return value.isEmpty ? nil : value
    }

    func pathInt(_ path: [Int]) -> Int64? {
        switch pathValue(path) {
        case .varint(let value)?: return Int64(truncatingIfNeeded: value)
        case .fixed64(let value)?: return Int64(truncatingIfNeeded: value)
        case .fixed32(let value)?: return Int64(value)
        case .bytes(let data)?:
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            return Int64(text)
        default: return nil
        }
    }

    func pathNested(_ path: [Int]) -> ProtobufBlob? {
        guard let data = pathBytes(path) else { return nil }
        return ProtobufBlob(data)
    }
}
