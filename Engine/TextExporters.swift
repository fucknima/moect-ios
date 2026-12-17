//
//  TextExporters.swift
//  Moect
//
//  TXT / CSV / JSON exports for one account.
//

import Foundation

enum PlainExporters {
    struct Result {
        var messageCount: Int
        var fileCount: Int
    }

    static func typeLabel(_ kind: MessageKind) -> String {
        switch kind {
        case .text: return "文本"
        case .image: return "图片"
        case .voice: return "语音"
        case .video: return "视频"
        case .emoji: return "动画表情"
        case .location: return "位置"
        case .card: return "名片"
        case .link: return "链接"
        case .file: return "文件"
        case .music: return "音乐"
        case .miniProgram: return "小程序"
        case .channels: return "视频号"
        case .quote: return "引用消息"
        case .forward: return "合并转发"
        case .redPacket: return "红包"
        case .transfer: return "转账"
        case .call: return "通话"
        case .system: return "系统消息"
        case .notice: return "通知"
        case .other: return "其他"
        }
    }

    // MARK: - TXT

    static func exportTXT(store: WeChatAccountStore,
                          sessions: [ChatSession],
                          options: ExportOptions,
                          to url: URL,
                          progress: (Double, String) -> Void) throws -> Result {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw NSError(domain: "Moect", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法写入 \(url.lastPathComponent)"])
        }
        defer { try? handle.close() }

        var totalMessages = 0
        let exportedAt = Format.date(Date())
        let total = max(sessions.count, 1)
        for (offset, session) in sessions.enumerated() {
            let messages = store.messages(for: session, options: options)
            totalMessages += messages.count
            var block = ""
            block += "会话：\(session.displayName)（\(session.usrName)）\n"
            block += "导出时间：\(exportedAt)  共 \(messages.count) 条消息\n"
            block += String(repeating: "=", count: 70) + "\n\n"
            for message in messages {
                let who = message.isOutgoing ? "我" : message.senderName
                block += "[\(Format.date(message.time))] \(who)\n"
                block += message.text + "\n"
                if let subtitle = message.subtitle, !subtitle.isEmpty, message.kind == .quote {
                    block += "  " + subtitle.replacingOccurrences(of: "\n", with: " ") + "\n"
                }
                block += "\n"
                if block.count > 400_000 {
                    try handle.write(contentsOf: Data(block.utf8))
                    block = ""
                }
            }
            block += "\n"
            try handle.write(contentsOf: Data(block.utf8))
            progress(Double(offset + 1) / Double(total), "TXT · \(session.displayName)")
        }
        return Result(messageCount: totalMessages, fileCount: 1)
    }

    // MARK: - CSV

    static func exportCSV(store: WeChatAccountStore,
                          sessions: [ChatSession],
                          options: ExportOptions,
                          to url: URL,
                          progress: (Double, String) -> Void) throws -> Result {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw NSError(domain: "Moect", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法写入 \(url.lastPathComponent)"])
        }
        defer { try? handle.close() }
        try handle.write(contentsOf: Data("\u{FEFF}".utf8))
        try handle.write(contentsOf: Data("时间,会话,发送者,是否我发送,类型,内容,消息ID,server_id\n".utf8))

        var totalMessages = 0
        let total = max(sessions.count, 1)
        for (offset, session) in sessions.enumerated() {
            let messages = store.messages(for: session, options: options)
            totalMessages += messages.count
            var block = ""
            for message in messages {
                let row = [
                    Format.date(message.time),
                    session.displayName,
                    message.senderName,
                    message.isOutgoing ? "是" : "否",
                    typeLabel(message.kind),
                    message.text,
                    String(message.id),
                    String(message.serverId),
                ].map(csvField).joined(separator: ",")
                block += row + "\n"
                if block.count > 400_000 {
                    try handle.write(contentsOf: Data(block.utf8))
                    block = ""
                }
            }
            try handle.write(contentsOf: Data(block.utf8))
            progress(Double(offset + 1) / Double(total), "CSV · \(session.displayName)")
        }
        return Result(messageCount: totalMessages, fileCount: 1)
    }

    private static func csvField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    // MARK: - JSON

    static func exportJSON(store: WeChatAccountStore,
                           account: WeChatAccount,
                           sessions: [ChatSession],
                           options: ExportOptions,
                           to url: URL,
                           progress: (Double, String) -> Void) throws -> Result {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw NSError(domain: "Moect", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法写入 \(url.lastPathComponent)"])
        }
        defer { try? handle.close() }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let startValue: Any = options.startDate.map { iso.string(from: $0) } ?? NSNull()
        let endValue: Any = options.endDate.map { iso.string(from: $0) } ?? NSNull()
        let header: [String: Any] = [
            "format": "moect-ios-1",
            "exported_at": iso.string(from: Date()),
            "account": [
                "wxid": account.wxid ?? "",
                "nickname": account.nickname ?? "",
                "alias": account.aliasName ?? "",
                "folder": account.folderHash,
            ],
            "filter": [
                "start": startValue,
                "end": endValue,
            ],
        ]
        let headerData = try JSONSerialization.data(withJSONObject: header, options: [])
        var prefix = headerData
        // Drop the closing brace so sessions can be appended.
        if prefix.last == UInt8(ascii: "}") { prefix.removeLast() }
        prefix.append(contentsOf: Data(",\"sessions\":[".utf8))
        try handle.write(contentsOf: prefix)

        var totalMessages = 0
        let total = max(sessions.count, 1)
        for (offset, session) in sessions.enumerated() {
            let messages = store.messages(for: session, options: options)
            totalMessages += messages.count
            var list: [[String: Any]] = []
            list.reserveCapacity(messages.count)
            for message in messages {
                var dict: [String: Any] = [
                    "id": message.id,
                    "server_id": message.serverId,
                    "time": Int64(message.time.timeIntervalSince1970),
                    "time_text": Format.date(message.time),
                    "type": message.rawType,
                    "kind": message.kind.rawValue,
                    "is_outgoing": message.isOutgoing,
                    "sender": message.senderName,
                    "text": message.text,
                ]
                if let senderId = message.senderId { dict["sender_id"] = senderId }
                if let title = message.title { dict["title"] = title }
                if let subtitle = message.subtitle { dict["subtitle"] = subtitle }
                if let url = message.linkURL { dict["url"] = url }
                if let appType = message.appType { dict["app_type"] = appType }
                if let seconds = message.voiceSeconds { dict["voice_seconds"] = seconds }
                list.append(dict)
            }
            let sessionObject: [String: Any] = [
                "usrName": session.usrName,
                "displayName": session.displayName,
                "isGroup": session.isGroup,
                "isOfficial": session.isOfficial,
                "count": messages.count,
                "messages": list,
            ]
            let data = try JSONSerialization.data(withJSONObject: sessionObject, options: [])
            if offset > 0 {
                try handle.write(contentsOf: Data(",".utf8))
            }
            try handle.write(contentsOf: data)
            progress(Double(offset + 1) / Double(total), "JSON · \(session.displayName)")
        }
        try handle.write(contentsOf: Data("]}".utf8))
        return Result(messageCount: totalMessages, fileCount: 1)
    }
}
