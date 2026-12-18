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
    private var missLogs = 0
    private var missingMD5Logs = 0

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
            for ext in [".pic", ".gif", ".wxgf", ".wxam", ".webp", ".png", ".jpg", ".dat", ""] {
                let candidate = PathTool.join(dir, key + ext)
                if PathTool.exists(candidate) && PathTool.fileSize(candidate) > 0 {
                    return candidate
                }
            }
        }

        lock.lock()
        if let map = indexes[containerPath] {
            let hit = map[key]
            lock.unlock()
            if let hit { return hit }
            logMiss(md5: key, indexCount: map.count)
            return nil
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
        if let hit = map[key] { return hit }
        logMiss(md5: key, indexCount: map.count)
        return nil
    }

    func noteMissingMD5() {
        lock.lock()
        defer { lock.unlock() }
        guard missingMD5Logs < 8 else { return }
        missingMD5Logs += 1
        Log.info("sticker miss: XML had no md5 attribute")
    }

    private func logMiss(md5: String, indexCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard missLogs < 12 else { return }
        missLogs += 1
        Log.info("sticker miss md5=\(md5) index=\(indexCount)")
    }

    private func buildIndex(containerPath: String) -> [String: String] {
        let fm = FileManager.default
        var map: [String: String] = [:]
        let privateRoot = PathTool.join(containerPath, "Library/WechatPrivate")
        if let entries = try? fm.contentsOfDirectory(atPath: privateRoot) {
            for entry in entries {
                let root = PathTool.join(privateRoot, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
                var visited = 0
                walk(root, depth: 0, hexChain: "", visited: &visited, map: &map)
            }
        }
        return map
    }

    private func walk(_ dir: String, depth: Int, hexChain: String, visited: inout Int, map: inout [String: String]) {
        guard depth <= 8, visited < 120000 else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
        visited += entries.count
        for entry in entries {
            let lower = entry.lowercased()
            let path = PathTool.join(dir, entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if depth >= 8 { continue }
                if lower == "weapp" || lower == "sandbox" || lower == "videocache" || lower == "audiocache"
                    || lower == "headimg" || lower == "img" || lower == "audio" || lower == "video" || lower == "opendata" {
                    continue
                }
                let entryIsHex = !lower.isEmpty && lower.count <= 32 && lower.allSatisfy({ $0.isHexDigit })
                let nextChain = entryIsHex ? (hexChain + lower) : hexChain
                walk(path, depth: depth + 1, hexChain: nextChain, visited: &visited, map: &map)
            } else {
                // Stickers can be .pic/.gif/.wxgf/.wxam or anything else; match
                // a 32-hex md5 at the end of the hex directory chain + stem,
                // plus any filename that is exactly a 32-hex md5. Files are
                // also indexed by stem for completeness.
                let stem = lower.split(separator: ".", maxSplits: 1).first.map(String.init) ?? lower
                if !stem.isEmpty, stem.allSatisfy({ $0.isHexDigit }) {
                    let combined = hexChain + stem
                    if combined.count >= 32 {
                        let key = String(combined.suffix(32))
                        if map[key] == nil { map[key] = path }
                    }
                }
                if stem.count == 32, stem.allSatisfy({ $0.isHexDigit }) {
                    if map[stem] == nil { map[stem] = path }
                }
            }
        }
    }
}

final class AvatarResolver {
    static let shared = AvatarResolver()

    private struct AvatarIndex {
        var byHash: [String: String] = [:]
        var byName: [String: String] = [:]
    }

    private let lock = NSLock()
    private var indexes: [String: AvatarIndex] = [:]
    private var buildAttempted: Set<String> = []
    private var missLogs = 0

    func avatar(contactHash: String, documentsPath: String, accountHash: String,
                shareRoot: String?, containerPath: String, contactName: String? = nil) -> String? {
        let hash = contactHash.lowercased()
        guard hash.count == 32 else { return nil }
        let lowerName = contactName?.lowercased()

        let key = containerPath + "|" + accountHash + "|" + (shareRoot ?? "")
        // 0. Once the index exists, use it directly.
        lock.lock()
        if let index = indexes[key] {
            lock.unlock()
            if let hit = index.byHash[hash] { return hit }
            if let name = lowerName, let hit = index.byName[name] { return hit }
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
            var names = [hash]
            if let lowerName, !lowerName.isEmpty, lowerName != hash { names.append(lowerName) }
            for base in names {
                for ext in [".pic", ".jpg", ".png", ""] {
                    let candidate = PathTool.join(dir, base + ext)
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue {
                        return candidate
                    }
                }
            }
        }

        // 2. Index scan (once per account/container).
        lock.lock()
        if let index = indexes[key] {
            lock.unlock()
            if let hit = index.byHash[hash] { return hit }
            if let name = lowerName, let hit = index.byName[name] { return hit }
            logMiss(hash: hash, shareRoot: shareRoot, containerPath: containerPath, accountHash: accountHash)
            return nil
        }
        if buildAttempted.contains(key) {
            lock.unlock()
            return nil
        }
        buildAttempted.insert(key)
        lock.unlock()

        let index = buildIndex(shareRoot: shareRoot, documentsPath: documentsPath,
                               accountHash: accountHash, containerPath: containerPath)
        lock.lock()
        indexes[key] = index
        lock.unlock()
        Log.info("avatar index: \(index.byHash.count) hash files, \(index.byName.count) named files shareRoot=\(shareRoot != nil) account=\(accountHash.prefix(8))")
        if let hit = index.byHash[hash] { return hit }
        if let name = lowerName, let hit = index.byName[name] { return hit }
        logMiss(hash: hash, shareRoot: shareRoot, containerPath: containerPath, accountHash: accountHash)
        return nil
    }

    private func buildIndex(shareRoot: String?, documentsPath: String,
                            accountHash: String, containerPath: String) -> AvatarIndex {
        let fm = FileManager.default
        var index = AvatarIndex()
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

        func hexKeys(in name: String) -> [String] {
            var keys: [String] = []
            var run = ""
            func flush() {
                if run.count == 32 {
                    keys.append(run)
                } else if run.count > 32 {
                    keys.append(String(run.prefix(32)))
                    keys.append(String(run.suffix(32)))
                }
                run = ""
            }
            for ch in name {
                if ch.isHexDigit { run.append(ch) } else { flush() }
            }
            flush()
            return keys
        }

        var scanned = Set<String>()
        var dirCounts: [(String, Int)] = []
        var visitedEntries = 0
        func scanTree(_ dir: String, depth: Int, hexChain: String, added: inout Int) {
            guard depth <= 16, visitedEntries < 120000 else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            visitedEntries += entries.count
            for entry in entries {
                let lower = entry.lowercased()
                let p = PathTool.join(dir, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                let entryIsHex = !lower.isEmpty && lower.count <= 32 && lower.allSatisfy({ $0.isHexDigit })
                if isDir.boolValue {
                    let childChain = entryIsHex ? (hexChain + lower) : hexChain
                    if depth < 16 { scanTree(p, depth: depth + 1, hexChain: childChain, added: &added) }
                    continue
                }
                // Inside WechatPrivate/.../HeadImg avatars are bucketed by hex
                // path components (e.g. HeadImg/0/61/<remaining 30 hex>): join
                // the hex directory chain and the file stem and match the
                // last 32 hex chars as the contact md5.
                let stem = lower.split(separator: ".", maxSplits: 1).first.map(String.init) ?? lower
                let stemIsHex = !stem.isEmpty && stem.allSatisfy({ $0.isHexDigit })
                if stemIsHex {
                    let combined = hexChain + stem
                    if combined.count >= 32 {
                        let key = String(combined.suffix(32))
                        if index.byHash[key] == nil {
                            index.byHash[key] = p
                            added += 1
                        }
                    }
                }
                for key in hexKeys(in: lower) {
                    if index.byHash[key] == nil {
                        index.byHash[key] = p
                        added += 1
                    }
                }
                if !stem.isEmpty, index.byName[stem] == nil {
                    index.byName[stem] = p
                    added += 1
                }
            }
        }
        for dir in dirs where !scanned.contains(dir) {
            scanned.insert(dir)
            var added = 0
            scanTree(dir, depth: 0, hexChain: "", added: &added)
            if added > 0 { dirCounts.append((dir, added)) }
        }
        for (dir, count) in dirCounts.prefix(6) {
            Log.info("avatar dir \(PathTool.short(dir)): \(count)")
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
            describe(PathTool.join(shareRoot, accountHash + "/session/headImg"), "share/<account>/session/headImg")
        }
        describe(PathTool.join(privateRoot, accountHash), "WechatPrivate/<account>")
        let privHead = PathTool.join(privateRoot, accountHash + "/HeadImg")
        describe(privHead, "WechatPrivate/<account>/HeadImg")
        describe(PathTool.join(privHead, "0"), "WechatPrivate/<account>/HeadImg/0")
        describe(PathTool.join(privHead, "1"), "WechatPrivate/<account>/HeadImg/1")
        describe(PathTool.join(privateRoot, accountHash + "/headImg"), "WechatPrivate/<account>/headImg")
        if index.byHash.isEmpty, !index.byName.isEmpty {
            let sample = index.byName.keys.sorted().prefix(8).joined(separator: ",")
            Log.info("avatar name sample: [\(sample)]")
        }
        return index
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
