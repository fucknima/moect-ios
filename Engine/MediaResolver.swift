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
    static func avatarPath(documentsPath: String, accountHash: String, shareRoot: String?, contactHash: String) -> String? {
        var candidates: [String] = []
        if let shareRoot {
            candidates.append(PathTool.join(shareRoot, "\(accountHash)/session/headImg/\(contactHash).pic"))
            candidates.append(PathTool.join(shareRoot, "session/headImg/\(contactHash).pic"))
            candidates.append(PathTool.join(shareRoot, "\(contactHash).pic"))
        }
        candidates.append(PathTool.join(documentsPath, "session/headImg/\(contactHash).pic"))
        candidates.append(PathTool.join(documentsPath, "headImg/\(contactHash).pic"))
        for path in candidates where PathTool.exists(path) && PathTool.fileSize(path) > 0 {
            return path
        }
        return nil
    }

    private func firstExisting(_ candidates: [String]) -> String? {
        for path in candidates where PathTool.exists(path) && PathTool.fileSize(path) > 0 {
            return path
        }
        return nil
    }
}
