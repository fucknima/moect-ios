//
//  MediaIndex.swift
//  Moect
//
//  Resolves local avatar and sticker files. Older WeChat builds keep avatars
//  in the App Group share tree (share/<account>/session/headImg/<md5>.pic),
//  stickers in Library/WechatPrivate/emoticon1/<md5>.pic. Newer builds move
//  things around, so we probe the known spots first and then build a small
//  index over the private Library tree.
//

import Foundation

final class StickerResolver {
    static let shared = StickerResolver()

    private let lock = NSLock()
    private var indexes: [String: [String: String]] = [:]
    private var building: Set<String> = []

    func sticker(md5: String, containerPath: String) -> String? {
        let key = md5.lowercased()
        guard key.count == 32 else { return nil }

        // Fast direct candidates first (old layout).
        let privateRoot = PathTool.join(containerPath, "Library/WechatPrivate")
        let dirs = [
            PathTool.join(privateRoot, "emoticon1"),
            PathTool.join(privateRoot, "Emoticon"),
            PathTool.join(privateRoot, "emoticon"),
            PathTool.join(privateRoot, "Emoji"),
            PathTool.join(privateRoot, "Stickers"),
            PathTool.join(containerPath, "Library/Caches/emoticon"),
        ]
        for dir in dirs {
            for ext in [".pic", ".gif", ".wxgf", ""] {
                let candidate = PathTool.join(dir, key + ext)
                if PathTool.exists(candidate) && PathTool.fileSize(candidate) > 0 {
                    return candidate
                }
            }
        }

        lock.lock()
        if let map = indexes[containerPath] {
            lock.unlock()
            return map[key]
        }
        if building.contains(containerPath) {
            lock.unlock()
            return nil
        }
        building.insert(containerPath)
        lock.unlock()

        let map = buildIndex(containerPath: containerPath)
        lock.lock()
        indexes[containerPath] = map
        building.remove(containerPath)
        lock.unlock()
        Log.info("sticker index: \(map.count) files under \(PathTool.short(containerPath))/Library")
        return map[key]
    }

    private func buildIndex(containerPath: String) -> [String: String] {
        let fm = FileManager.default
        var map: [String: String] = [:]
        var roots: [String] = []
        let privateRoot = PathTool.join(containerPath, "Library/WechatPrivate")
        if let entries = try? fm.contentsOfDirectory(atPath: privateRoot) {
            for entry in entries {
                roots.append(PathTool.join(privateRoot, entry))
            }
        }
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            walk(root, depth: 0, maxDepth: 4, map: &map)
        }
        return map
    }

    private func walk(_ dir: String, depth: Int, maxDepth: Int, map: inout [String: String]) {
        guard depth <= maxDepth else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for entry in entries {
            let lower = entry.lowercased()
            let path = PathTool.join(dir, entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if depth >= 3 { continue }
                if lower == "weapp" || lower == "sandbox" || lower == "videocache" || lower == "audiocache" { continue }
                walk(path, depth: depth + 1, maxDepth: maxDepth, map: &map)
            } else {
                let base = lower.split(separator: ".").first.map(String.init) ?? lower
                guard base.count == 32, base.allSatisfy({ $0.isHexDigit }) else { continue }
                if map[base] == nil { map[base] = path }
            }
        }
    }
}

final class AvatarResolver {
    static let shared = AvatarResolver()

    private let lock = NSLock()
    private var indexes: [String: [String: String]] = [:]
    private var buildAttempted: Set<String> = []
    private var missLogs = 0

    func avatar(contactHash: String, documentsPath: String, accountHash: String,
                shareRoot: String?, containerPath: String) -> String? {
        let hash = contactHash.lowercased()
        guard hash.count == 32 else { return nil }

        let key = containerPath + "|" + accountHash + "|" + (shareRoot ?? "")
        // 0. Once the index exists, use it directly.
        lock.lock()
        if let map = indexes[key] {
            lock.unlock()
            if let hit = map[hash] { return hit }
            logMiss(hash: hash, shareRoot: shareRoot, containerPath: containerPath, accountHash: accountHash)
            return nil
        }
        lock.unlock()

        // 1. Direct candidates (fast path, matches the old App Group layout).
        var dirs: [String] = []
        if let shareRoot {
            dirs.append(PathTool.join(shareRoot, "\(accountHash)/session/headImg"))
            dirs.append(PathTool.join(shareRoot, "\(accountHash)/headImg"))
            dirs.append(PathTool.join(shareRoot, "\(accountHash)/HeadImg"))
            dirs.append(PathTool.join(shareRoot, "session/headImg"))
            dirs.append(PathTool.join(shareRoot, "headImg"))
            dirs.append(PathTool.join(shareRoot, "HeadImg"))
        }
        dirs.append(PathTool.join(documentsPath, "session/headImg"))
        dirs.append(PathTool.join(documentsPath, "headImg"))
        dirs.append(PathTool.join(documentsPath, "HeadImg"))
        let privateRoot = PathTool.join(containerPath, "Library/WechatPrivate")
        for sub in ["\(accountHash)/session/headImg", "\(accountHash)/headImg",
                    "\(accountHash)/HeadImg", "\(accountHash)/avatar",
                    "session/headImg", "headImg", "HeadImg", "avatar", "Avatar"] {
            dirs.append(PathTool.join(privateRoot, sub))
        }
        for dir in dirs {
            for ext in [".pic", ".jpg", ".png", ""] {
                let candidate = PathTool.join(dir, hash + ext)
                if PathTool.exists(candidate) && PathTool.fileSize(candidate) > 0 {
                    return candidate
                }
            }
        }

        // 2. Index scan (once per account/container).
        lock.lock()
        if let map = indexes[key] {
            lock.unlock()
            if let hit = map[hash] { return hit }
            logMiss(hash: hash, shareRoot: shareRoot, containerPath: containerPath, accountHash: accountHash)
            return nil
        }
        if buildAttempted.contains(key) {
            lock.unlock()
            return nil
        }
        buildAttempted.insert(key)
        lock.unlock()

        let map = buildIndex(shareRoot: shareRoot, documentsPath: documentsPath,
                             accountHash: accountHash, containerPath: containerPath)
        lock.lock()
        indexes[key] = map
        lock.unlock()
        Log.info("avatar index: \(map.count) files shareRoot=\(shareRoot != nil) account=\(accountHash.prefix(8))")
        if let hit = map[hash] { return hit }
        logMiss(hash: hash, shareRoot: shareRoot, containerPath: containerPath, accountHash: accountHash)
        return nil
    }

    private func buildIndex(shareRoot: String?, documentsPath: String,
                            accountHash: String, containerPath: String) -> [String: String] {
        let fm = FileManager.default
        var map: [String: String] = [:]
        var dirs: [String] = []

        func addAccountDirs(_ base: String) {
            for sub in ["session/headImg", "session/headimg", "headImg", "headimg",
                        "HeadImg", "avatar", "Avatar", "avatars", "Avatars"] {
                let p = PathTool.join(base, sub)
                if PathTool.existsDirectory(p) { dirs.append(p) }
            }
        }

        var shareRoots: [String] = []
        if let shareRoot { shareRoots.append(shareRoot) }
        // Fallback when the locator could not adopt the App Group container:
        // look for any group with a `share` tree and try a hotd0g grant.
        let groupRoot = "/private/var/mobile/Containers/Shared/AppGroup"
        if let groups = try? fm.contentsOfDirectory(atPath: groupRoot) {
            for group in groups {
                let groupPath = PathTool.join(groupRoot, group)
                let share = PathTool.join(groupPath, "share")
                guard PathTool.existsDirectory(share) || PathTool.exists(share) else { continue }
                if shareRoot == nil || !shareRoots.contains(share) {
                    if let shareRoot, share == shareRoot { continue }
                    if (try? SandboxBroker.shared.access(groupPath, quiet: true)) != nil || SandboxBroker.shared.grantByInode(groupPath, quiet: true) {
                        if PathTool.existsDirectory(share) { shareRoots.append(share) }
                    }
                }
            }
        }
        func collectHeadDirs(_ dir: String, depth: Int) {
            guard depth <= 3, let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for entry in entries {
                let lower = entry.lowercased()
                let p = PathTool.join(dir, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
                if lower.contains("headimg") || lower == "avatar" || lower == "avatars" {
                    dirs.append(p)
                    continue
                }
                if lower == "weapp" || lower == "sandbox" || lower == "emoticon" || lower == "emoticon1"
                    || lower == "emoji" || lower == "stickers" || lower == "download" || lower == "img"
                    || lower == "audio" || lower == "video" || lower == "opendata" || lower == "db" {
                    continue
                }
                if depth < 2 {
                    collectHeadDirs(p, depth: depth + 1)
                }
            }
        }

        for root in shareRoots {
            addAccountDirs(PathTool.join(root, accountHash))
            addAccountDirs(root)
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries {
                    let p = PathTool.join(root, entry)
                    if PathTool.existsDirectory(p) { addAccountDirs(p) }
                }
            }
            collectHeadDirs(root, depth: 0)
        }
        addAccountDirs(documentsPath)
        let privateRoot = PathTool.join(containerPath, "Library/WechatPrivate")
        if let entries = try? fm.contentsOfDirectory(atPath: privateRoot) {
            addAccountDirs(privateRoot)
            for entry in entries {
                let p = PathTool.join(privateRoot, entry)
                if PathTool.existsDirectory(p) { addAccountDirs(p) }
            }
        }
        collectHeadDirs(privateRoot, depth: 0)

        var scanned = Set<String>()
        for dir in dirs where !scanned.contains(dir) {
            scanned.insert(dir)
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries {
                let lower = entry.lowercased()
                let base = lower.split(separator: ".").first.map(String.init) ?? lower
                guard base.count == 32, base.allSatisfy({ $0.isHexDigit }) else { continue }
                let p = PathTool.join(dir, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue,
                      PathTool.fileSize(p) > 0 else { continue }
                if map[base] == nil { map[base] = p }
            }
        }

        // Generic sweep: any file named by a 32-hex hash under the share tree
        // or Library/WechatPrivate, whatever directory WeChat put it in.
        func sweep(_ dir: String, depth: Int, maxDepth: Int, limit: inout Int) {
            guard depth <= maxDepth, limit > 0 else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for entry in entries {
                guard limit > 0 else { return }
                let lower = entry.lowercased()
                let p = PathTool.join(dir, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if lower == "weapp" || lower == "sandbox" || lower == "img" || lower == "audio"
                        || lower == "video" || lower == "opendata" || lower == "db" || lower == "fts" {
                        continue
                    }
                    if depth < maxDepth { sweep(p, depth: depth + 1, maxDepth: maxDepth, limit: &limit) }
                } else {
                    let base = lower.split(separator: ".").first.map(String.init) ?? lower
                    if base.count == 32, base.allSatisfy({ $0.isHexDigit }), map[base] == nil {
                        map[base] = p
                        limit -= 1
                    }
                }
            }
        }
        if map.count < 6000 {
            var limit = 6000
            for root in shareRoots {
                sweep(root, depth: 0, maxDepth: 3, limit: &limit)
            }
            if map.count < 6000 { sweep(privateRoot, depth: 0, maxDepth: 3, limit: &limit) }
        }
        func describe(_ dir: String, _ label: String) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
                Log.info("avatar diag \(label): missing")
                return
            }
            do {
                let list = try fm.contentsOfDirectory(atPath: dir)
                let sample = list.prefix(16).joined(separator: ",")
                Log.info("avatar diag \(label): \(list.count) [\(sample)]")
            } catch {
                Log.info("avatar diag \(label): list error \(error.localizedDescription)")
            }
        }
        if let shareRoot {
            describe(shareRoot, "share")
            describe(PathTool.join(shareRoot, accountHash), "share/<account>")
            describe(PathTool.join(shareRoot, accountHash + "/session"), "share/<account>/session")
        }
        describe(PathTool.join(privateRoot, accountHash), "WechatPrivate/<account>")
        return map
    }

    private func logMiss(hash: String, shareRoot: String?, containerPath: String, accountHash: String) {
        lock.lock()
        defer { lock.unlock() }
        guard missLogs < 6 else { return }
        missLogs += 1
        let fm = FileManager.default
        let shareHashDir = shareRoot.map { PathTool.join($0, accountHash) }
        let shareExists = shareHashDir.map { PathTool.existsDirectory($0) } ?? false
        let priv = PathTool.join(containerPath, "Library/WechatPrivate")
        let privEntries = (try? fm.contentsOfDirectory(atPath: priv))?.prefix(8).joined(separator: ",") ?? "不可列举"
        Log.info("avatar miss \(hash.prefix(8)): shareRoot=\(shareRoot?.isEmpty == false) shareDir=\(shareExists) priv=[\(privEntries)]")
    }
}
