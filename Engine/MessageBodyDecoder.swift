//
//  MessageBodyDecoder.swift
//  Moect
//
//  Turns the stored `Message` value into text. WCDB column compression keeps
//  short messages as plain TEXT and stores long bodies as zstd frames
//  (WCDB_CT_Message: 2 = dictionary mode, 4 = plain zstd), usually with
//  dictionary id 5. We decompress plain frames directly; dictionary frames
//  need WeChat's MsgDict, see WXMessageDictionary.
//

import Foundation

enum MessageBodyDecoder {
    struct Decoded {
        var text: String
        var compressed: Bool = false
        var failed: Bool = false
        var dictID: UInt32? = nil
    }

    private static let lock = NSLock()
    private static var failureLogs = 0

    static func decode(_ value: SQLValue, compressionType: Int? = nil) -> Decoded {
        switch value {
        case .text(let text):
            return Decoded(text: stripPadding(text))
        case .integer(let v):
            return Decoded(text: String(v))
        case .real(let v):
            return Decoded(text: String(v))
        case .null:
            return Decoded(text: "")
        case .blob(let data):
            let ct = compressionType ?? 0
            let compressedType = ct >> 1
            let looksZstd = ZstdCodec.isZstd(data)
            if looksZstd || compressedType != 0 {
                if looksZstd {
                    let dictID = ZstdCodec.dictionaryID(in: data)
                    if let out = ZstdCodec.decompress(data), let text = utf8(out) {
                        return Decoded(text: text, compressed: true, dictID: dictID)
                    }
                    let dict = dictID.flatMap { WXMessageDictionary.shared.dictionary(for: $0) }
                        ?? WXMessageDictionary.shared.dictionary()
                    if let dict,
                       let out = ZstdCodec.decompress(data, dictionary: dict),
                       let text = utf8(out) {
                        return Decoded(text: text, compressed: true, dictID: dictID)
                    }
                    logFailure(ct: ct, size: data.count, dictID: dictID)
                    return Decoded(text: "", compressed: true, failed: true, dictID: dictID)
                }
                if let text = utf8(data) {
                    return Decoded(text: text, compressed: true)
                }
                logFailure(ct: ct, size: data.count, dictID: nil)
                return Decoded(text: "", compressed: true, failed: true)
            }
            if let text = utf8(data) {
                return Decoded(text: text)
            }
            // Binary payload in a text column: not UTF-8, treat as undecodable.
            return Decoded(text: "", failed: true)
        }
    }

    static func utf8(_ data: Data) -> String? {
        var d = data
        while let last = d.last, last == 0 { d.removeLast() }
        guard !d.isEmpty else { return "" }
        guard let s = String(data: d, encoding: .utf8) else { return nil }
        return stripPadding(s)
    }

    private static func stripPadding(_ input: String) -> String {
        var text = input
        while text.hasSuffix("\0") || text.hasSuffix("\u{01}") {
            text.removeLast()
        }
        return text
    }

    private static func logFailure(ct: Int, size: Int, dictID: UInt32?) {
        lock.lock()
        defer { lock.unlock() }
        guard failureLogs < 24 else { return }
        failureLogs += 1
        let dictLoaded = WXMessageDictionary.shared.dictionary() != nil
        Log.info("body decode failed: ct=\(ct) bytes=\(size) dictID=\(dictID ?? 0) dictLoaded=\(dictLoaded)")
    }
}
