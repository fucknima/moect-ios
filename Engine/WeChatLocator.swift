//
//  WeChatLocator.swift
//  Moect
//
//  Finds WeChat's data container with worse_query (MCM lookup, blobswap root,
//  or an inode walk when the container parents cannot be listed), then reads
//  the Documents tree to discover accounts.
//

import Foundation

struct LocateStep: Identifiable {
    let id = UUID()
    let title: String
    let ok: Bool
    let detail: String
}

struct LocateResult {
    var containerPath: String?
    var shareRoot: String?
    var accounts: [WeChatAccount] = []
    var steps: [LocateStep] = []
    var error: String?

    var ok: Bool { containerPath != nil && error == nil }
}

enum WeChatLocator {
    static let wechatBundleID = "com.tencent.xin"
    static let wechatGroupID = "group.com.tencent.xin"
    static let appRoot = "/private/var/mobile/Containers/Data/Application"
    static let groupRoot = "/private/var/mobile/Containers/Shared/AppGroup"

    // MARK: - Entry

    static func locate(progress: @escaping (String) -> Void = { _ in }) -> LocateResult {
        var result = LocateResult()
        var container: String?

        // 1. Container manager / LaunchServices lookup.
        if let path = WFContainerPathForIdentifier(wechatBundleID), !path.isEmpty {
            let canonical = PathTool.canonical(path)
            if pathExists(canonical) {
                container = canonical
                result.steps.append(LocateStep(title: "MCM / LaunchServices 定位",
                                               ok: true,
                                               detail: PathTool.short(canonical)))
                Log.info("wechat container via MCM: \(canonical)")
            } else {
                result.steps.append(LocateStep(title: "MCM / LaunchServices 定位",
                                               ok: false,
                                               detail: "返回的路径不存在：\(PathTool.short(canonical))"))
            }
        } else {
            result.steps.append(LocateStep(title: "MCM / LaunchServices 定位",
                                           ok: false,
                                           detail: "未返回容器路径，尝试容器扫描"))
        }

        // 2. Direct listing. blobswap can block on XPC timeouts when its
        // service is unavailable, so only try it after the fast lookup failed.
        if container == nil {
            BlobswapSupport.bootstrapIfNeeded()
            if let found = findWeChatByListing(progress: progress) {
                container = found
                result.steps.append(LocateStep(title: "容器目录扫描", ok: true, detail: PathTool.short(found)))
            } else {
                result.steps.append(LocateStep(title: "容器目录扫描", ok: false, detail: "无法列举应用容器"))
            }
        }

        // 3. Inode walk fallback.
        if container == nil {
            progress("正在按 inode 扫描应用容器…")
            result.steps.append(LocateStep(title: "inode 扫描", ok: true, detail: "开始扫描（可能需要几十秒）"))
            let candidates = scanAppContainers(progress: progress)
            Log.info("inode scan candidates: \(candidates.count)")
            if let found = identifyWeChat(among: candidates, progress: progress) {
                container = found
                result.steps.append(LocateStep(title: "inode 扫描", ok: true, detail: "找到 \(PathTool.short(found))"))
            } else {
                result.steps.append(LocateStep(title: "inode 扫描", ok: false, detail: "扫描到 \(candidates.count) 个容器，未找到微信"))
            }
        }

        guard let containerPath = container else {
            result.error = "未找到微信数据容器。请确认已安装并登录微信，系统在 worse_query 支持的版本范围内。"
            return result
        }

        // 4. Consume a sandbox extension for the container root.
        do {
            try SandboxBroker.shared.access(containerPath)
            result.steps.append(LocateStep(title: "worse_query 扩展", ok: true, detail: "已取得容器访问权"))
        } catch {
            result.error = "取得微信容器访问权失败：\(error.localizedDescription)"
            result.steps.append(LocateStep(title: "worse_query 扩展", ok: false, detail: error.localizedDescription))
            return result
        }

        let documentsPath = PathTool.join(containerPath, "Documents")
        guard PathTool.existsDirectory(documentsPath) else {
            result.error = "微信容器内没有 Documents 目录。"
            return result
        }

        // 5. Accounts.
        result.containerPath = containerPath
        let version = AccountProfileReader.readWechatVersion(containerPath: containerPath)
        result.accounts = discoverAccounts(containerPath: containerPath, version: version)
        if result.accounts.isEmpty {
            result.error = "未在微信 Documents 中发现聊天数据库（DB/MM.sqlite）。"
            result.steps.append(LocateStep(title: "账号发现", ok: false, detail: "没有找到 DB/MM.sqlite"))
        } else {
            result.steps.append(LocateStep(title: "账号发现",
                                           ok: true,
                                           detail: "发现 \(result.accounts.count) 个账号"))
        }

        // 6. WeChat App Group share root (avatars). Best effort.
        if let share = findWeChatShareRoot(progress: progress) {
            result.shareRoot = share
            result.steps.append(LocateStep(title: "微信 App Group", ok: true, detail: PathTool.short(share)))
        } else {
            result.steps.append(LocateStep(title: "微信 App Group", ok: false, detail: "未定位，头像使用占位图"))
        }

        // Probing other App Group containers cycles through the broker's
        // handle pool. Put the WeChat container back at the front so media
        // and avatar reads keep working after this call returns.
        _ = try? SandboxBroker.shared.access(containerPath, quiet: true)
        return result
    }

    // MARK: - Container lookup helpers

    static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func findWeChatByListing(progress: @escaping (String) -> Void) -> String? {
        // A blobswap grant already makes /private/var/mobile readable.
        if let children = try? FileManager.default.contentsOfDirectory(atPath: appRoot) {
            progress("列出应用容器 \(children.count) 个…")
            if let found = identifyWeChat(among: children.map { PathTool.join(appRoot, $0) }, progress: progress) {
                return found
            }
        }
        // Ask worse_query for the parent directory itself.
        if (try? SandboxBroker.shared.access(appRoot, quiet: true)) != nil {
            if let children = try? FileManager.default.contentsOfDirectory(atPath: appRoot) {
                progress("worse_query 列出应用容器 \(children.count) 个…")
                if let found = identifyWeChat(among: children.map { PathTool.join(appRoot, $0) }, progress: progress) {
                    return found
                }
            }
        }
        return nil
    }

    private static func identifyWeChat(among candidates: [String], progress: @escaping (String) -> Void) -> String? {
        var checked = 0
        for path in candidates {
            let canonical = PathTool.canonical(path)
            guard pathExists(canonical) else { continue }
            checked += 1
            if let identifier = containerIdentifier(at: canonical), identifier == wechatBundleID {
                return canonical
            }
        }
        progress("已检查 \(checked) 个容器")
        return nil
    }

    static func containerIdentifier(at path: String) -> String? {
        if let xattr = xattrString(path: path, name: "com.apple.containermanager.identifier") {
            return xattr
        }
        // Reading the metadata plist needs the container to be open.
        _ = try? SandboxBroker.shared.access(path, quiet: true)
        let plistPath = PathTool.join(path, ".com.apple.mobile_container_manager.metadata.plist")
        if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any] {
            if let identifier = dict["MCMMetadataIdentifier"] as? String { return identifier }
        }
        // Older metadata layout: xattr only.
        return xattrString(path: path, name: "com.apple.containermanager.identifier")
    }

    private static func xattrString(path: String, name: String) -> String? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0, size < 4096 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return getxattr(path, name, base, size, 0, 0)
        }
        guard read > 0 else { return nil }
        let text = String(data: data.prefix(read), encoding: .utf8) ?? ""
        return text.isEmpty ? nil : text
    }

    // MARK: - Inode scan

    static func baselineInode() -> UInt64 {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(".moect-baseline-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try Data("moect".utf8).write(to: url, options: .atomic)
        } catch {
            return 0
        }
        var info = stat()
        guard stat(url.path, &info) == 0 else { return 0 }
        return UInt64(info.st_ino)
    }

    static func scanAppContainers(progress: @escaping (String) -> Void) -> [String] {
        let end = baselineInode()
        guard end > 0 else { return [] }
        return scanInodes(root: appRoot, end: end, progress: progress)
    }

    static func scanInodes(root: String, end: UInt64, progress: @escaping (String) -> Void) -> [String] {
        let chunkSize: UInt64 = 40_000
        let chunks = Int((end + chunkSize - 1) / chunkSize)
        var results: Set<String> = []
        let lock = NSLock()
        var lastReport: UInt64 = 0
        DispatchQueue.concurrentPerform(iterations: chunks) { index in
            let low = UInt64(index) * chunkSize + 1
            guard low <= end else { return }
            let high = min(end, low + chunkSize - 1)
            let found = pathleak_roots([root], low, high) ?? [:]
            lock.lock()
            for (_, paths) in found {
                results.formUnion(paths)
            }
            if high > lastReport + 400_000 {
                lastReport = high
                let percent = Int(Double(high) / Double(max(end, 1)) * 100)
                progress("inode 扫描 \(percent)%")
            }
            lock.unlock()
        }
        return results.sorted()
    }

    // MARK: - Accounts

    private static let hexChars = Set("0123456789abcdefABCDEF")

    static func discoverAccounts(containerPath: String, version: String?) -> [WeChatAccount] {
        let documentsPath = PathTool.join(containerPath, "Documents")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: documentsPath) else {
            return []
        }
        var accounts: [WeChatAccount] = []
        for entry in entries.sorted() {
            let folder = PathTool.join(documentsPath, entry)
            let dbPath = PathTool.join(folder, "DB/MM.sqlite")
            guard PathTool.exists(dbPath), PathTool.fileSize(dbPath) > 0 else { continue }
            let profile = AccountProfileReader.readProfile(documentsPath: folder)
            let contactPath = PathTool.join(folder, "DB/WCDB_Contact.sqlite")
            let sessionPath = PathTool.join(folder, "session/session.db")
            accounts.append(WeChatAccount(
                id: entry,
                documentsPath: folder,
                containerPath: containerPath,
                wxid: profile.wxid,
                nickname: profile.nickname,
                aliasName: profile.alias,
                avatarURL: profile.avatarURL,
                wechatVersion: version,
                dbPath: dbPath,
                contactDBPath: PathTool.exists(contactPath) ? contactPath : nil,
                sessionDBPath: PathTool.exists(sessionPath) ? sessionPath : nil,
                isPlainDatabase: isPlainSQLite(path: dbPath)
            ))
        }
        return accounts
    }

    static func isPlainSQLite(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        return header == Data("SQLite format 3\0".utf8)
    }

    // MARK: - WeChat App Group (avatars)

    static func findWeChatShareRoot(progress: @escaping (String) -> Void) -> String? {
        var containers: [String] = []
        if let children = try? FileManager.default.contentsOfDirectory(atPath: groupRoot) {
            containers = children.map { PathTool.join(groupRoot, $0) }
        } else if (try? SandboxBroker.shared.access(groupRoot, quiet: true)) != nil,
                  let children = try? FileManager.default.contentsOfDirectory(atPath: groupRoot) {
            containers = children.map { PathTool.join(groupRoot, $0) }
        }
        // No inode-scan fallback here: the share tree is only for avatars and
        // a second full walk would double connect time. Missing avatars fall
        // back to name initials in the UI.
        for path in containers {
            let canonical = PathTool.canonical(path)
            guard pathExists(canonical) else { continue }
            guard let identifier = containerIdentifier(at: canonical), identifier == wechatGroupID else { continue }
            do {
                try SandboxBroker.shared.access(canonical, quiet: true)
            } catch {
                continue
            }
            let share = PathTool.join(canonical, "share")
            if PathTool.existsDirectory(share) { return share }
            return canonical
        }
        return nil
    }
}
