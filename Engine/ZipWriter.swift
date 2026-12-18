//
//  ZipWriter.swift
//  Moect
//
//  Store-only ZIP writer (method 0). Files are streamed in 1 MB chunks so
//  large videos don't have to fit in memory. UTF-8 names (flag 0x0800).
//

import Foundation

enum ZipError: LocalizedError {
    case cannotCreate(String)
    case tooLarge(String)
    case tooManyEntries
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotCreate(let name): return "无法创建压缩包：\(name)"
        case .tooLarge(let name): return "文件超过 4GB，无法写入 ZIP：\(name)"
        case .tooManyEntries: return "文件数量超过 ZIP 上限。"
        case .readFailed(let name): return "读取文件失败：\(name)"
        }
    }
}

final class ZipWriter {
    private struct Entry {
        let nameData: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    private let handle: FileHandle
    private let url: URL
    private var offset: UInt64 = 0
    private var entries: [Entry] = []
    private var finished = false

    init(url: URL) throws {
        self.url = url
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            try? manager.removeItem(at: url)
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard manager.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            throw ZipError.cannotCreate(url.lastPathComponent)
        }
        self.handle = handle
    }

    deinit {
        try? handle.close()
    }

    func addData(_ data: Data, name: String) throws {
        guard data.count <= Int(UInt32.max) else { throw ZipError.tooLarge(name) }
        let (time, date) = dosDateTime(Date())
        let crc = CRC32.checksum(data)
        let nameData = Data(name.utf8)
        let startOffset = offset
        try writeLocalHeader(nameData: nameData, crc: crc, size: UInt32(data.count), time: time, date: date)
        try write(data)
        entries.append(Entry(nameData: nameData, crc: crc, size: UInt32(data.count),
                             offset: UInt32(truncatingIfNeeded: startOffset),
                             dosTime: time, dosDate: date))
    }

    func addFile(at path: String, name: String) throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        guard size <= UInt64(UInt32.max) else { throw ZipError.tooLarge(name) }
        guard let reader = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
            throw ZipError.readFailed(name)
        }
        defer { try? reader.close() }

        let chunkSize = 4 << 20
        var crc: UInt32 = 0xFFFFFFFF
        while true {
            let chunk = try? reader.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            crc = chunk.withUnsafeBytes { raw in
                MoectCRC32(crc, raw.bindMemory(to: UInt8.self).baseAddress, chunk.count)
            }
        }
        crc ^= 0xFFFFFFFF
        try? reader.seek(toOffset: 0)

        let (time, date) = dosDateTime((attributes?[.modificationDate] as? Date) ?? Date())
        let nameData = Data(name.utf8)
        let startOffset = offset
        try writeLocalHeader(nameData: nameData, crc: crc, size: UInt32(size), time: time, date: date)
        while true {
            let chunk = try? reader.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            try write(chunk)
        }
        entries.append(Entry(nameData: nameData, crc: crc, size: UInt32(size),
                             offset: UInt32(truncatingIfNeeded: startOffset),
                             dosTime: time, dosDate: date))
    }

    func finish() throws {
        guard !finished else { return }
        finished = true
        if entries.count > 0xFFFF { throw ZipError.tooManyEntries }
        let centralStart = offset
        for entry in entries {
            var data = Data()
            data.appendLE(UInt32(0x02014b50))
            data.appendLE(UInt16(20))
            data.appendLE(UInt16(20))
            data.appendLE(UInt16(0x0800))
            data.appendLE(UInt16(0))
            data.appendLE(entry.dosTime)
            data.appendLE(entry.dosDate)
            data.appendLE(entry.crc)
            data.appendLE(entry.size)
            data.appendLE(entry.size)
            data.appendLE(UInt16(entry.nameData.count))
            data.appendLE(UInt16(0))
            data.appendLE(UInt16(0))
            data.appendLE(UInt16(0))
            data.appendLE(UInt16(0))
            data.appendLE(UInt32(0))
            data.appendLE(entry.offset)
            data.append(entry.nameData)
            try write(data)
        }
        let centralSize = offset - centralStart
        var end = Data()
        end.appendLE(UInt32(0x06054b50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(truncatingIfNeeded: centralSize))
        end.appendLE(UInt32(truncatingIfNeeded: centralStart))
        end.appendLE(UInt16(0))
        try write(end)
        try handle.close()
    }

    private func writeLocalHeader(nameData: Data, crc: UInt32, size: UInt32, time: UInt16, date: UInt16) throws {
        var header = Data()
        header.appendLE(UInt32(0x04034b50))
        header.appendLE(UInt16(20))
        header.appendLE(UInt16(0x0800))
        header.appendLE(UInt16(0))
        header.appendLE(time)
        header.appendLE(date)
        header.appendLE(crc)
        header.appendLE(size)
        header.appendLE(size)
        header.appendLE(UInt16(nameData.count))
        header.appendLE(UInt16(0))
        header.append(nameData)
        try write(header)
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, components.year ?? 1980)
        let month = max(1, components.month ?? 1)
        let day = max(1, components.day ?? 1)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0
        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
