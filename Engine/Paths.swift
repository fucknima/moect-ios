//
//  Paths.swift
//  Moect
//

import Foundation

enum PathTool {
    // /var is a symlink to /private/var on iOS. Container queries work with
    // either, but a stable key keeps the handle cache honest.
    static func canonical(_ path: String) -> String {
        var result = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "/" }
        if result == "/var" {
            result = "/private/var"
        } else if result.hasPrefix("/var/") {
            result = "/private" + result
        }
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    static func parent(of path: String) -> String {
        let canonicalPath = canonical(path)
        guard canonicalPath != "/" else { return "/" }
        let parent = (canonicalPath as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    static func name(of path: String) -> String {
        let name = (canonical(path) as NSString).lastPathComponent
        return name.isEmpty ? "/" : name
    }

    static func isDescendant(_ path: String, of parent: String) -> Bool {
        let p = canonical(path)
        let root = canonical(parent)
        return p == root || p.hasPrefix(root + "/")
    }

    static func join(_ base: String, _ child: String) -> String {
        if base.isEmpty { return child }
        if child.isEmpty { return base }
        var b = base
        while b.hasSuffix("/") && b.count > 1 { b.removeLast() }
        var c = child
        while c.hasPrefix("/") { c.removeFirst() }
        return b + "/" + c
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    static func existsDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    static func fileSize(_ path: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func short(_ path: String, keep: Int = 3) -> String {
        let parts = canonical(path).split(separator: "/").map(String.init)
        guard parts.count > keep else { return "/" + parts.joined(separator: "/") }
        return "…/" + parts.suffix(keep).joined(separator: "/")
    }
}

enum Format {
    static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter
    }()

    static func bytes(_ count: Int64) -> String {
        if count < 0 { return "—" }
        return byteFormatter.string(fromByteCount: count)
    }

    static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static let timeOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let dayStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dateTime.string(from: date)
    }

    static func relativeDate(_ date: Date?) -> String {
        guard let date else { return "" }
        let now = Date()
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return timeOnly.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "昨天 " + timeOnly.string(from: date)
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            let f = DateFormatter()
            f.dateFormat = "M月d日"
            return f.string(from: date)
        }
        return dayStamp.string(from: date)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func folderName(_ raw: String, maxLength: Int = 48) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        var out = raw.components(separatedBy: bad).joined(separator: "_")
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix(".") { out.removeFirst() }
        if out.isEmpty { out = "未命名" }
        if out.count > maxLength {
            out = String(out.prefix(maxLength))
        }
        return out
    }
}

func MD5Hex(_ string: String) -> String {
    return md5Hex(Data(string.utf8))
}
