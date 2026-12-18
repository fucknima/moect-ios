//
//  HTMLExporter.swift
//  Moect
//
//  Writes a self-contained offline archive: index.html, one page per
//  session, and an assets folder with avatars/images/audio/video thumbnails.
//

import Foundation

enum HTMLExporter {
    struct Result {
        var sessionCount: Int
        var messageCount: Int
        var fileCount: Int
    }

    static func export(account: WeChatAccount,
                       store: WeChatAccountStore,
                       sessions: [ChatSession],
                       options: ExportOptions,
                       rootURL: URL,
                       progress: (Double, String) -> Void) throws -> Result {
        let manager = FileManager.default
        let sessionsDir = rootURL.appendingPathComponent("sessions", isDirectory: true)
        let assetsDir = rootURL.appendingPathComponent("assets", isDirectory: true)
        try manager.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try manager.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        var totalMessages = 0
        var fileCount = 0
        let totalSessions = max(sessions.count, 1)
        let exportedAt = Date()
        var indexItems: [IndexItem] = []

        var avatarCache = Set<String>()

        for (offset, session) in sessions.enumerated() {
            let messages = store.messages(for: session, options: options)
            totalMessages += messages.count

            let number = String(format: "%04d", offset + 1)
            let safe = Format.folderName(session.displayName, maxLength: 32)
            let fileName = "\(number)-\(safe).html"

            let sessionAssetsDir = assetsDir.appendingPathComponent(number, isDirectory: true)
            try manager.createDirectory(at: sessionAssetsDir, withIntermediateDirectories: true)

            var collector = AssetCollector(root: rootURL,
                                           sessionAssetsDir: sessionAssetsDir,
                                           sessionFolder: number,
                                           avatarsDir: assetsDir.appendingPathComponent("avatars", isDirectory: true),
                                           options: options,
                                           avatarCache: avatarCache)
            let html = sessionPage(account: account,
                                   store: store,
                                   session: session,
                                   messages: messages,
                                   options: options,
                                   collector: &collector,
                                   exportedAt: exportedAt,
                                   baseProgress: Double(offset) / Double(totalSessions),
                                   progressSpan: 1.0 / Double(totalSessions),
                                   report: progress)
            fileCount += 1 + collector.fileCount
            avatarCache = collector.avatarCache
            let pageURL = sessionsDir.appendingPathComponent(fileName)
            try html.write(to: pageURL, atomically: true, encoding: .utf8)

            indexItems.append(IndexItem(session: session,
                                        href: "sessions/\(fileName)",
                                        count: messages.count,
                                        avatarURL: collector.sessionAvatarRelative))
            progress(Double(offset + 1) / Double(totalSessions), "导出 \(session.displayName)")
        }

        // index.html
        let index = indexPage(account: account, items: indexItems, exportedAt: exportedAt)
        try index.write(to: rootURL.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        fileCount += 1

        return Result(sessionCount: sessions.count, messageCount: totalMessages, fileCount: fileCount)
    }

    // MARK: - Index

    private struct IndexItem {
        let session: ChatSession
        let href: String
        let count: Int
        let avatarURL: String?
    }

    private static func indexPage(account: WeChatAccount, items: [IndexItem], exportedAt: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var rows = ""
        for item in items {
            let session = item.session
            let avatar: String
            if let url = item.avatarURL {
                avatar = "<img class=\"avatar-img\" src=\"\(escapeAttr(url))\" alt=\"\" loading=\"lazy\">"
            } else {
                avatar = "<div class=\"avatar-fallback\">\(escapeHTML(String(session.displayName.prefix(1))))</div>"
            }
            let badge = session.isGroup ? "群聊" : (session.isOfficial ? "公众号" : "")
            rows += """
            <a class="session" href="\(escapeAttr(item.href))" data-name="\(escapeAttr(session.displayName.lowercased())) \(escapeAttr(session.usrName.lowercased()))">
              <div class="avatar">\(avatar)</div>
              <div class="session-main">
                <div class="session-name">\(escapeHTML(session.displayName))\(badge.isEmpty ? "" : " <span class=\"badge\">\(badge)</span>")</div>
                <div class="session-last">\(escapeHTML(session.lastText))</div>
              </div>
              <div class="session-side">
                <div class="session-time">\(escapeHTML(Format.relativeDate(session.lastTime)))</div>
                <div class="session-count">\(item.count) 条</div>
              </div>
            </a>
            """
        }
        let accountName = escapeHTML(account.displayName)
        let wxid = escapeHTML(account.wxid ?? account.folderHash)
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>微信聊天记录归档</title>
        <style>\(indexCSS)</style>
        </head>
        <body>
        <header class="top">
          <h1>微信聊天记录归档</h1>
          <p class="meta">账号：\(accountName)（\(wxid)） · 会话 \(items.count) 个 · 导出于 \(escapeHTML(Format.date(exportedAt)))</p>
          <input id="q" class="search" type="search" placeholder="搜索会话名称或微信 ID" autocomplete="off">
        </header>
        <main id="list">
        \(rows.isEmpty ? "<p class=\"empty\">没有导出的会话。</p>" : rows)
        </main>
        <script>
        (function(){
          var input = document.getElementById('q');
          var rows = Array.prototype.slice.call(document.querySelectorAll('.session'));
          var empty = document.querySelector('.empty');
          input.addEventListener('input', function(){
            var q = input.value.trim().toLowerCase();
            var shown = 0;
            rows.forEach(function(row){
              var hit = !q || row.dataset.name.indexOf(q) >= 0;
              row.style.display = hit ? '' : 'none';
              if (hit) shown++;
            });
            if (empty) empty.style.display = shown ? 'none' : '';
          });
        })();
        </script>
        </body>
        </html>
        """
    }

    private static let indexCSS = """
    *{box-sizing:border-box}
    body{margin:0;background:#ededed;color:#111;font:15px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif}
    .top{position:sticky;top:0;z-index:5;background:rgba(255,255,255,.94);backdrop-filter:blur(12px);border-bottom:1px solid #ddd;padding:16px 16px 12px}
    .top h1{margin:0 0 4px;font-size:20px}
    .meta{margin:0 0 10px;color:#666;font-size:12px;word-break:break-all}
    .search{width:100%;border:1px solid #d5d5d5;border-radius:10px;padding:9px 12px;font-size:15px;background:#f7f7f7;outline:none}
    .search:focus{background:#fff;border-color:#07c160}
    #list{max-width:720px;margin:0 auto;padding:8px 0 30px}
    .session{display:flex;align-items:center;gap:12px;padding:12px 16px;background:#fff;border-bottom:1px solid #f0f0f0;text-decoration:none;color:inherit}
    .session:active{background:#f5f5f5}
    .avatar{width:46px;height:46px;flex:0 0 46px;border-radius:8px;overflow:hidden;background:#e2e2e2}
    .avatar-img{width:100%;height:100%;object-fit:cover;display:block}
    .avatar-fallback{width:100%;height:100%;display:flex;align-items:center;justify-content:center;font-weight:600;color:#fff;background:linear-gradient(135deg,#07c160,#3aa8ff);font-size:19px}
    .session-main{flex:1;min-width:0}
    .session-name{font-size:16px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .badge{display:inline-block;font-size:10px;font-weight:400;color:#07c160;border:1px solid #b7e6cb;border-radius:4px;padding:0 4px;vertical-align:2px;margin-left:4px}
    .session-last{font-size:13px;color:#888;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;margin-top:2px}
    .session-side{text-align:right;font-size:11px;color:#999;flex:0 0 auto}
    .session-count{margin-top:6px;color:#b2b2b2}
    .empty{text-align:center;color:#999;padding:40px 0}
    """

    // MARK: - Session page

    private static func sessionPage(account: WeChatAccount,
                                    store: WeChatAccountStore,
                                    session: ChatSession,
                                    messages: [ChatMessage],
                                    options: ExportOptions,
                                    collector: inout AssetCollector,
                                    exportedAt: Date,
                                    baseProgress: Double,
                                    progressSpan: Double,
                                    report: (Double, String) -> Void) -> String {
        var body = ""
        let total = max(messages.count, 1)

        // Session avatar (used in the header and as the sender avatar).
        if let path = session.avatarPath {
            _ = collector.copyAvatar(source: path, hash: session.hash)
        }

        for (index, message) in messages.enumerated() {
            body += renderMessage(message: message,
                                  session: session,
                                  account: account,
                                  store: store,
                                  options: options,
                                  collector: &collector)
            if index % 25 == 0 {
                report(baseProgress + (Double(index) / Double(total)) * progressSpan, "导出 \(session.displayName)")
            }
        }

        let title = escapeHTML(session.displayName)
        let meta = escapeHTML("\(session.usrName) · 共 \(messages.count) 条" + (options.hasDateFilter ? "（已按时间筛选）" : ""))
        let headerAvatar: String
        if let url = collector.sessionAvatarRelative {
            headerAvatar = "<img class=\"head-avatar\" src=\"../\(escapeAttr(url))\" alt=\"\">"
        } else {
            headerAvatar = "<div class=\"head-avatar head-fallback\">\(escapeHTML(String(session.displayName.prefix(1))))</div>"
        }

        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>\(sessionCSS)</style>
        </head>
        <body>
        <header class="chat-head">
          <div class="chat-head-row">
            <a class="back" href="../index.html">‹ 归档</a>
            \(headerAvatar)
            <div class="chat-title">
              <h1>\(title)</h1>
              <p>\(meta)</p>
            </div>
          </div>
          <div class="filters">
            <input id="q" class="filter-input" type="search" placeholder="搜索消息" autocomplete="off">
            <input id="from" class="filter-date" type="date" aria-label="开始日期">
            <span class="dash">—</span>
            <input id="to" class="filter-date" type="date" aria-label="结束日期">
            <button id="clear" class="clear-btn" type="button">清除</button>
            <span id="count" class="filter-count"></span>
          </div>
        </header>
        <main id="msgs">
        \(body.isEmpty ? "<p class=\"empty\">没有消息。</p>" : body)
        </main>
        <div id="lightbox" class="lightbox" hidden><img id="lightbox-img" alt=""></div>
        <script>\(sessionJS)</script>
        </body>
        </html>
        """
    }

    private static let sessionCSS = """
    *{box-sizing:border-box}
    body{margin:0;background:#ededed;color:#111;font:15px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif;padding-bottom:40px}
    .chat-head{position:sticky;top:0;z-index:20;background:rgba(247,247,247,.96);backdrop-filter:blur(12px);border-bottom:1px solid #ddd;padding:10px 12px}
    .chat-head-row{display:flex;align-items:center;gap:10px;max-width:880px;margin:0 auto}
    .back{text-decoration:none;color:#07c160;font-size:15px;flex:0 0 auto}
    .head-avatar{width:36px;height:36px;border-radius:7px;object-fit:cover;flex:0 0 36px;overflow:hidden}
    .head-fallback{display:flex;align-items:center;justify-content:center;color:#fff;font-weight:600;background:linear-gradient(135deg,#07c160,#3aa8ff)}
    .chat-title{min-width:0;flex:1}
    .chat-title h1{margin:0;font-size:17px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .chat-title p{margin:0;font-size:11px;color:#888;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .filters{display:flex;align-items:center;gap:6px;max-width:880px;margin:9px auto 0;flex-wrap:wrap}
    .filter-input{flex:1 1 160px;min-width:120px;border:1px solid #d5d5d5;border-radius:9px;padding:7px 10px;font-size:14px;background:#fff;outline:none}
    .filter-input:focus{border-color:#07c160}
    .filter-date{border:1px solid #d5d5d5;border-radius:9px;padding:6px 7px;font-size:12px;background:#fff;color:#333}
    .dash{color:#999}
    .clear-btn{border:1px solid #d5d5d5;background:#fff;border-radius:9px;padding:7px 10px;font-size:12px;color:#555}
    .filter-count{font-size:11px;color:#999;margin-left:auto}
    #msgs{max-width:880px;margin:0 auto;padding:14px 12px 0}
    .row{display:flex;gap:9px;margin:12px 0;align-items:flex-start}
    .row.out{flex-direction:row-reverse}
    .avatar{width:38px;height:38px;flex:0 0 38px;border-radius:6px;overflow:hidden;background:#ddd;display:flex;align-items:center;justify-content:center;color:#fff;font-size:15px;font-weight:600}
    .avatar img{width:100%;height:100%;object-fit:cover;display:block}
    .col{max:min(74%,620px);display:flex;flex-direction:column;min-width:0}
    .row.out .col{align-items:flex-end}
    .sender{font-size:11px;color:#999;margin:0 2px 3px}
    .time{font-size:10px;color:#b5b5b5;margin-top:3px;padding:0 2px}
    .bubble{position:relative;padding:9px 12px;border-radius:9px;background:#fff;word-break:break-word;white-space:pre-wrap;box-shadow:0 1px 1px rgba(0,0,0,.05)}
    .row.out .bubble{background:#95ec69}
    .bubble a{color:#0b6cd4;text-decoration:none}
    .notice{text-align:center;color:#999;font-size:12px;margin:14px 0;padding:0 20px;white-space:pre-wrap}
    .card{display:block;text-decoration:none;color:inherit;min-width:170px}
    .card-title{font-weight:600;font-size:14px;margin-bottom:3px}
    .card-sub{font-size:12px;color:#777;white-space:pre-wrap;word-break:break-word}
    .photo{display:block;max-width:min(240px,62vw);max-height:320px;border-radius:8px;background:#ddd;cursor:zoom-in}
    .video-wrap{position:relative;display:inline-block}
    .video-wrap .play{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);width:44px;height:44px;border-radius:50%;background:rgba(0,0,0,.55);color:#fff;font-size:20px;display:flex;align-items:center;justify-content:center;pointer-events:none}
    .sticker{display:block;max-width:150px;max-height:150px;border-radius:6px}
    .placeholder{color:#666}
    .quote-main{margin-bottom:5px}
    .quote-ref{font-size:12px;color:#666;border-left:3px solid #07c160;padding:3px 8px;margin-top:5px;background:rgba(0,0,0,.035);border-radius:0 5px 5px 0;white-space:pre-wrap}
    .empty{text-align:center;color:#999;padding:40px 0}
    .lightbox{position:fixed;inset:0;z-index:50;background:rgba(0,0,0,.88);display:flex;align-items:center;justify-content:center;padding:16px}
    .lightbox img{max-width:100%;max-height:100%;border-radius:4px}
    .lightbox[hidden]{display:none}
    @media (max-width:480px){.col{max-width:78%}}
    """

    private static let sessionJS = """
    (function(){
      var q = document.getElementById('q');
      var from = document.getElementById('from');
      var to = document.getElementById('to');
      var clear = document.getElementById('clear');
      var count = document.getElementById('count');
      var rows = Array.prototype.slice.call(document.querySelectorAll('#msgs .row, #msgs .notice'));
      function dateBounds(){
        var a = from.value ? new Date(from.value + 'T00:00:00').getTime()/1000 : null;
        var b = to.value ? new Date(to.value + 'T23:59:59').getTime()/1000 : null;
        return [a, b];
      }
      function apply(){
        var text = q.value.trim().toLowerCase();
        var b = dateBounds();
        var shown = 0;
        rows.forEach(function(row){
          var t = parseFloat(row.dataset.t || '0');
          var content = (row.dataset.text || '') + ' ' + row.innerText.toLowerCase();
          var ok = (!text || content.toLowerCase().indexOf(text) >= 0);
          if (ok && b[0] !== null) ok = t >= b[0];
          if (ok && b[1] !== null) ok = t <= b[1];
          row.style.display = ok ? '' : 'none';
          if (ok) shown++;
        });
        if (count) count.textContent = (text || b[0] !== null || b[1] !== null) ? ('匹配 ' + shown + ' 行') : '';
      }
      [q, from, to].forEach(function(el){ el.addEventListener('input', apply); el.addEventListener('change', apply); });
      clear.addEventListener('click', function(){ q.value=''; from.value=''; to.value=''; apply(); });
      var lightbox = document.getElementById('lightbox');
      var lightboxImg = document.getElementById('lightbox-img');
      document.addEventListener('click', function(ev){
        var target = ev.target;
        if (target && target.tagName === 'IMG' && target.classList.contains('photo')) {
          lightboxImg.src = target.src;
          lightbox.hidden = false;
        } else if (target === lightbox || target === lightboxImg) {
          lightbox.hidden = true;
        }
      });
      apply();
    })();
    """

    // MARK: - Message rendering

    private static func renderMessage(message: ChatMessage,
                                      session: ChatSession,
                                      account: WeChatAccount,
                                      store: WeChatAccountStore,
                                      options: ExportOptions,
                                      collector: inout AssetCollector) -> String {
        let unix = Int64(message.time.timeIntervalSince1970)
        let textAttribute = escapeAttr(message.text + " " + (message.title ?? "") + " " + (message.subtitle ?? ""))
        let timeText = escapeHTML(Format.date(message.time))

        if message.kind == .system || message.kind == .notice {
            return "<div class=\"notice\" data-t=\"\(unix)\" data-text=\"\(textAttribute)\">\(escapeHTML(message.text))</div>\n"
        }

        // Avatar
        let avatarHash: String
        if message.isOutgoing {
            let wxid = account.wxid ?? account.folderHash
            avatarHash = md5Hex(wxid)
        } else if session.isGroup, let senderId = message.senderId {
            avatarHash = md5Hex(senderId)
        } else {
            avatarHash = session.hash
        }
        var avatarHTML: String
        if options.includeAvatars {
            let avatarName = message.isOutgoing ? (account.wxid ?? account.folderHash)
                : (session.isGroup ? (message.senderId ?? session.usrName) : session.usrName)
            let path = MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                                accountHash: account.folderHash,
                                                shareRoot: store.shareRoot,
                                                contactHash: avatarHash,
                                                contactName: avatarName)
            if let path, let relative = collector.copyAvatar(source: path, hash: avatarHash) {
                avatarHTML = "<div class=\"avatar\"><img src=\"../\(escapeAttr(relative))\" alt=\"\"></div>"
            } else {
                avatarHTML = "<div class=\"avatar\">\(escapeHTML(String(message.senderName.prefix(1))))</div>"
            }
        } else {
            avatarHTML = "<div class=\"avatar\">\(escapeHTML(String(message.senderName.prefix(1))))</div>"
        }

        let senderLine = session.isGroup && !message.isOutgoing
            ? "<div class=\"sender\">\(escapeHTML(message.senderName))</div>"
            : ""

        let content = renderContent(message: message, session: session, account: account,
                                    options: options, collector: &collector)
        let rowClass = message.isOutgoing ? "row out" : "row"
        return """
        <div class="\(rowClass)" data-t="\(unix)" data-text="\(textAttribute)">
          \(avatarHTML)
          <div class="col">
            \(senderLine)
            \(content)
            <div class="time">\(timeText)</div>
          </div>
        </div>
        """
    }

    private static func renderContent(message: ChatMessage,
                                      session: ChatSession,
                                      account: WeChatAccount,
                                      options: ExportOptions,
                                      collector: inout AssetCollector) -> String {
        switch message.kind {
        case .text:
            return "<div class=\"bubble\">\(escapeHTML(WeChatEmoji.render(message.text)))</div>"

        case .image:
            if options.includeImages,
               let data = LocalImageLoader.exportableData(candidates: [message.imagePath, message.thumbPath]),
               let relative = collector.copyData(data, messageId: message.id, suffix: ".jpg") {
                return "<img class=\"photo\" src=\"../\(escapeAttr(relative))\" alt=\"图片\" loading=\"lazy\">"
            }
            return "<div class=\"bubble placeholder\">[图片]</div>"

        case .voice:
            var inner = "语音"
            if let seconds = message.voiceSeconds { inner += " \(seconds)″" }
            if options.includeVoices, let source = message.mediaPath {
                var relative: String?
                if let wav = SilkAudio.decodeToWAV(path: source) {
                    relative = collector.copyData(wav, messageId: message.id, suffix: ".wav")
                }
                if relative == nil {
                    relative = collector.copyMedia(source: source, messageId: message.id, suffix: ".aud")
                }
                if let relative {
                    inner += " · <a href=\"../\(escapeAttr(relative))\">音频</a>"
                }
            }
            return "<div class=\"bubble placeholder\">🎙 \(inner)</div>"

        case .video:
            if options.includeVideos {
                var thumbRelative: String?
                if let thumb = message.thumbPath {
                    thumbRelative = collector.copyMedia(source: thumb, messageId: message.id, suffix: "_thumb.jpg")
                }
                var videoRelative: String?
                if let path = message.mediaPath {
                    videoRelative = collector.copyMedia(source: path, messageId: message.id, suffix: ".mp4")
                }
                if let videoRelative {
                    let href = "../\(escapeAttr(videoRelative))"
                    if let thumbRelative {
                        return "<a class=\"video-wrap\" href=\"\(href)\"><img class=\"photo\" src=\"../\(escapeAttr(thumbRelative))\" alt=\"视频\" loading=\"lazy\"><span class=\"play\">▶</span></a>"
                    }
                    return "<div class=\"bubble\"><a href=\"\(href)\">▶ 打开视频</a></div>"
                }
            }
            return "<div class=\"bubble placeholder\">[视频]</div>"

        case .emoji:
            if options.includeStickers,
               let data = LocalImageLoader.exportableData(candidates: [message.thumbPath, message.imagePath]) {
                let isGIF = data.count >= 4 && data.prefix(4) == Data([0x47, 0x49, 0x46, 0x38])
                let suffix = isGIF ? "_sticker.gif" : "_sticker.jpg"
                if let relative = collector.copyData(data, messageId: message.id, suffix: suffix) {
                    return "<img class=\"sticker\" src=\"../\(escapeAttr(relative))\" alt=\"表情\" loading=\"lazy\">"
                }
            }
            return "<div class=\"bubble placeholder\">[动画表情]</div>"

        case .location:
            let title = message.text.replacingOccurrences(of: "[位置] ", with: "")
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">📍 \(escapeHTML(title.isEmpty ? "位置" : title))</div>\(sub)</div>"

        case .card:
            let title = message.title ?? message.text.replacingOccurrences(of: "[名片] ", with: "")
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">👤 \(escapeHTML(title.isEmpty ? "名片" : title))</div>\(sub)</div>"

        case .link:
            let title = message.title ?? message.text
            var card = "<div class=\"card-title\">🔗 \(escapeHTML(title))</div>"
            if let sub = message.subtitle, !sub.isEmpty { card += "<div class=\"card-sub\">\(escapeHTML(sub))</div>" }
            if let url = message.linkURL, !url.isEmpty {
                return "<a class=\"bubble card\" href=\"\(escapeAttr(url))\" target=\"_blank\" rel=\"noopener\">\(card)</a>"
            }
            return "<div class=\"bubble card\">\(card)</div>"

        case .file:
            let title = message.title ?? message.text
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            let card = "<div class=\"card-title\">📄 \(escapeHTML(title))</div>\(sub)"
            if let source = message.mediaPath {
                let ext = (source as NSString).pathExtension
                let suffix = "." + (ext.isEmpty ? "file" : ext)
                if let relative = collector.copyMedia(source: source, messageId: message.id, suffix: suffix) {
                    return "<a class=\"bubble card\" href=\"../\(escapeAttr(relative))\">\(card)</a>"
                }
            }
            return "<div class=\"bubble card\">\(card)</div>"

        case .music:
            let title = message.title ?? message.text
            var body = "<div class=\"card-title\">🎵 \(escapeHTML(title))</div>"
            if let sub = message.subtitle, !sub.isEmpty { body += "<div class=\"card-sub\">\(escapeHTML(sub))</div>" }
            if let url = message.linkURL, !url.isEmpty {
                return "<a class=\"bubble card\" href=\"\(escapeAttr(url))\" target=\"_blank\" rel=\"noopener\">\(body)</a>"
            }
            return "<div class=\"bubble card\">\(body)</div>"

        case .miniProgram:
            let title = message.title ?? message.text
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">▦ 小程序 · \(escapeHTML(title))</div>\(sub)</div>"

        case .channels:
            let title = message.title ?? message.text
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">▶ 视频号 · \(escapeHTML(title))</div>\(sub)</div>"

        case .quote:
            let main = "<div class=\"quote-main\">\(escapeHTML(WeChatEmoji.render(message.text)))</div>"
            var ref = ""
            if let sub = message.subtitle {
                ref = "<div class=\"quote-ref\">\(escapeHTML(sub))</div>"
            }
            return "<div class=\"bubble\">\(main)\(ref)</div>"

        case .forward:
            let title = message.title ?? "聊天记录"
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">📦 \(escapeHTML(title))</div>\(sub)</div>"

        case .redPacket:
            let title = message.title ?? ""
            return "<div class=\"bubble card\"><div class=\"card-title\">🧧 微信红包</div><div class=\"card-sub\">\(escapeHTML(title))</div></div>"

        case .transfer:
            let title = message.title ?? ""
            var sub = ""
            if let detail = message.subtitle { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">💸 转账 \(escapeHTML(title))</div>\(sub)</div>"

        case .call:
            return "<div class=\"bubble placeholder\">☎️ \(escapeHTML(WeChatEmoji.render(message.text)))</div>"

        case .system, .notice:
            return "<div class=\"notice\">\(escapeHTML(message.text))</div>"

        case .other:
            var sub = ""
            if let detail = message.subtitle, !detail.isEmpty { sub = "<div class=\"card-sub\">\(escapeHTML(detail))</div>" }
            return "<div class=\"bubble card\"><div class=\"card-title\">\(escapeHTML(WeChatEmoji.render(message.text)))</div>\(sub)</div>"
        }
    }

    // MARK: - Escaping

    static func escapeHTML(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.count)
        for character in string {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    static func escapeAttr(_ string: String) -> String {
        escapeHTML(string).replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - Assets

    struct AssetCollector {
        let root: URL
        let sessionAssetsDir: URL
        let sessionFolder: String
        let avatarsDir: URL
        let options: ExportOptions
        var avatarCache: Set<String>
        var fileCount = 0
        var sessionAvatarRelative: String?

        private let manager = FileManager.default

        mutating func copyAvatar(source: String, hash: String) -> String? {
            let name = "\(hash).jpg"
            let target = avatarsDir.appendingPathComponent(name)
            let relative = "assets/avatars/\(name)"
            if avatarCache.contains(hash) {
                if sessionAvatarRelative == nil { sessionAvatarRelative = relative }
                return relative
            }
            guard PathTool.exists(source), PathTool.fileSize(source) > 0 else { return nil }
            try? manager.createDirectory(at: avatarsDir, withIntermediateDirectories: true)
            if !PathTool.exists(target.path) {
                if let data = LocalImageLoader.exportableData(candidates: [source]) {
                    do {
                        try data.write(to: target, options: [])
                    } catch {
                        return nil
                    }
                } else {
                    do {
                        try WeChatAccountStore.copyFileContents(from: source, to: target.path)
                    } catch {
                        return nil
                    }
                }
                fileCount += 1
            }
            avatarCache.insert(hash)
            if sessionAvatarRelative == nil { sessionAvatarRelative = relative }
            return relative
        }

        mutating func copyMedia(source: String, messageId: Int64, suffix: String) -> String? {
            guard PathTool.exists(source), PathTool.fileSize(source) > 0 else { return nil }
            let name = "\(messageId)\(suffix)"
            let target = sessionAssetsDir.appendingPathComponent(name)
            let relative = "assets/\(sessionFolder)/\(name)"
            if PathTool.exists(target.path) { return relative }
            try? manager.createDirectory(at: sessionAssetsDir, withIntermediateDirectories: true)
            do {
                try WeChatAccountStore.copyFileContents(from: source, to: target.path)
                fileCount += 1
                return relative
            } catch {
                return nil
            }
        }

        mutating func copyData(_ data: Data, messageId: Int64, suffix: String) -> String? {
            guard !data.isEmpty else { return nil }
            let name = "\(messageId)\(suffix)"
            let target = sessionAssetsDir.appendingPathComponent(name)
            let relative = "assets/\(sessionFolder)/\(name)"
            if PathTool.exists(target.path) { return relative }
            try? manager.createDirectory(at: sessionAssetsDir, withIntermediateDirectories: true)
            do {
                try data.write(to: target, options: [])
                fileCount += 1
                return relative
            } catch {
                return nil
            }
        }
    }
}
