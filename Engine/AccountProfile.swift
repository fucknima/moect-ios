//
//  AccountProfile.swift
//  Moect
//
//  Reads the current user's identity from Documents/<hash>/mmsetting.archive
//  (an NSKeyedArchiver binary plist) and the WeChat version from
//  Library/Preferences/com.tencent.xin.plist.
//

import Foundation

struct AccountProfile: Equatable {
    var wxid: String?
    var nickname: String?
    var alias: String?
    var avatarURL: String?
}

enum AccountProfileReader {
    static func readProfile(documentsPath: String) -> AccountProfile {
        var profile = readLegacyProfile(documentsPath: documentsPath)
        if profile.wxid == nil || profile.nickname == nil || profile.alias == nil || profile.avatarURL == nil {
            if let mmkv = readMMKVProfile(documentsPath: documentsPath) {
                if profile.wxid == nil { profile.wxid = mmkv.wxid }
                if profile.nickname == nil { profile.nickname = mmkv.nickname }
                if profile.alias == nil { profile.alias = mmkv.alias }
                if profile.avatarURL == nil { profile.avatarURL = mmkv.avatarURL }
            }
        }
        return profile
    }

    private static func readLegacyProfile(documentsPath: String) -> AccountProfile {
        var profile = AccountProfile()
        let path = PathTool.join(documentsPath, "mmsetting.archive")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else {
            return profile
        }
        guard let root = BinaryPlist.parse(data) as? [String: Any],
              let objects = root["$objects"] as? [Any],
              let top = root["$top"] as? [String: Any],
              let rootRef = top["root"] as? BplistUID else {
            return profile
        }
        let resolved = resolve(rootRef, objects: objects, depth: 0)
        guard let main = resolved as? [String: Any] else { return profile }

        profile.wxid = stringValue(main["UsrName"])
        profile.nickname = stringValue(main["NickName"])
        profile.alias = stringValue(main["AliasName"])

        if let setting = main["new_dicsetting"] as? [String: Any] {
            profile.avatarURL = stringValue(setting["headimgurl"]) ?? stringValue(setting["headhdimgurl"])
        }
        return profile
    }

    // Newer WeChat (8.0.x) keeps the account profile in MMKV:
    //   Documents/MMappedKV/mmsetting.archive.<usrName>
    // Keys: 86 = UsrName, 87 = WxName/alias, 88 = DisplayName (nickname),
    // headimgurl / headhdimgurl = avatar URLs.
    private static func readMMKVProfile(documentsPath: String) -> AccountProfile? {
        let folderHash = PathTool.name(of: documentsPath)
        let docsRoot = PathTool.parent(of: documentsPath)
        let mmkvRoot = PathTool.join(docsRoot, "MMappedKV")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: mmkvRoot) else { return nil }
        let prefix = "mmsetting.archive."
        var parsed: [(name: String, profile: AccountProfile)] = []
        for entry in entries.sorted() where entry.hasPrefix(prefix) && !entry.hasSuffix(".crc") {
            let name = String(entry.dropFirst(prefix.count))
            guard !name.isEmpty else { continue }
            let path = PathTool.join(mmkvRoot, entry)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
                  let fields = parseMMKV(data) else { continue }
            var profile = AccountProfile()
            profile.wxid = fields["86"] ?? (name.hasPrefix("wxid_") ? name : nil)
            profile.alias = fields["87"]
            profile.nickname = fields["88"]
            profile.avatarURL = fields["headhdimgurl"] ?? fields["headimgurl"]
            for (key, value) in fields {
                switch key.lowercased() {
                case "usrname", "username", "user_name":
                    if profile.wxid == nil { profile.wxid = value }
                case "nickname", "displayname":
                    if profile.nickname == nil { profile.nickname = value }
                case "aliasname", "wxname":
                    if profile.alias == nil { profile.alias = value }
                default: break
                }
            }
            if profile.wxid == nil, !name.isEmpty { profile.wxid = name }
            parsed.append((name, profile))
        }
        guard !parsed.isEmpty else { return nil }
        for item in parsed where md5Hex(item.name) == folderHash { return item.profile }
        for item in parsed {
            if let wxid = item.profile.wxid, md5Hex(wxid) == folderHash { return item.profile }
        }
        if parsed.count == 1 { return parsed[0].profile }
        return parsed.first?.profile
    }

    private static func parseMMKV(_ data: Data) -> [String: String]? {
        let bytes = [UInt8](data)
        guard bytes.count > 8 else { return nil }
        let declared = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        var end = bytes.count
        if declared > 0, declared + 4 <= bytes.count { end = declared + 4 }

        func readVarint(_ p: inout Int, _ limit: Int) -> Int? {
            var result = 0
            var shift = 0
            while p < limit, shift <= 28 {
                let b = Int(bytes[p])
                p += 1
                result |= (b & 0x7F) << shift
                if b & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        var pos = 8
        var out: [String: String] = [:]
        while pos < end {
            guard let keyLen = readVarint(&pos, end), keyLen > 0, keyLen <= 4096, pos + keyLen <= end else { break }
            let key = String(decoding: bytes[pos..<(pos + keyLen)], as: UTF8.self)
            pos += keyLen
            guard let valueLen = readVarint(&pos, end), valueLen > 0, pos + valueLen <= end else { break }
            let valueStart = pos
            var innerPos = pos
            if let payloadLen = readVarint(&innerPos, valueStart + valueLen),
               payloadLen >= 0, innerPos + payloadLen <= valueStart + valueLen {
                let raw = bytes[innerPos..<(innerPos + payloadLen)]
                out[key] = String(decoding: raw, as: UTF8.self)
            }
            pos = valueStart + valueLen
        }
        return out.isEmpty ? nil : out
    }

    static func readWechatVersion(containerPath: String) -> String? {
        let path = PathTool.join(containerPath, "Library/Preferences/com.tencent.xin.plist")
        guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
        if let versions = dict["prevStartupVersions"] as? [String], let last = versions.last {
            return last
        }
        if let version = dict["CFBundleShortVersionString"] as? String {
            return version
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty { return string }
        return nil
    }

    private static func resolve(_ value: Any, objects: [Any], depth: Int) -> Any? {
        guard depth < 16 else { return nil }
        if let uid = value as? BplistUID {
            guard uid.index >= 0, uid.index < objects.count else { return nil }
            return resolve(objects[uid.index], objects: objects, depth: depth + 1)
        }
        if let dict = value as? [String: Any] {
            if let keys = dict["NS.keys"] as? [Any], let vals = dict["NS.objects"] as? [Any] {
                var out: [String: Any] = [:]
                for (key, val) in zip(keys, vals) {
                    guard let keyString = resolve(key, objects: objects, depth: depth + 1) as? String else { continue }
                    out[keyString] = resolve(val, objects: objects, depth: depth + 1)
                }
                return out
            }
            var out: [String: Any] = [:]
            for (key, val) in dict {
                out[key] = resolve(val, objects: objects, depth: depth + 1)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { resolve($0, objects: objects, depth: depth + 1) ?? NSNull() }
        }
        return value
    }
}
