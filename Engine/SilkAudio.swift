//
//  SilkAudio.swift
//  Moect
//
//  WeChat voice messages (.aud) are SILK v3 streams (optionally prefixed with
//  byte 0x02). iOS has no SILK decoder, so the bundled Skype/Tencent SILK SDK
//  (Vendor/silk, decoder part) turns the stream into 24 kHz mono PCM and we
//  wrap that in a WAV container for AVAudioPlayer / browsers.
//

import Foundation

enum SilkAudio {
    static func decodeToPCM(path: String) -> (pcm: Data, sampleRate: Int)? {
        var pointer: UnsafeMutablePointer<Int16>?
        var sampleCount = 0
        var sampleRate: Int32 = 24000
        let status: Int32 = path.withCString { cPath in
            MoectSilkDecodeFile(cPath, &pointer, &sampleCount, &sampleRate)
        }
        guard status == 0, let pointer, sampleCount > 0 else {
            var size: Int64 = 0
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path) {
                size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            }
            Log.info("silk decode failed: status=\(status) bytes=\(size) file=\(PathTool.name(of: path))")
            return nil
        }
        defer { MoectSilkFree(pointer) }
        let data = Data(bytes: pointer, count: sampleCount * MemoryLayout<Int16>.size)
        return (data, Int(sampleRate))
    }

    static func decodeToWAV(path: String) -> Data? {
        guard let decoded = decodeToPCM(path: path) else { return nil }
        return wav(fromPCM: decoded.pcm, sampleRate: decoded.sampleRate)
    }

    static func wav(fromPCM pcm: Data, sampleRate: Int) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let riffSize = 36 + dataSize
        var out = Data()
        out.append(Data("RIFF".utf8))
        out.appendLE32(riffSize)
        out.append(Data("WAVE".utf8))
        out.append(Data("fmt ".utf8))
        out.appendLE32(16)
        out.appendLE16(1) // PCM
        out.appendLE16(channels)
        out.appendLE32(UInt32(sampleRate))
        out.appendLE32(byteRate)
        out.appendLE16(blockAlign)
        out.appendLE16(bitsPerSample)
        out.append(Data("data".utf8))
        out.appendLE32(dataSize)
        out.append(pcm)
        return out
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE32(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
