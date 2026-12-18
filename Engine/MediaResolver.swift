//
//  MediaResolver.swift
//  Moect
//
//  WeChat iOS keeps media inside Documents/<accountHash>/ by chat hash and
//  message id:
//    Img/<chatHash>/<id>.pic / .pic_hd / .pic_thum
//    Audio/<chatHash>/<id>.aud
//    Video/<chatHash>/<id>.mp4 / _raw.mp4 / .video_thum
//    OpenData/<chatHash>/<id>.pic_thum
//  Avatars live in the WeChat App Group's share/<accountHash>/session/headImg.
//

import Foundation

struct MediaResolver {
    let documentsPath: String
    let accountHash: String
    let shareRoot: String?
    let chatHash: String
    let messageId: Int64

    init(documentsPath: String, accountHash: String, shareRoot: String?, chatHash: String, messageId: Int64) {
        self.documentsPath = documentsPath
        self.accountHash = accountHash
        self.shareRoot = shareRoot
        self.chatHash = chatHash
        self.messageId = messageId
    }

    private var base: String {
        PathTool.join(documentsPath, "Img/\(chatHash)/\(messageId)")
    }

    func imageFiles() -> (full: String?, thumb: String?) {
        let b = base
        let full = firstExisting([b + ".pic_hd", b + ".pic", b + ".pic_thum"])
        let thumb = firstExisting([b + ".pic_thum", b + ".pic"])
        return (full, thumb)
    }

    func voiceFile() -> String? {
        firstExisting([
            PathTool.join(documentsPath, "Audio/\(chatHash)/\(messageId).aud"),
            PathTool.join(documentsPath, "Audio/\(chatHash)/\(messageId).silk"),
            PathTool.join(documentsPath, "Audio/\(chatHash)/\(messageId).amr"),
        ])
    }

    func videoFiles() -> (video: String?, raw: String?, thumb: String?) {
        let stem = PathTool.join(documentsPath, "Video/\(chatHash)/\(messageId)")
        let video = firstExisting([stem + ".mp4", stem + "_raw.mp4"])
        let raw = firstExisting([stem + "_raw.mp4"])
        let thumb = firstExisting([stem + ".video_thum", stem + ".video_thum.jpg"])
        return (video, raw, thumb)
    }

    func openDataThumb() -> String? {
        firstExisting([
            PathTool.join(documentsPath, "OpenData/\(chatHash)/\(messageId).pic_thum"),
            PathTool.join(documentsPath, "OpenData/\(chatHash)/\(messageId).pic"),
        ])
    }

    func appIconPath(appId: String?) -> String? {
        guard let appId, !appId.isEmpty else { return nil }
        let safe = appId.replacingOccurrences(of: "/", with: "_")
        return firstExisting([PathTool.join(documentsPath, "appicon/\(safe).png")])
    }

    /// Avatar for a contact hash. Tries both the App Group share tree and
    /// the account's own session/headImg folder.
    static func avatarPath(documentsPath: String, accountHash: String, shareRoot: String?,
                           contactHash: String, contactName: String? = nil) -> String? {
        let containerPath = PathTool.parent(of: PathTool.parent(of: documentsPath))
        return AvatarResolver.shared.avatar(contactHash: contactHash,
                                            documentsPath: documentsPath,
                                            accountHash: accountHash,
                                            shareRoot: shareRoot,
                                            containerPath: containerPath,
                                            contactName: contactName)
    }

    var containerPath: String {
        PathTool.parent(of: PathTool.parent(of: documentsPath))
    }

    /// Local file for an app-message attachment (type 49 / appmsg type 6).
    /// WeChat keeps downloaded files under OpenData/<chatHash>/<MesLocalID>
    /// either as a single file or as a directory holding the named file.
    func fileAttachment() -> String? {
        let openData = PathTool.join(documentsPath, "OpenData/\(chatHash)")
        let direct = PathTool.join(openData, "\(messageId)")
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: direct, isDirectory: &isDir) {
            if !isDir.boolValue {
                if PathTool.fileSize(direct) > 0 { return direct }
            } else if let inside = firstRegularFile(in: direct, depth: 0) {
                return inside
            }
        }
        for suffix in [".file", ".dat", ".zip", ".pdf"] {
            let p = direct + suffix
            if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue, PathTool.fileSize(p) > 0 {
                return p
            }
        }
        if let entries = try? fm.contentsOfDirectory(atPath: openData) {
            for entry in entries.sorted() where entry.hasPrefix("\(messageId)") {
                let lower = entry.lowercased()
                if lower.hasSuffix(".pic") || lower.hasSuffix(".pic_thum") || lower.hasSuffix(".pic_hd") { continue }
                let p = PathTool.join(openData, entry)
                if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue, PathTool.fileSize(p) > 0 {
                    return p
                }
            }
        }
        return nil
    }

    private func firstRegularFile(in dir: String, depth: Int) -> String? {
        guard depth <= 2 else { return nil }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        var subdirs: [String] = []
        for entry in entries.sorted() {
            let p = PathTool.join(dir, entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                subdirs.append(p)
            } else if PathTool.fileSize(p) > 0 {
                return p
            }
        }
        for sub in subdirs {
            if let found = firstRegularFile(in: sub, depth: depth + 1) { return found }
        }
        return nil
    }

    func stickerFile(md5: String?) -> String? {
        guard let md5, md5.count == 32 else {
            StickerResolver.shared.noteMissingMD5()
            return nil
        }
        return StickerResolver.shared.sticker(md5: md5, containerPath: containerPath)
    }

    private func firstExisting(_ candidates: [String]) -> String? {
        for path in candidates where PathTool.exists(path) && PathTool.fileSize(path) > 0 {
            return path
        }
        return nil
    }
}
