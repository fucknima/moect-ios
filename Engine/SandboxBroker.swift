//
//  SandboxBroker.swift
//  Moect
//
//  Container access through hotd0g (WCLab's default channel): siriactionsd
//  resolves a forged File Provider bookmark and hands back a sandbox
//  extension for the requested path under /private/var/mobile/Containers or
//  /private/var/mobile/Media. No App Group, no worse_query.
//
//  The broker caches granted handles per path, pins the roots we keep using
//  (Containers tree, WeChat containers, the WeChat App Group container) and
//  re-grants with a real read probe when a handle goes stale.
//

import Foundation
import Darwin

enum SandboxError: LocalizedError {
    case unreachable(String)
    case grantFailed(code: Int64, method: String)
    case probeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let path):
            return "hotd0g 到不了该路径：\(path)（只覆盖 /private/var/mobile/Containers 与 Media）"
        case .grantFailed(let code, let method):
            var text = "hotd0g 授权失败（\(SandboxError.describe(code))）"
            if !method.isEmpty { text += "：\(method)" }
            if let problem = SignatureInfo.current().identityProblem {
                text += "。签名问题：\(problem)"
            }
            return text
        case .probeFailed(let path):
            return "授权后仍无法读取：\(path)"
        }
    }

    static func describe(_ code: Int64) -> String {
        switch code {
        case -9: return "路径不在可达范围"
        case -10: return "拿不到 File Provider 载体书签"
        case -11: return "书签改写失败"
        case -12: return "siriactionsd 未返回 scope"
        case -13: return "scope token 无法消费"
        case -14: return "token 打不开目标"
        case -15: return "失败后退避中（约 60 秒后可重试）"
        default: return "错误码 \(code)"
        }
    }
}

final class SandboxBroker: @unchecked Sendable {
    static let shared = SandboxBroker()

    private let queue = DispatchQueue(label: "com.kestrel.moect.sandbox")
    private var handles: [String: Int64] = [:]
    private var methods: [String: String] = [:]
    private var order: [String] = []
    private var protectedKeys: Set<String> = []
    private let limit = 8

    private init() {
        // Forward hotd0g's own NSLog/notification lines into Moect's log.
        NotificationCenter.default.addObserver(forName: Notification.Name("Moect.hotd0g.log"),
                                               object: nil,
                                               queue: nil) { note in
            if let message = note.userInfo?["message"] as? String, !message.isEmpty {
                Log.info("hotd0g: \(message)")
            }
        }
    }

    // MARK: - Access

    @discardableResult
    func access(_ path: String, quiet: Bool = false) throws -> Int64 {
        let key = PathTool.canonical(path)
        return try queue.sync {
            try accessLocked(key, quiet: quiet)
        }
    }

    /// Pin a root so the pool never drops its extension while working
    /// elsewhere (Containers tree, WeChat containers, App Group container).
    func protect(_ path: String) {
        let key = PathTool.canonical(path)
        queue.sync {
            protectedKeys.insert(key)
            if handles[key] != nil { touchLocked(key) }
            Log.info("protect \(PathTool.short(key))")
        }
    }

    /// Make sure `probe` is readable right now. When it is not (grant missing
    /// or stale), drop the cached handle and grant a fresh extension, retrying
    /// a few times. `probe` must be a real read check, not stat().
    @discardableResult
    func ensureAccess(_ path: String, probe: String, retries: Int = 3) throws -> Bool {
        let key = PathTool.canonical(path)
        return try queue.sync {
            if probeReadable(probe) {
                if handles[key] != nil { touchLocked(key) }
                return true
            }

            var lastError: Error = SandboxError.probeFailed(probe)
            let attempts = max(1, retries)
            for attempt in 0..<attempts {
                dropLocked(key)
                do {
                    _ = try accessLocked(key, quiet: false)
                    if probeReadable(probe) {
                        if attempt > 0 {
                            Log.info("ensureAccess restored \(PathTool.short(key))")
                        }
                        return true
                    }
                    lastError = SandboxError.probeFailed(probe)
                } catch {
                    // -15 is the 60s backoff set by an earlier failure. Keep
                    // the first real failure instead of the backoff notice.
                    if case SandboxError.grantFailed(let code, _) = error, code == -15 {
                        break
                    }
                    lastError = error
                }
                if attempt + 1 < attempts {
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
            if probeReadable(probe) { return true }
            Log.error("ensureAccess \(PathTool.short(key)): \(lastError.localizedDescription)")
            throw lastError
        }
    }

    /// Grant a path through the LocalStorage `fid=<inode>` route when the
    /// Photos traversal cannot be used (app bundle containers, App Group
    /// containers whose traversal fails). Keeps the handle in the same pool.
    func grantByInode(_ path: String, quiet: Bool = false) -> Bool {
        let key = PathTool.canonical(path)
        return queue.sync {
            if handles[key] != nil {
                touchLocked(key)
                return true
            }
            evictIfNeededLocked()
            var method: NSString?
            let handle = WCHotd0gGrantByInode(key, &method)
            let methodText = method.map { $0 as String } ?? ""
            if handle >= 0 {
                handles[key] = handle
                order.append(key)
                methods[key] = methodText.isEmpty ? "inode" : methodText
                if !quiet { Log.info("inode grant \(PathTool.short(key)) → \(handle)") }
                return true
            }
            if !quiet { Log.info("inode grant failed \(PathTool.short(key)): \(methodText)") }
            return false
        }
    }

    // MARK: - State / diagnostics

    func releaseAll() {
        queue.sync {
            for (_, handle) in handles {
                WCHotd0gRelease(handle)
            }
            handles.removeAll()
            methods.removeAll()
            order.removeAll()
            protectedKeys.removeAll()
            Log.info("release all sandbox handles")
        }
    }

    var count: Int {
        queue.sync { handles.count }
    }

    var summary: String {
        queue.sync {
            guard !handles.isEmpty else { return "无授权句柄" }
            return order.compactMap { key -> String? in
                guard let handle = handles[key] else { return nil }
                let method = methods[key] ?? ""
                return "\(PathTool.short(key)) → \(handle) \(method)"
            }.joined(separator: "\n")
        }
    }

    func isReadable(_ probe: String) -> Bool {
        queue.sync { probeReadable(probe) }
    }

    // MARK: - Locked helpers

    @discardableResult
    private func accessLocked(_ key: String, quiet: Bool) throws -> Int64 {
        if let existing = handles[key] {
            touchLocked(key)
            return existing
        }
        evictIfNeededLocked()

        guard WCHotd0gCanReach(key) else {
            let error = SandboxError.unreachable(key)
            if !quiet { Log.error("grant \(PathTool.short(key)): \(error.localizedDescription)") }
            throw error
        }

        var method: NSString?
        let handle = WCHotd0gGrant(key, &method)
        let methodText = method.map { $0 as String } ?? ""
        guard handle >= 0 else {
            let error = SandboxError.grantFailed(code: handle, method: methodText)
            if !quiet { Log.error("grant \(PathTool.short(key)): \(error.localizedDescription)") }
            throw error
        }
        handles[key] = handle
        order.append(key)
        methods[key] = methodText.isEmpty ? "hotd0g" : methodText
        if !quiet {
            Log.info("grant \(PathTool.short(key)) → \(handle) (\(methodText))")
        }
        return handle
    }

    private func dropLocked(_ key: String) {
        order.removeAll { $0 == key }
        guard let handle = handles.removeValue(forKey: key) else { return }
        methods.removeValue(forKey: key)
        WCHotd0gRelease(handle)
    }

    private func touchLocked(_ key: String) {
        guard handles[key] != nil else { return }
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func evictIfNeededLocked() {
        while handles.count >= limit {
            guard let oldest = order.first(where: { !protectedKeys.contains($0) }) else { break }
            dropLocked(oldest)
        }
    }

    /// A real read check: directory listing or opening + reading a file.
    private func probeReadable(_ probe: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: probe, isDirectory: &isDirectory) else { return false }
        if isDirectory.boolValue {
            return (try? FileManager.default.contentsOfDirectory(atPath: probe)) != nil
        }
        guard let handle = FileHandle(forReadingAtPath: probe) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 16)) != nil
    }
}
