//
//  WeChatModels.swift
//  Moect
//

import Foundation

// MARK: - Account

struct WeChatAccount: Identifiable, Hashable {
    let id: String              // unique across WeChat containers: "<containerTag>-<folderHash>"
    let containerTag: String    // first 8 chars of the WeChat container UUID
    let folderHash: String      // folder name under Documents/ (32-hex hash)
    let documentsPath: String   // .../Documents/<folderHash>
    let containerPath: String   // .../Data/Application/<UUID>
    var wxid: String?
    var nickname: String?
    var aliasName: String?
    var avatarURL: String?
    var wechatVersion: String?
    var dbPath: String          // .../DB/MM.sqlite
    var contactDBPath: String?  // .../DB/WCDB_Contact.sqlite
    var sessionDBPath: String?  // .../session/session.db
    var isPlainDatabase: Bool

    var displayName: String {
        if let nickname, !nickname.isEmpty { return nickname }
        if let aliasName, !aliasName.isEmpty { return aliasName }
        if let wxid, !wxid.isEmpty { return wxid }
        return folderHash
    }

    var secondaryLine: String {
        var parts: [String] = []
        if let wxid, !wxid.isEmpty { parts.append(wxid) }
        if let aliasName, !aliasName.isEmpty, aliasName != wxid { parts.append("微信号 \(aliasName)") }
        if let wechatVersion, !wechatVersion.isEmpty { parts.append("微信 \(wechatVersion)") }
        if !containerTag.isEmpty { parts.append("容器 \(containerTag)") }
        if !isPlainDatabase { parts.append("数据库已加密") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Contact

struct Contact: Hashable {
    let usrName: String
    var remark: String = ""
    var nickName: String = ""
    var alias: String = ""
    var avatarURL: String?
    var members: [String: String] = [:]   // group member usrName -> display name

    var hash: String { md5Hex(usrName) }
    var isGroup: Bool { usrName.hasSuffix("@chatroom") || usrName.hasSuffix("@im.chatroom") }
    var isOfficial: Bool {
        usrName.hasPrefix("gh_") || usrName == "brandsessionholder" || usrName == "newsapp"
            || usrName == "weixin" || usrName == "notification_messages"
    }

    var displayName: String {
        if !remark.isEmpty { return remark }
        if !nickName.isEmpty { return nickName }
        if !alias.isEmpty { return alias }
        return usrName
    }
}

// MARK: - Session

struct ChatSession: Identifiable, Hashable {
    let id: String              // usrName
    let usrName: String
    let hash: String            // md5(usrName)
    let displayName: String
    let isGroup: Bool
    let isOfficial: Bool
    let lastTime: Date?
    let lastText: String
    let unread: Int
    let messageCount: Int
    let members: [String: String]
    let avatarPath: String?

    var secondary: String {
        if isGroup { return "群聊" }
        if isOfficial { return "公众号" }
        return usrName
    }
}

// MARK: - Message

enum MessageKind: String {
    case text
    case image
    case voice
    case video
    case emoji
    case location
    case card
    case link
    case file
    case music
    case miniProgram
    case channels
    case quote
    case forward
    case redPacket
    case transfer
    case call
    case system
    case notice
    case other

    var symbol: String {
        switch self {
        case .text: return "text.bubble"
        case .image: return "photo"
        case .voice: return "waveform"
        case .video: return "video"
        case .emoji: return "face.smiling"
        case .location: return "map"
        case .card: return "person.crop.rectangle"
        case .link: return "link"
        case .file: return "doc"
        case .music: return "music.note"
        case .miniProgram: return "square.grid.2x2"
        case .channels: return "play.rectangle"
        case .quote: return "arrowshape.turn.up.left"
        case .forward: return "arrowshape.turn.up.right"
        case .redPacket: return "redpacket"
        case .transfer: return "yensign.circle"
        case .call: return "phone"
        case .system: return "info.circle"
        case .notice: return "bell"
        case .other: return "ellipsis.bubble"
        }
    }
}

struct ChatMessage: Identifiable, Hashable {
    let id: Int64               // MesLocalID
    let serverId: Int64
    let time: Date
    let rawType: Int
    let kind: MessageKind
    let isOutgoing: Bool
    let senderId: String?
    let senderName: String
    let text: String            // main display text / caption
    let title: String?          // app message title
    let subtitle: String?       // description, quote source, transfer status...
    let linkURL: String?
    let imagePath: String?      // full-res source image path (WeChat container)
    let thumbPath: String?      // thumbnail path
    let mediaPath: String?      // voice / video / file path
    let voiceSeconds: Int?
    let appType: Int?
    let rawContent: String
}

// MARK: - Export

struct ExportOptions: Equatable {
    var format: ExportFormat = .html
    var startDate: Date?
    var endDate: Date?
    var includeImages = true
    var includeVideos = true
    var includeVoices = true
    var includeAvatars = true
    var includeStickers = true
    var packageZip = true

    var hasDateFilter: Bool { startDate != nil || endDate != nil }

    func includes(_ date: Date) -> Bool {
        if let startDate, date < startDate { return false }
        if let endDate, date > endDate { return false }
        return true
    }
}

enum JobState: String, Codable {
    case queued
    case running
    case finished
    case failed
}

struct ExportJob: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var format: ExportFormat
    var sessionCount: Int
    var createdAt: Date
    var state: JobState
    var progress: Double
    var detail: String
    var outputPath: String?
    var byteSize: Int64
    var sessionTitles: [String]

    var outputURL: URL? {
        guard let outputPath, !outputPath.isEmpty else { return nil }
        return URL(fileURLWithPath: outputPath)
    }
}

// MARK: - Export task payload (not persisted)

struct ExportRequest {
    let account: WeChatAccount
    let shareRoot: String?
    let sessions: [ChatSession]
    let options: ExportOptions
}
