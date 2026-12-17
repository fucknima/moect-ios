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
