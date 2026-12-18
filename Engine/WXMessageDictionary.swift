//
//  WXMessageDictionary.swift
//  Moect
//
//  iOS WeChat compresses long chat bodies with WCDB's ZSTD dictionary mode
//  (WCDB_CT_Message = 2, dictionary id 5; brand messages use 3). The
//  dictionaries are not in the data container; they ship inside WeChat.app as
//  BrandDict/BrandExtDict/NewBrandDict/NewBrandExtDict/MsgDict.zstd, each
//  wrapped as AES-256-CBC(PKCS7, zero IV, key = ASCII bytes of md5("WCKey"))
//  around a plain zstd frame whose payload is the trained dictionary. We try
//  to read those from the app bundle through hotd0g and keep unpacked copies
//  by dictionary id; the user can also import a raw MsgDict.zstd from
//  Settings.
//

import Foundation

final class WXMessageDictionary {
    static let shared = WXMessageDictionary()

    static let dictMagic: [UInt8] = [0x37, 0xA4, 0x30, 0xEC]
    private static let keyString = "WCKey"

    private let lock = NSLock()
    private var dicts: [UInt32: Data] = [:]
    private var didLoad = false
    private var lastError: String?
    private var lastStatus: String = "未加载"
    private var lastTried = false
    private var inodeHandles: [Int64] = []

    private init() {}

    var rootURL: URL {
        AppSettings.documentsURL.appendingPathComponent("Moect", isDirectory: true)
    }

    var dictsDir: URL {
        rootURL.appendingPathComponent("dicts", isDirectory: true)
    }

    var legacyCacheURL: URL {
        rootURL.appendingPathComponent("msgdict.bin", isDirectory: false)
    }

    var statusText: String {
        lock.lock()
        defer { lock.unlock() }
        return lastStatus
    }

    // MARK: - Public

    /// Dictionary for a zstd frame's dictionary id; nil when not available.
    func dictionary(for id: UInt32) -> Data? {
        loadIfNeeded()
        lock.lock()
        let value = dicts[id]
        lock.unlock()
        return value
    }

    /// Preferred dictionary (id 5 = MsgDict), or any loaded one.
    func dictionary() -> Data? {
        loadIfNeeded()
        lock.lock()
        let value = dicts[5] ?? dicts.values.first
        lock.unlock()
        return value
    }

    private func loadIfNeeded() {
        lock.lock()
        if didLoad {
            lock.unlock()
            return
        }
        didLoad = true
        lock.unlock()

        var loaded: [UInt32: Data] = [:]
        let fm = FileManager.default
        // New layout: dicts/dict_<id>.bin
        if let entries = try? fm.contentsOfDirectory(atPath: dictsDir.path) {
            for name in entries where name.hasPrefix("dict_") && name.hasSuffix(".bin") {
                let idText = String(name.dropFirst(5).dropLast(4))
                guard let id = UInt32(idText) else { continue }
                let url = dictsDir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url), let found = dictionaryID(data), dictionaryIntact(data) else { continue }
                loaded[found == id ? id : found] = data
            }
        }
        // Legacy single cache file (id 5).
        if loaded[5] == nil, let data = try? Data(contentsOf: legacyCacheURL), dictionaryIntact(data), let id = dictionaryID(data) {
            loaded[id] = data
        }
        // Built-in dictionary shipped with the app (from WeChat.app/MsgDict.zstd).
        // A dictionary the user imported later (same id) wins over the built-in
        // copy; a stale copy of an older built-in dictionary gets replaced when
        // the app ships a new one.
        var bundled = false
        var bundledData: Data?
        if let url = Bundle.main.url(forResource: "msgdict_5", withExtension: "bin"),
           let data = try? Data(contentsOf: url),
           dictionaryIntact(data), dictionaryID(data) != nil {
            bundledData = data
        } else if let url = Bundle.main.url(forResource: "MsgDict", withExtension: "zstd"),
                  let raw = try? Data(contentsOf: url), let data = unwrap(raw), dictionaryIntact(data) {
            bundledData = data
        }
        if let bundledData, let id = dictionaryID(bundledData) {
            let defaultsKey = "Moect.bundledDictMD5"
            let oldBundledMD5 = UserDefaults.standard.string(forKey: defaultsKey)
            let cachedMD5 = loaded[id].map { md5Hex($0) }
            if loaded[id] == nil || cachedMD5 == oldBundledMD5 {
                loaded[id] = bundledData
                bundled = true
            }
            UserDefaults.standard.set(md5Hex(bundledData), forKey: defaultsKey)
        }

        lock.lock()
        dicts = loaded
        if !loaded.isEmpty {
            let ids = loaded.keys.sorted().map(String.init).joined(separator: ",")
            let prefix = bundled ? "内置字典" : "已加载字典"
            lastStatus = "\(prefix) id \(ids)（\(loaded[5]?.count ?? loaded.values.first?.count ?? 0) 字节）"
        }
        lock.unlock()
        if !loaded.isEmpty {
            Log.info("msgdict: loaded dictionaries ids=\(loaded.keys.sorted()) bundled=\(bundled) id5=\(dictionaryID(loaded[5] ?? Data()) ?? 0) md5=\(loaded[5].map { md5Hex($0) } ?? "")")
        }
    }

    /// Locate and unpack dictionaries from WeChat.app (needs hotd0g reach to
    /// the bundle container), plus cheap fallbacks.
    @discardableResult
    func prepare(containerPath: String?, shareRoot: String?) -> Data? {
        if dictionary() != nil { return dictionary() }
        lock.lock()
        if lastTried {
            lock.unlock()
            return nil
        }
        lastTried = true
        lock.unlock()

        var problems: [String] = []
        var candidates = bundleDictionaryCandidates(problems: &problems)
        if let containerPath {
            for rel in ["Library/WechatPrivate/MsgDict.zstd", "Library/MsgDict.zstd"] {
                let path = PathTool.join(containerPath, rel)
                if PathTool.exists(path) { candidates.append(path) }
            }
        }
        if let shareRoot {
            for rel in ["MsgDict.zstd", "../MsgDict.zstd"] {
                let path = PathTool.join(shareRoot, rel)
                if PathTool.exists(path) { candidates.append(path) }
            }
        }
        // Last resort: look for dictionary-named files in the readable trees.
        var searchRoots: [String] = []
        if let containerPath {
            searchRoots.append(PathTool.join(containerPath, "Library"))
            searchRoots.append(PathTool.join(containerPath, "Documents"))
        }
        if let shareRoot { searchRoots.append(shareRoot) }
        candidates.append(contentsOf: findDictionaryFiles(under: searchRoots))

        var installed: [UInt32: Data] = [:]
        var seen = Set<String>()
        for path in candidates where !seen.contains(path) {
            seen.insert(path)
            let raw: Data
            do {
                raw = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            } catch {
                problems.append("读取失败 \(PathTool.name(of: path))：\(error.localizedDescription)")
                continue
            }
            Log.info("msgdict: candidate \(PathTool.name(of: path)) bytes=\(raw.count)")
            if let dict = unwrap(raw), let id = dictionaryID(dict), id != 0 {
                if save(dict, id: id) {
                    installed[id] = dict
                    Log.info("msgdict: installed id=\(id) bytes=\(dict.count) md5=\(md5Hex(dict)) source=\(PathTool.name(of: path))")
                } else {
                    problems.append("无法保存 \(PathTool.name(of: path))")
                }
            } else {
                problems.append("\(PathTool.name(of: path)) 解包失败")
                Log.info("msgdict: unwrap failed for \(PathTool.name(of: path)) head=\(hexHead(raw))")
            }
        }

        lock.lock()
        if !installed.isEmpty {
            for (id, data) in installed { dicts[id] = data }
            let ids = dicts.keys.sorted().map(String.init).joined(separator: ",")
            lastStatus = "已加载字典 id \(ids)（\(dicts[5]?.count ?? installed.values.first?.count ?? 0) 字节）"
            lock.unlock()
            WCHotd0gClearBackoff()
            return dicts[5] ?? installed.values.first
        }
        let reason = problems.isEmpty ? "没找到 MsgDict.zstd" : problems.joined(separator: "；")
        lastError = reason
        lastStatus = "未加载（\(reason)）"
        lock.unlock()
        WCHotd0gClearBackoff()
        Log.info("msgdict: unavailable: \(reason)")
        return nil
    }

    /// Manual import (Settings): accepts MsgDict.zstd as shipped or an already
    /// unwrapped dictionary. Saves it under its dictionary id.
    @discardableResult
    func importFile(at url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let raw = try? Data(contentsOf: url) else {
            return "读取所选文件失败"
        }
        guard let dict = unwrap(raw), let id = dictionaryID(dict), id != 0 else {
            return "无法识别：请选择微信 IPA 里的 Payload/WeChat.app/MsgDict.zstd"
        }
        guard save(dict, id: id) else { return "字典解包成功但写入失败" }
        lock.lock()
        dicts[id] = dict
        didLoad = true
        lastTried = true
        let ids = dicts.keys.sorted().map(String.init).joined(separator: ",")
        lastStatus = "已导入字典 id \(id)（\(dict.count) 字节）；当前 id \(ids)"
        lock.unlock()
        Log.info("msgdict: imported id=\(id) bytes=\(dict.count) md5=\(md5Hex(dict))")
        return lastStatus
    }

    // MARK: - Unwrap

    /// Accepts the wrapped resource, a plain zstd frame, or the raw dictionary.
    func unwrap(_ raw: Data) -> Data? {
        if dictionaryIntact(raw) { return raw }
        if ZstdCodec.isZstd(raw) {
            if let out = ZstdCodec.decompress(raw), dictionaryIntact(out) { return out }
        }
        // *.zstd resource: AES-256-CBC / PKCS7 with key = ASCII md5("WCKey").
        let key = Data(md5Hex(Self.keyString).utf8)
        let iv = Data(count: 16)
        if let dec = ZstdCodec.aesDecrypt(raw, key: key, iv: iv) {
            if dictionaryIntact(dec) { return dec }
            if ZstdCodec.isZstd(dec), let out = ZstdCodec.decompress(dec), dictionaryIntact(out) { return out }
            if let out = ZstdCodec.decompress(dec), dictionaryIntact(out) { return out }
        }
        return nil
    }

    private func dictionaryIntact(_ data: Data) -> Bool {
        data.count >= 8 && Array(data.prefix(4)) == Self.dictMagic
    }

    func dictionaryID(in data: Data) -> UInt32? {
        dictionaryID(data)
    }

    private func dictionaryID(_ data: Data) -> UInt32? {
        guard dictionaryIntact(data) else { return nil }
        let bytes = [UInt8](data.prefix(8))
        return UInt32(bytes[4]) | (UInt32(bytes[5]) << 8) | (UInt32(bytes[6]) << 16) | (UInt32(bytes[7]) << 24)
    }

    private func hexHead(_ data: Data, count: Int = 16) -> String {
        data.prefix(count).map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    // MARK: - Persistence

    private func save(_ dict: Data, id: UInt32) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dictsDir, withIntermediateDirectories: true)
            let url = dictsDir.appendingPathComponent("dict_\(id).bin")
            try dict.write(to: url, options: .atomic)
            if id == 5 {
                try? dict.write(to: legacyCacheURL, options: .atomic)
            }
            return true
        } catch {
            Log.error("msgdict: save failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Bundle discovery

    private func findDictionaryFiles(under roots: [String]) -> [String] {
        let fm = FileManager.default
        var results: [String] = []
        let skip: Set<String> = ["img", "audio", "video", "opendata", "stickers", "emoticon",
                                 "emoticon1", "emoji", "weapp", "sandbox", "snapshots", "exports",
                                 "tmp", "db", "fts", "session", "message", "backup"]
        func walk(_ dir: String, depth: Int) {
            guard depth <= 3, results.count < 12 else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for entry in entries {
                guard results.count < 12 else { return }
                let lower = entry.lowercased()
                let p = PathTool.join(dir, entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if skip.contains(lower) || lower.hasSuffix(".cache") { continue }
                    if depth < 2 { walk(p, depth: depth + 1) }
                } else if lower.hasSuffix(".zstd") || lower.contains("msgdict") {
                    results.append(p)
                }
            }
        }
        for root in roots { walk(root, depth: 0) }
        if !results.isEmpty { Log.info("msgdict: tree search found \(results.count) candidate(s)") }
        return results
    }

    private func dictionaryFileNames(inApp appPath: String) -> [String] {
        let names = ["MsgDict.zstd", "BrandDict.zstd", "BrandExtDict.zstd",
                     "NewBrandDict.zstd", "NewBrandExtDict.zstd"]
        var out: [String] = []
        for name in names {
            let p = PathTool.join(appPath, name)
            if PathTool.exists(p) { out.append(p) }
        }
        if out.isEmpty {
            // Unknown renamed resource: accept any *.zstd in the app root that
            // unwraps to a valid dictionary.
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: appPath) {
                for entry in entries where entry.lowercased().hasSuffix(".zstd") {
                    out.append(PathTool.join(appPath, entry))
                }
            }
        }
        return out
    }

    private func bundleDictionaryCandidates(problems: inout [String]) -> [String] {
        let roots = [
            "/private/var/mobile/Containers/Bundle/Application",
            "/private/var/containers/Bundle/Application",
        ]
        let broker = SandboxBroker.shared
        var results: [String] = []

        for root in roots {
            var entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            if entries.isEmpty {
                // Ask hotd0g for the bundle root itself (reach was extended to
                // /private/var/containers/Bundle/Application in WCHotd0g.m).
                // A failed grant sets a 60s backoff; clear it so the next root
                // (and later avatar grants) still get a real attempt.
                WCHotd0gClearBackoff()
                if (try? broker.access(root, quiet: true)) != nil {
                    entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
                }
                WCHotd0gClearBackoff()
            }
            if entries.isEmpty {
                var method: NSString?
                let handle = WCHotd0gGrantByInode(root, &method)
                if handle >= 0 {
                    inodeHandles.append(handle)
                    entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
                    Log.info("msgdict: bundle root inode grant ok entries=\(entries.count)")
                } else {
                    let detail = method.map { String(describing: $0) } ?? "no detail"
                    Log.info("msgdict: bundle root inode grant failed: \(detail)")
                }
            }
            Log.info("msgdict: bundle root \(root) entries=\(entries.count)")
            if entries.isEmpty {
                problems.append("\(root) 不可列举")
                continue
            }
            for entry in entries {
                let dir = PathTool.join(root, entry)
                let children = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                let apps = children.filter { $0.hasSuffix(".app") }
                for appName in apps {
                    let lower = appName.lowercased()
                    let looksWeChat = lower.contains("wechat") || appName.contains("微信")
                    if !looksWeChat {
                        continue
                    }
                    let appPath = PathTool.join(dir, appName)
                    do {
                        _ = try broker.ensureAccess(appPath, probe: PathTool.join(appPath, "Info.plist"), retries: 2)
                    } catch {
                        var inodeMethod: NSString?
                        let handle = WCHotd0gGrantByInode(appPath, &inodeMethod)
                        if handle >= 0 {
                            inodeHandles.append(handle)
                            Log.info("msgdict: app inode grant ok \(appName) handle=\(handle)")
                        } else {
                            let detail = inodeMethod.map { String(describing: $0) } ?? error.localizedDescription
                            problems.append("授权 \(appName) 失败：\(detail)")
                            continue
                        }
                    }
                    if let plistData = try? Data(contentsOf: URL(fileURLWithPath: PathTool.join(appPath, "Info.plist"))),
                       let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
                       let plist = object as? [String: Any],
                       let bundleID = plist["CFBundleIdentifier"] as? String,
                       bundleID != WeChatLocator.wechatBundleID {
                        Log.info("msgdict: skip \(appName) bundle=\(bundleID)")
                        continue
                    }
                    results.append(contentsOf: dictionaryFileNames(inApp: appPath))
                }
            }
        }

        if results.isEmpty {
            if let bundlePath = WCHWeChatBundlePath() {
                Log.info("msgdict: LSApplicationWorkspace path=\(PathTool.short(bundlePath))")
                let infoPath = PathTool.join(bundlePath, "Info.plist")
                var readable = (try? Data(contentsOf: URL(fileURLWithPath: infoPath))) != nil
                if !readable {
                    WCHotd0gClearBackoff()
                    _ = try? broker.ensureAccess(bundlePath, probe: infoPath, retries: 1)
                    WCHotd0gClearBackoff()
                    readable = (try? Data(contentsOf: URL(fileURLWithPath: infoPath))) != nil
                }
                if !readable {
                    var method: NSString?
                    let handle = WCHotd0gGrantByInode(bundlePath, &method)
                    if handle >= 0 {
                        inodeHandles.append(handle)
                        Log.info("msgdict: inode grant ok (handle=\(handle))")
                        readable = (try? Data(contentsOf: URL(fileURLWithPath: infoPath))) != nil
                    } else {
                        let detail = method.map { String(describing: $0) } ?? "no detail"
                        problems.append("WeChat.app inode 授权失败：\(detail)")
                    }
                }
                var bundleIDOK = true
                if readable, let plistData = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
                   let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
                   let plist = object as? [String: Any],
                   let bundleID = plist["CFBundleIdentifier"] as? String {
                    bundleIDOK = (bundleID == WeChatLocator.wechatBundleID)
                    Log.info("msgdict: LS bundle id=\(bundleID) readable=\(readable)")
                } else {
                    Log.info("msgdict: LS bundle Info.plist readable=\(readable)")
                }
                if bundleIDOK {
                    let found = dictionaryFileNames(inApp: bundlePath)
                    if found.isEmpty {
                        // Even if the directory is not listable, try the known names.
                        for name in ["MsgDict.zstd", "BrandDict.zstd", "NewBrandDict.zstd"] {
                            results.append(PathTool.join(bundlePath, name))
                        }
                    } else {
                        results.append(contentsOf: found)
                    }
                }
            } else if problems.isEmpty {
                problems.append("bundle 中没有 WeChat.app/MsgDict.zstd")
            }
        }
        return results
    }
}
