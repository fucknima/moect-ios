//
//  LocalImageLoader.swift
//  Moect
//
//  Loads a chat image from a list of candidate files (full size, thumbnail,
//  OpenData thumb). Files in WeChat's "wxgf" container are decoded with
//  WXGFDecoder; when a candidate cannot be decoded the next one is tried, so
//  an unreadable full-size picture falls back to its JPEG thumbnail.
//

import Foundation
import UIKit

final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 160
    }

    func image(for path: String) -> UIImage? {
        cache.object(forKey: path as NSString)
    }

    func store(_ image: UIImage, for path: String) {
        cache.setObject(image, forKey: path as NSString)
    }
}

enum LocalImageLoader {
    private static let lock = NSLock()
    private static var failedPaths = Set<String>()

    private static let wxgfMagic = Data("wxgf".utf8)

    /// Loads the first candidate that really decodes. Results (including
    /// failures) are remembered per path so a broken file is not retried for
    /// every cell.
    static func load(candidates: [String?]) -> UIImage? {
        for case let path? in candidates where !path.isEmpty {
            if let cached = ImageCache.shared.image(for: path) { return cached }
            lock.lock()
            let knownBad = failedPaths.contains(path)
            lock.unlock()
            if knownBad { continue }
            if let image = decode(path: path) {
                ImageCache.shared.store(image, for: path)
                return image
            }
            lock.lock()
            failedPaths.insert(path)
            lock.unlock()
        }
        return nil
    }

    private static func decode(path: String) -> UIImage? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        try? handle.close()

        if WXGFDecoder.isWXGF(head) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
            if let image = WXGFDecoder.decode(data) {
                return image
            }
            Log.info("wxgf decode failed: \(PathTool.name(of: path))")
            return nil
        }
        if let image = UIImage(contentsOfFile: path) {
            return image
        }
        let magic = head.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
        Log.info("image not decodable: \(PathTool.name(of: path)) magic=\(magic) size=\(PathTool.fileSize(path))")
        return nil
    }

    /// Bytes to put into an exported archive: original file when it already
    /// decodes as a normal image, otherwise the decoded bitmap re-encoded as
    /// JPEG (wxgf full-size pictures).
    static func exportableData(candidates: [String?]) -> Data? {
        for case let path? in candidates where !path.isEmpty && PathTool.exists(path) {
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            let head = (try? handle.read(upToCount: 16)) ?? Data()
            try? handle.close()
            if WXGFDecoder.isWXGF(head) {
                if let image = load(candidates: [path]), let jpeg = image.jpegData(compressionQuality: 0.9) {
                    return jpeg
                }
                continue
            }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), UIImage(data: data) != nil {
                return data
            }
        }
        return nil
    }
}
