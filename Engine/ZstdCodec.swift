//
//  ZstdCodec.swift
//  Moect
//
//  Thin Swift layer over the bundled zstd decoder (decoder-only amalgamation
//  from facebook/zstd v1.5.7, BSD/GPLv2). Supports frames compressed with a
//  trained dictionary, which is how WCDB stores long messages and XML.
//

import Foundation

enum ZstdCodec {
    static func isZstd(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(4))
        return bytes == [0x28, 0xB5, 0x2F, 0xFD]
    }

    /// Decompresses zstd frame(s). Returns nil on any error.
    static func decompress(_ data: Data, dictionary: Data? = nil) -> Data? {
        guard !data.isEmpty else { return nil }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let status: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            if let dictionary, !dictionary.isEmpty {
                return dictionary.withUnsafeBytes { draw -> Int32 in
                    let dptr = draw.bindMemory(to: UInt8.self).baseAddress
                    return MoectZstdDecompress(src, data.count, dptr, dictionary.count, &outPtr, &outLen)
                }
            }
            return MoectZstdDecompress(src, data.count, nil, 0, &outPtr, &outLen)
        }
        guard status == 0, let outPtr, outLen > 0 else { return nil }
        defer { free(outPtr) }
        return Data(bytes: outPtr, count: outLen)
    }

    /// Dictionary id from a zstd frame header, or nil when the frame uses none.
    static func dictionaryID(in data: Data) -> UInt32? {
        guard data.count >= 6, isZstd(data) else { return nil }
        let bytes = [UInt8](data.prefix(18))
        let descriptor = bytes[4]
        let singleSegment = (descriptor & 0x20) != 0
        var offset = 5
        if !singleSegment { offset += 1 } // Window_Descriptor
        let dictFlag = descriptor & 0x03
        let dictSize = [0, 1, 2, 4][Int(dictFlag)]
        guard dictSize > 0, offset + dictSize <= bytes.count else { return nil }
        var id: UInt32 = 0
        for i in 0..<dictSize {
            id |= UInt32(bytes[offset + i]) << (8 * UInt32(i))
        }
        return id
    }

    /// AES-256-CBC decrypt with PKCS#7 padding (CommonCrypto underneath).
    static func aesDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == 32, iv.count == 16, !data.isEmpty else { return nil }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let status: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return key.withUnsafeBytes { kraw in
                iv.withUnsafeBytes { iraw in
                    MoectAES256CBCDecrypt(src, data.count,
                                          kraw.bindMemory(to: UInt8.self).baseAddress,
                                          iraw.bindMemory(to: UInt8.self).baseAddress,
                                          &outPtr, &outLen)
                }
            }
        }
        guard status == 0, let outPtr, outLen > 0 else { return nil }
        defer { free(outPtr) }
        return Data(bytes: outPtr, count: outLen)
    }
}
