//
//  SandboxBroker.swift
//  Moect
//
//  Handle pool around worse_query(). One consumed extension is enough for a
//  directory and everything under it, and a few are kept around so probing
//  neighbouring containers does not pay for a container query every time.
//
//  Two lessons from the device (1.0.2):
//    * The pool used to evict the WeChat container handle while probing App
//      Group containers. Root keys can now be pinned so they never get
//      dropped.
//    * A re-consume after churn can fail transiently. `ensureAccess` checks
//      whether the probe path is readable right now and retries a fresh
//      consume (dropping the stale handle first) instead of trusting the
//      cached entry.
//
//  Adapted from WorseFiles, GPL-3.0.
//

import Foundation

enum SandboxError: LocalizedError {
    case notConsumed
    case missingGroup(String)
    case missingFunctions
    case queryFailed
    case symlinkFailed
    case rejected
    case tokenRefused
    case targetMissing(String)
    case code(Int64)

    var errorDescription: String? {
        switch self {
        case .notConsumed:
            return "没有可用的沙盒扩展。"
        case .missingGroup(let group):
            return "App Group 不可用：\(group)。当前签名没有授予可用的 App Groups entitlement，或容器无法打开。"
        case .missingFunctions:
            return "无法解析 containermanager 或 sandbox_extension 函数，当前系统可能不受支持。"
        case .queryFailed:
            return "container_query 创建失败。"
        case .symlinkFailed:
            return "无法在 App Group 的 Library/Caches 建立符号链接。"
        case .rejected:
            return "containermanagerd 拒绝了查询。目标路径可能不存在，或系统不允许。"
        case .tokenRefused:
            return "内核拒绝签发沙盒扩展。"
        case .targetMissing(let path):
            return "目标不存在：\(path)"
        case .code(let code):
            return "worse_query 返回 \(code)。"
        }
    }

    static func from(code: Int64, path: String) -> SandboxError {
        switch code {
        case -255: return .targetMissing(path)
        case -1: return .missingGroup(AppSettings.appGroupID)
        case -2: return .missingFunctions
        case -3: return .queryFailed
        case -4: return .symlinkFailed
        case -5: return .rejected
        case -6: return .tokenRefused
        default: return .code(code)
        }
    }
}

final class SandboxBroker: @unchecked Sendable {
    static let shared = SandboxBroker()

    private let queue = DispatchQueue(label: "com.kestrel.moect.sandbox")
    private var handles: [String: Int64] = [:]
    private var nativeKeys: Set<String> = []
    private var order: [String] = []
    private var protectedKeys: Set<String> = []
    private let limit = 12

    @discardableResult
    func access(_ path: String, quiet: Bool = false) throws -> Int64 {
        let key = PathTool.canonical(path)
        return try queue.sync {
            try accessLocked(key, quiet: quiet)
        }
    }

    /// Pin a root (the WeChat container, its App Group container) so pool
    /// churn from probing other containers can never evict it.
    func protect(_ path: String) {
        let key = PathTool.canonical(path)
        queue.sync {
            protectedKeys.insert(key)
            if handles[key] != nil { touchLocked(key) }
            Log.info("protect \(PathTool.short(key))")
        }
    }

    func releaseAll() {
        queue.sync {
            for (key, handle) in handles {
                if !nativeKeys.contains(key) {
                    worse_query_release(handle)
                }
            }
            handles.removeAll()
            nativeKeys.removeAll()
            order.removeAll()
            protectedKeys.removeAll()
            Log.info("release all sandbox handles")
        }
    }

    var count: Int {
        queue.sync { handles.count }
    }

    /// Make sure `path` is readable right now. When the probe path is not
    /// readable (the handle was evicted, or an earlier consume failed
    /// transiently) the cached handle is dropped and a fresh extension is
    /// consumed, retrying a few times.
    @discardableResult
    func ensureAccess(_ path: String, probe: String, retries: Int = 3) throws -> Bool {
        let key = PathTool.canonical(path)
        return try queue.sync {
            if probeReadable(probe) {
                if handles[key] != nil { touchLocked(key) }
                return true
            }

            var lastError: Error = SandboxError.notConsumed
            let attempts = max(1, retries)
            for attempt in 0..<attempts {
                if let old = handles.removeValue(forKey: key) {
                    if nativeKeys.remove(key) == nil {
                        worse_query_release(old)
                    }
                }
                order.removeAll { $0 == key }
                do {
                    _ = try accessLocked(key, quiet: false)
                    if probeReadable(probe) {
                        Log.info("ensureAccess restored \(PathTool.short(key))")
                        return true
                    }
                    lastError = SandboxError.rejected
                } catch {
                    lastError = error
                }
                if attempt + 1 < attempts {
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
            if probeReadable(probe) { return true }
            Log.error("ensureAccess \(PathTool.short(key)): \(lastError.localizedDescription)")
            throw lastError
        }
    }

    /// Non-throwing read probe used before snapshot copies.
    func isReadable(_ probe: String) -> Bool {
        queue.sync { probeReadable(probe) }
    }

    /// A real read check. `access(2)` and `stat` succeed on container paths
    /// even without a sandbox extension, so only opening (file) or listing
    /// (directory) proves the extension is alive.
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

    // MARK: - Locked helpers

    @discardableResult
    private func accessLocked(_ key: String, quiet: Bool) throws -> Int64 {
        if let existing = handles[key] {
            touchLocked(key)
            return existing
        }
        if BlobswapSupport.covers(key) {
            evictIfNeededLocked()
            handles[key] = 0
            nativeKeys.insert(key)
            order.append(key)
            if !quiet { Log.info("access \(key) → blobswap") }
            return 0
        }
        evictIfNeededLocked()
        let group = AppSettings.appGroupID
        let alt = SandboxBroker.needsAlternateFlags(for: key)
        let handle = worse_query(key, group, alt, false)
        guard handle >= 0 else {
            let error = SandboxError.from(code: handle, path: key)
            if !quiet {
                Log.error("access \(key): \(error.localizedDescription)")
            }
            throw error
        }
        handles[key] = handle
        order.append(key)
        if !quiet {
            Log.info("access \(key) → \(handle)")
        }
        return handle
    }

    // ios 26.x wants a different flag value when the target is an app group.
    private static func needsAlternateFlags(for path: String) -> Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
            && path.contains("/var/mobile/Containers/Shared/AppGroup")
    }

    private func touchLocked(_ key: String) {
        guard handles[key] != nil else { return }
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func evictIfNeededLocked() {
        while handles.count >= limit {
            guard let oldest = order.first(where: { !protectedKeys.contains($0) }) else { break }
            releaseLocked(oldest)
        }
    }

    private func releaseLocked(_ key: String, quiet: Bool = false) {
        order.removeAll { $0 == key }
        guard let handle = handles.removeValue(forKey: key) else { return }
        if nativeKeys.remove(key) == nil {
            worse_query_release(handle)
        }
        if !quiet {
            Log.info("release \(key)")
        }
    }
}
