//
//  Hashes.swift
//  Moect
//
//  MD5 for WeChat's table/contact hashes and CRC32 for the ZIP writer.
//

import Foundation
import CryptoKit

func md5Data(_ data: Data) -> Data {
    let digest = Insecure.MD5.hash(data: data)
    return Data(digest)
}

func md5Hex(_ data: Data) -> String {
    md5Data(data).map { String(format: "%02x", $0) }.joined()
}

func md5Hex(_ string: String) -> String {
    md5Hex(Data(string.utf8))
}

enum CRC32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                if c & 1 != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            table[i] = c
        }
        return table
    }()

    static func update(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
        table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = update(crc, byte)
        }
        return crc ^ 0xFFFFFFFF
    }
}
