//
//  MessageDecoder.swift
//  Moect
//
//  Turns one row of Chat_<hash> (Type, Message, Des) into display content.
//  Type numbers follow WeChat's iOS message types.
//

import Foundation

struct DecodedContent {
    var kind: MessageKind = .other
    var text: String = ""
    var title: String? = nil
    var subtitle: String? = nil
    var linkURL: String? = nil
    var imagePath: String? = nil
    var thumbPath: String? = nil
    var mediaPath: String? = nil
    var voiceSeconds: Int? = nil
    var appType: Int? = nil
    var rawContent: String = ""
}

enum MessageDecoder {
    static func decode(rawType: Int, content: String, media: MediaResolver, bodyUnavailable: Bool = false) -> DecodedContent {
        if bodyUnavailable && content.isEmpty {
            switch rawType {
            case 1:
                return DecodedContent(kind: .text, text: "[压缩文本 · 缺少微信字典]", rawContent: "")
            case 47:
                return DecodedContent(kind: .emoji, text: "[动画表情]", thumbPath: media.openDataThumb(), rawContent: "")
            case 49:
                return DecodedContent(kind: .other, text: "[压缩消息 · 缺少微信字典]", rawContent: "")
            default:
                break
            }
        }
        switch rawType {
        case 1:
            return DecodedContent(kind: .text, text: content, rawContent: content)
        case 3:
            return decodeImage(content, media: media)
        case 34:
            return decodeVoice(content, media: media)
        case 35:
            return decodePushMail(content)
        case 37, 40:
            return DecodedContent(kind: .text, text: content, rawContent: content)
        case 42, 66:
            return decodeCard(content)
        case 43, 62:
            return decodeVideo(content, media: media)
        case 47:
            return decodeSticker(content, media: media)
        case 48:
            return decodeLocation(content)
        case 49:
            return decodeAppMessage(content, media: media)
        case 50:
            return DecodedContent(kind: .call, text: "[语音/视频通话]", rawContent: content)
        case 51, 52, 53, 64, 9999:
            return decodeNotice(content)
        case 10000, 10002:
            return decodeSystem(content)
        default:
            let fallback = content.contains("<") ? WeChatXML.stripTags(content) : content
            return DecodedContent(kind: .other, text: fallback.isEmpty ? "[消息]" : fallback, rawContent: content)
        }
    }

    // MARK: - Simple types

    private static func decodeImage(_ content: String, media: MediaResolver) -> DecodedContent {
        let files = media.imageFiles()
        return DecodedContent(kind: .image,
                              text: "[图片]",
                              imagePath: files.full,
                              thumbPath: files.thumb ?? media.openDataThumb(),
                              rawContent: content)
    }

    private static func decodeVoice(_ content: String, media: MediaResolver) -> DecodedContent {
        var seconds: Int?
        if let root = WeChatXML.parse(content), let node = root.find("voicemsg") {
            if let lengthString = node.attr("voicelength"), let ms = Double(lengthString), ms > 0 {
                seconds = max(1, Int((ms / 1000).rounded()))
            }
            if seconds == nil, let secondsString = node.attr("length"), let value = Double(secondsString) {
                seconds = max(1, Int(value.rounded()))
            }
        }
        let label = seconds.map { "[语音 \($0)″]" } ?? "[语音]"
        return DecodedContent(kind: .voice,
                              text: label,
                              mediaPath: media.voiceFile(),
                              voiceSeconds: seconds,
                              rawContent: content)
    }

    private static func decodeVideo(_ content: String, media: MediaResolver) -> DecodedContent {
        let files = media.videoFiles()
        return DecodedContent(kind: .video,
                              text: "[视频]",
                              imagePath: files.video,
                              thumbPath: files.thumb ?? media.openDataThumb(),
                              mediaPath: files.video ?? files.raw,
                              rawContent: content)
    }

    private static func decodeSticker(_ content: String, media: MediaResolver) -> DecodedContent {
        var subtitle: String?
        if let root = WeChatXML.parse(content), let node = root.find("emoji") {
            subtitle = node.attr("md5")
        }
        let sticker = media.stickerFile(md5: subtitle)
        return DecodedContent(kind: .emoji,
                              text: "[动画表情]",
                              subtitle: subtitle,
                              thumbPath: sticker ?? media.openDataThumb(),
                              rawContent: content)
    }

    private static func decodeLocation(_ content: String) -> DecodedContent {
        guard let root = WeChatXML.parse(content), let node = root.find("location") else {
            return DecodedContent(kind: .location, text: "[位置]", rawContent: content)
        }
        let name = node.attr("poiname") ?? ""
        let label = node.attr("label") ?? ""
        var pieces: [String] = []
        if !name.isEmpty { pieces.append(name) }
        if !label.isEmpty, label != name { pieces.append(label) }
        let title = pieces.joined(separator: " · ")
        let details = [node.attr("x"), node.attr("y")].compactMap { $0 }.joined(separator: ",")
        return DecodedContent(kind: .location,
                              text: title.isEmpty ? "[位置]" : "[位置] \(title)",
                              subtitle: details.isEmpty ? nil : details,
                              rawContent: content)
    }

    private static func decodeCard(_ content: String) -> DecodedContent {
        guard let root = WeChatXML.parse(content) else {
            return DecodedContent(kind: .card, text: "[名片]", rawContent: content)
        }
        let node = root.find("msg") ?? root
        let nickname = node.attr("nickname") ?? ""
        let usrName = node.attr("username") ?? ""
        let province = node.attr("province") ?? ""
        let city = node.attr("city") ?? ""
        let region = [province, city].filter { !$0.isEmpty }.joined(separator: " ")
        let title = nickname.isEmpty ? usrName : nickname
        let subtitle = [usrName, region].filter { !$0.isEmpty }.joined(separator: " · ")
        return DecodedContent(kind: .card,
                              text: title.isEmpty ? "[名片]" : "[名片] \(title)",
                              subtitle: subtitle.isEmpty ? nil : subtitle,
                              rawContent: content)
    }

    private static func decodePushMail(_ content: String) -> DecodedContent {
        guard let root = WeChatXML.parse(content) else {
            return DecodedContent(kind: .notice, text: "[邮件]", rawContent: content)
        }
        let subject = root.value("subject") ?? ""
        let digest = root.value("digest") ?? ""
        return DecodedContent(kind: .notice,
                              text: subject.isEmpty ? "[邮件]" : "[邮件] \(subject)",
                              subtitle: digest.isEmpty ? nil : digest,
                              rawContent: content)
    }

    private static func decodeNotice(_ content: String) -> DecodedContent {
        let text = noticeText(content)
        return DecodedContent(kind: .notice, text: text.isEmpty ? "[通知]" : text, rawContent: content)
    }

    private static func decodeSystem(_ content: String) -> DecodedContent {
        let text = noticeText(content)
        return DecodedContent(kind: .system, text: text.isEmpty ? "[系统消息]" : text, rawContent: content)
    }

    /// System/notice bodies are sometimes JSON, sometimes sysmsg XML, sometimes
    /// plain text with a few tags.
    static func noticeText(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["msgContent", "content", "title", "desc"] {
                if let value = dict[key] as? String, !value.isEmpty {
                    return WeChatXML.stripTags(value)
                }
            }
            return trimmed
        }
        if trimmed.contains("<") {
            if let root = WeChatXML.parse(trimmed) {
                if let replace = root.find("replacemsg")?.trimmedText, !replace.isEmpty {
                    return replace
                }
                if let plain = root.find("plain")?.allText, !plain.isEmpty {
                    return plain
                }
                let text = root.allText
                if !text.isEmpty { return text }
            }
            return WeChatXML.stripTags(trimmed)
        }
        return trimmed
    }

    // MARK: - App messages (type 49)

    private static func decodeAppMessage(_ content: String, media: MediaResolver) -> DecodedContent {
        guard let root = WeChatXML.parse(content), let appmsg = root.find("appmsg") else {
            let text = content.contains("<") ? WeChatXML.stripTags(content) : content
            return DecodedContent(kind: .other, text: text.isEmpty ? "[应用消息]" : text, rawContent: content)
        }
        let appType = Int(appmsg.child("type")?.trimmedText ?? "") ?? 0
        let title = appmsg.child("title")?.trimmedText ?? ""
        let des = appmsg.child("des")?.trimmedText ?? ""
        let url = appmsg.child("url")?.trimmedText ?? ""
        let thumb = media.openDataThumb()

        switch appType {
        case 1:
            return DecodedContent(kind: .text,
                                  text: title.isEmpty ? des : title,
                                  appType: appType,
                                  rawContent: content)
        case 2:
            return DecodedContent(kind: .image,
                                  text: title.isEmpty ? "[图片]" : title,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 3:
            return DecodedContent(kind: .music,
                                  text: title.isEmpty ? "[音乐]" : "[音乐] \(title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  linkURL: url.isEmpty ? nil : url,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 4:
            return DecodedContent(kind: .video,
                                  text: title.isEmpty ? "[视频]" : "[视频] \(title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 5, 7:
            return DecodedContent(kind: .link,
                                  text: "[链接] \(title.isEmpty ? des : title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  linkURL: url.isEmpty ? nil : url,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 6:
            var sizeText: String?
            if let attach = appmsg.find("appattach") {
                let total = attach.child("totallen")?.trimmedText ?? ""
                let ext = attach.child("fileext")?.trimmedText ?? ""
                if let bytes = Int64(total), bytes > 0 {
                    sizeText = Format.bytes(bytes) + (ext.isEmpty ? "" : " · " + ext)
                } else if !ext.isEmpty {
                    sizeText = ext
                }
            }
            let name = title.isEmpty ? "文件" : title
            return DecodedContent(kind: .file,
                                  text: "[文件] \(name)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: sizeText ?? (des.isEmpty ? nil : des),
                                  mediaPath: media.fileAttachment(),
                                  appType: appType,
                                  rawContent: content)
        case 8:
            return DecodedContent(kind: .emoji,
                                  text: title.isEmpty ? "[动画表情]" : title,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 17:
            let node = appmsg.find("location") ?? root.find("location")
            let name = node?.attr("poiname") ?? ""
            let label = node?.attr("label") ?? ""
            let pieces = [name, label].filter { !$0.isEmpty }
            return DecodedContent(kind: .location,
                                  text: pieces.isEmpty ? "[位置]" : "[位置] \(pieces.joined(separator: " · "))",
                                  appType: appType,
                                  rawContent: content)
        case 19:
            return DecodedContent(kind: .forward,
                                  text: "[聊天记录] \(title.isEmpty ? "合并转发" : title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  appType: appType,
                                  rawContent: content)
        case 24:
            return DecodedContent(kind: .link,
                                  text: "[笔记] \(title.isEmpty ? des : title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  linkURL: url.isEmpty ? nil : url,
                                  appType: appType,
                                  rawContent: content)
        case 33, 36:
            return DecodedContent(kind: .miniProgram,
                                  text: "[小程序] \(title.isEmpty ? des : title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 50, 51:
            return DecodedContent(kind: .channels,
                                  text: "[视频号] \(title.isEmpty ? des : title)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  thumbPath: thumb,
                                  appType: appType,
                                  rawContent: content)
        case 57:
            return decodeQuote(appmsg: appmsg, title: title, des: des, appType: appType, content: content)
        case 2000:
            let pay = appmsg.find("wcpayinfo")
            let fee = pay?.child("feedesc")?.trimmedText ?? ""
            let subtype = pay?.child("paysubtype")?.trimmedText ?? ""
            var state = ""
            switch subtype {
            case "1": state = "待收款"
            case "3": state = "已收款"
            case "4": state = "已被退还"
            default: state = ""
            }
            let amount = fee.isEmpty ? title : fee
            return DecodedContent(kind: .transfer,
                                  text: "[转账] \(amount.isEmpty ? "" : amount)".trimmingCharacters(in: .whitespaces),
                                  title: amount.isEmpty ? nil : amount,
                                  subtitle: state.isEmpty ? (des.isEmpty ? nil : des) : state,
                                  appType: appType,
                                  rawContent: content)
        case 2001:
            return DecodedContent(kind: .redPacket,
                                  text: "[微信红包] \(title.isEmpty ? "" : title)".trimmingCharacters(in: .whitespaces),
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  appType: appType,
                                  rawContent: content)
        default:
            let label = title.isEmpty ? (des.isEmpty ? "[应用消息]" : des) : title
            return DecodedContent(kind: .other,
                                  text: "[应用消息] \(label)",
                                  title: title.isEmpty ? nil : title,
                                  subtitle: des.isEmpty ? nil : des,
                                  linkURL: url.isEmpty ? nil : url,
                                  appType: appType,
                                  rawContent: content)
        }
    }

    private static func decodeQuote(appmsg: XMLNode, title: String, des: String, appType: Int, content: String) -> DecodedContent {
        var source = ""
        var quoted = ""
        if let refer = appmsg.find("refermsg") {
            source = refer.child("displayname")?.trimmedText ?? ""
            let raw = refer.child("content")?.trimmedText ?? ""
            quoted = summaryText(raw)
        }
        let reply = title.isEmpty ? des : title
        var subtitleParts: [String] = []
        if !quoted.isEmpty {
            let prefix = source.isEmpty ? "" : "\(source)："
            subtitleParts.append("引用 \(prefix)\(quoted)")
        }
        return DecodedContent(kind: .quote,
                              text: reply.isEmpty ? "[引用消息]" : reply,
                              title: reply.isEmpty ? nil : reply,
                              subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: "\n"),
                              appType: appType,
                              rawContent: content)
    }

    /// Quote/refer content may itself be XML or packed text; keep one readable line.
    static func summaryText(_ raw: String, limit: Int = 90) -> String {
        var text = raw
        if text.contains("<") {
            text = WeChatXML.stripTags(text)
        }
        text = text.replacingOccurrences(of: "\n", with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > limit {
            text = String(text.prefix(limit)) + "…"
        }
        return text
    }
}
