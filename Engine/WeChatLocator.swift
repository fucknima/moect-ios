//
//  WeChatLocator.swift
//  Moect
//
//  Container access is hotd0g (WCLab's default channel): grant the
//  Containers tree, list Data/Application directly, pick WeChat containers
//  by metadata identifier or WeChat container markers, then grant each
//  container and read its Documents. No App Group, no worse_query.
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
    static let containersRoot = "/private/var/mobile/Containers"
    static let appRoot = "/private/var/mobile/Containers/Data/Application"
    static let groupRoot = "/private/var/mobile/Containers/Shared/AppGroup"

    // MARK: - Entry

    static func locate(progress: @escaping (String) -> Void = { _ in }) -> LocateResult {
        var result = LocateResult()
        let broker = SandboxBroker.shared

        // 1. hotd0g: grant the Containers tree so Data/Application and
        // Shared/AppGroup can be listed and container markers inspected.
        // Signatures without a sandbox (TrollStore) can list it already.
        let directAccess = (try? FileManager.default.contentsOfDirectory(atPath: appRoot)) != nil
        if directAccess {
            result.steps.append(LocateStep(title: "容器访问", ok: true, detail: "直接可读（越沙盒签名）"))
            Log.info("containers directly listable; skipping tree grant")
        } else {
            progress("hotd0g 授权容器树…")
            do {
                try broker.ensureAccess(containersRoot, probe: appRoot, retries: 2)
                broker.protect(containersRoot)
                result.steps.append(LocateStep(title: "hotd0g 容器树", ok: true,
                                               detail: "已授权 /private/var/mobile/Containers"))
                Log.info("hotd0g containers tree ready")
            } catch {
                result.error = "hotd0g 授权容器树失败：\(error.localizedDescription)"
                result.steps.append(LocateStep(title: "hotd0g 容器树", ok: false,
                                               detail: error.localizedDescription))
                return result
            }
        }

        // 2. List Data/Application.
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: appRoot).sorted()
        } catch {
            result.error = "无法列举应用数据容器：\(error.localizedDescription)"
            result.steps.append(LocateStep(title: "容器列举", ok: false, detail: error.localizedDescription))
            return result
        }
        result.steps.append(LocateStep(title: "容器列举", ok: true,
                                       detail: "Data/Application 下 \(entries.count) 个容器"))

        // 3. WeChat candidates: metadata identifier, or WeChat markers in the
        // container root (Library/WechatPrivate / Documents/mmdatastorage).
        var candidates: [String] = []
        for entry in entries {
            let path = PathTool.join(appRoot, entry)
            if isWeChatCandidate(path) { candidates.append(path) }
        }
        result.steps.append(LocateStep(title: "微信候选容器", ok: !candidates.isEmpty,
                                       detail: "匹配到 \(candidates.count) 个"))
        if candidates.isEmpty {
            result.error = "没有找到微信数据容器。请确认已安装并登录微信。"
            return result
        }

        // 4. Grant each candidate and read its accounts. Multiple WeChat
        // containers (clones) are merged into one account list.
        var usedContainers: [String] = []
        var accounts: [WeChatAccount] = []
        for container in candidates {
            guard lstatExists(container) else { continue }
            let docs = PathTool.join(container, "Documents")

            // Grant the container itself. The Containers tree grant lets us
            // list its directories, but reading file data inside needs the
            // container's own extension (the same way WCLab grants each
            // container before touching its files).
            if !directAccess {
                do {
                    _ = try broker.access(container)
                } catch {
                    result.steps.append(LocateStep(title: "容器授权", ok: false,
                                                   detail: "\(PathTool.short(container))：\(error.localizedDescription)"))
                    continue
                }
            }

            let identifier = metadataIdentifier(at: container)
            let confirmed = (identifier?.hasPrefix(wechatBundleID) == true) || hasWeChatMarker(container: container)
            guard confirmed else { continue }
            guard broker.isReadable(docs) else {
                result.steps.append(LocateStep(title: "容器授权", ok: false,
                                               detail: "\(PathTool.short(container))：Documents 仍不可读"))
                continue
            }

            broker.protect(container)
            let version = AccountProfileReader.readWechatVersion(containerPath: container)
            let found = discoverAccounts(containerPath: container, version: version)
            guard !found.isEmpty else { continue }
            usedContainers.append(container)
            accounts.append(contentsOf: found)
            result.steps.append(LocateStep(title: "容器授权", ok: true,
                                           detail: "\(PathTool.short(container)) · \(found.count) 个账号 · 微信 \(version ?? "?")"))
        }

        guard !usedContainers.isEmpty, !accounts.isEmpty else {
            result.error = "微信容器已授权，但 Documents 下没有找到 DB/MM.sqlite。"
            return result
        }
        result.containerPath = usedContainers.first
        result.accounts = accounts
        result.steps.append(LocateStep(title: "账号发现", ok: true,
                                       detail: "共 \(accounts.count) 个账号，来自 \(usedContainers.count) 个微信容器"))

        // 5. Avatars: WeChat App Group share tree. Best effort.
        progress("查找微信共享目录…")
        if let share = findWeChatShareRoot(accountHashes: accounts.map { $0.folderHash }, progress: progress) {
            result.shareRoot = share
            result.steps.append(LocateStep(title: "头像共享目录", ok: true, detail: PathTool.short(share)))
        } else {
            result.steps.append(LocateStep(title: "头像共享目录", ok: false, detail: "未定位，头像使用占位图"))
        }

        // 5b. WCDB zstd dictionary (long message bodies / appmsg XML).
        progress("检查消息压缩字典…")
        if let dict = WXMessageDictionary.shared.prepare(containerPath: usedContainers.first, shareRoot: result.shareRoot) {
            result.steps.append(LocateStep(title: "消息压缩字典", ok: true,
                                           detail: "已加载（\(dict.count) 字节，id \(WXMessageDictionary.shared.dictionaryID(in: dict) ?? 0)）"))
        } else {
            result.steps.append(LocateStep(title: "消息压缩字典", ok: false,
                                           detail: "未加载：长消息/文件/表情会显示占位（\(WXMessageDictionary.shared.statusText)）"))
        }

        // 6. Final read check for every granted container.
        var unreadable: [String] = []
        for container in usedContainers {
            let docs = PathTool.join(container, "Documents")
            if (try? broker.ensureAccess(container, probe: docs, retries: 2)) == nil {
                unreadable.append(container)
                Log.error("container access check failed: \(PathTool.short(container))")
            }
        }
        if !unreadable.isEmpty {
            result.error = "部分微信容器授权失效：\(unreadable.map { PathTool.short($0) }.joined(separator: ", "))"
            return result
        }
        Log.info("locate done: containers=\(usedContainers.count) accounts=\(accounts.count) handles=\(broker.count) readable=\(broker.isReadable(PathTool.join(usedContainers[0], "Documents")))")
        return result
    }

    // MARK: - Container identification

    static func lstatExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    static func metadataIdentifier(at containerPath: String) -> String? {
        let plistPath = PathTool.join(containerPath, ".com.apple.mobile_container_manager.metadata.plist")
        guard let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any] else { return nil }
        return dict["MCMMetadataIdentifier"] as? String
    }

    /// Container-root markers WCLab uses to recognize WeChat without reading
    /// metadata or bundles: new builds keep Library/WechatPrivate, older ones
    /// Documents/mmdatastorage.
    static func hasWeChatMarker(container: String) -> Bool {
        return lstatExists(PathTool.join(container, "Library/WechatPrivate"))
            || lstatExists(PathTool.join(container, "Documents/mmdatastorage"))
            || lstatExists(PathTool.join(container, "Library/Preferences/com.tencent.xin.plist"))
    }

    static func isWeChatCandidate(_ path: String) -> Bool {
        if let identifier = metadataIdentifier(at: path), identifier.hasPrefix(wechatBundleID) {
            return true
        }
        return hasWeChatMarker(container: path)
    }

    // MARK: - Accounts

    static func containerTag(for containerPath: String) -> String {
        let name = PathTool.name(of: containerPath)
        return String(name.prefix(8))
    }

    static func discoverAccounts(containerPath: String, version: String?) -> [WeChatAccount] {
        let documentsPath = PathTool.join(containerPath, "Documents")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: documentsPath) else {
            return []
        }
        let tag = containerTag(for: containerPath)
        var accounts: [WeChatAccount] = []
        for entry in entries.sorted() {
            let folder = PathTool.join(documentsPath, entry)
            let dbPath = PathTool.join(folder, "DB/MM.sqlite")
            guard lstatExists(dbPath), PathTool.fileSize(dbPath) > 0 else { continue }
            let profile = AccountProfileReader.readProfile(documentsPath: folder)
            let contactPath = PathTool.join(folder, "DB/WCDB_Contact.sqlite")
            let sessionPath = PathTool.join(folder, "session/session.db")
            accounts.append(WeChatAccount(
                id: "\(tag)-\(entry)",
                containerTag: tag,
                folderHash: entry,
                documentsPath: folder,
                containerPath: containerPath,
                wxid: profile.wxid,
                nickname: profile.nickname,
                aliasName: profile.alias,
                avatarURL: profile.avatarURL,
                wechatVersion: version,
                dbPath: dbPath,
                contactDBPath: lstatExists(contactPath) ? contactPath : nil,
                sessionDBPath: lstatExists(sessionPath) ? sessionPath : nil,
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

    // MARK: - WeChat App Group share root (avatars)

    static func findWeChatShareRoot(accountHashes: [String],
                                    progress: @escaping (String) -> Void) -> String? {
        let broker = SandboxBroker.shared
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: groupRoot) else {
            Log.info("app group root not listable")
            return nil
        }
        Log.info("app group containers: \(entries.count)")

        // Pass 1: metadata plist readable directly (TrollStore / permissive systems).
        for entry in entries.sorted() {
            let path = PathTool.join(groupRoot, entry)
            guard let identifier = metadataIdentifier(at: path), identifier == wechatGroupID else { continue }
            if let share = adoptShareContainer(path) { return share }
        }

        // Pass 2: metadata needs the container to be granted first. Only
        // containers with a `share` child (cheap lstat from the Containers
        // grant) are worth granting; confirm by identifier or account hashes.
        for entry in entries.sorted() {
            let path = PathTool.join(groupRoot, entry)
            let share = PathTool.join(path, "share")
            guard lstatExists(share) else { continue }
            do {
                _ = try broker.access(path)
            } catch {
                guard broker.grantByInode(path) else { continue }
            }
            let identifier = metadataIdentifier(at: path)
            var match = identifier == wechatGroupID
            if !match, identifier == nil {
                match = accountHashes.contains { hash in
                    lstatExists(PathTool.join(share, "\(hash)/session/headImg")) || lstatExists(PathTool.join(share, hash))
                }
            }
            if match {
                broker.protect(path)
                Log.info("wechat app group: \(path)")
                return share
            }
        }
        return nil
    }

    private static func adoptShareContainer(_ path: String) -> String? {
        let broker = SandboxBroker.shared
        let share = PathTool.join(path, "share")
        guard PathTool.existsDirectory(share) else { return nil }
        do {
            _ = try broker.access(path)
        } catch {
            Log.error("share container grant failed: \(error.localizedDescription)")
            return nil
        }
        broker.protect(path)
        Log.info("wechat app group: \(path)")
        return share
    }
}
