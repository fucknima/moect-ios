//
//  WeChatStore.swift
//  Moect
//
//  Reads one WeChat account: snapshots its databases out of the live
//  container, loads contacts and sessions, and decodes Chat_<hash> rows.
//

import Foundation
import Darwin

enum WeChatStoreError: LocalizedError {
    case encryptedDatabase
    case missingDatabase
    case snapshotFailed(String)

    var errorDescription: String? {
        switch self {
        case .encryptedDatabase:
            return "MM.sqlite 不是明文 SQLite（可能是 SQLCipher 加密库），当前版本无法直接读取。"
        case .missingDatabase:
            return "找不到微信聊天数据库 MM.sqlite。"
        case .snapshotFailed(let reason):
            return "创建数据库快照失败：\(reason)"
        }
    }
}

final class WeChatAccountStore {
    let account: WeChatAccount
    let shareRoot: String?
    let accountHash: String
    let selfName: String

    private var snapshotDir: String
    private var messagePath: String
    private let snapshotUnique: String
    private var messageDBs: [SQLiteDB] = []
    private var shardNames: [String] = []
    private var contactDB: SQLiteDB?
    private var sessionDB: SQLiteDB?

    private(set) var contacts: [String: Contact] = [:]       // usrName -> Contact
    private var hashIndex: [String: String] = [:]            // md5(usrName) -> usrName
    private(set) var chatTables: Set<String> = []            // hashes with Chat_ tables
    private var messageSelectCache: [String: MessageColumnSet] = [:]
    private var shardCache: [String: [SQLiteDB]] = [:]
    private var ftsDB: SQLiteDB?
    private var ftsLoaded = false
    private var ftsTables: [String] = []
    private var ftsUserIDs: [String: Int64] = [:]
    private var ftsCache: [String: String] = [:]
    private var ftsMisses = Set<String>()
    private let ftsLock = NSLock()
    private var ftsLogs = 0

    init(account: WeChatAccount, shareRoot: String?) {
        self.account = account
        self.shareRoot = shareRoot
        self.accountHash = account.folderHash
        let unique = account.id + "-" + String(UUID().uuidString.prefix(8))
        self.snapshotUnique = unique
        let defaultDir = AppSettings.snapshotsURL.appendingPathComponent(unique, isDirectory: true).path
        self.snapshotDir = defaultDir
        self.messagePath = PathTool.join(defaultDir, "DB/MM.sqlite")
        self.selfName = account.nickname?.isEmpty == false ? account.nickname! : "我"
    }

    deinit {
        closeDatabases()
    }

    func closeDatabases() {
        for db in messageDBs { db.close() }
        messageDBs = []
        shardNames = []
        shardCache = [:]
        contactDB?.close()
        sessionDB?.close()
        contactDB = nil
        sessionDB = nil
        ftsDB?.close()
        ftsDB = nil
        ftsLoaded = false
        ftsTables = []
        ftsUserIDs = [:]
        ftsCache = [:]
        ftsMisses = []
        try? FileManager.default.removeItem(atPath: snapshotDir)
    }

    // MARK: - Prepare

    func prepare() throws {
        guard account.isPlainDatabase else { throw WeChatStoreError.encryptedDatabase }
        try prepareSnapshotDirectory()
        // The sandbox extension can be missing or stale; the probe is the DB
        // file itself (a real read), not the directory (listing alone can be
        // allowed by the Containers tree grant without letting us read data).
        try? SandboxBroker.shared.ensureAccess(account.containerPath, probe: account.dbPath, retries: 4)
        do {
            try makeSnapshot()
        } catch {
            // One more try after re-consuming, in case the extension went
            // away between the check above and the copy.
            do {
                try SandboxBroker.shared.ensureAccess(account.containerPath, probe: account.dbPath, retries: 4)
            } catch {
                throw error
            }
            try makeSnapshot()
        }
        guard PathTool.exists(messagePath) else { throw WeChatStoreError.missingDatabase }
        // Snapshots are our own copies, so open them read-write: SQLite can
        // then recover or checkpoint the copied WAL/SHM pair. Newer WeChat
        // splits Chat_ tables across MM.sqlite and message_N.sqlite, so open
        // every shard that was snapshotted.
        messageDBs = []
        for name in shardNames {
            let path = PathTool.join(snapshotDir, "DB/\(name)")
            guard PathTool.exists(path) else { continue }
            do {
                messageDBs.append(try SQLiteDB(path: path, readonly: false))
            } catch {
                Log.error("shard open failed \(name): \(error.localizedDescription)")
            }
        }
        guard !messageDBs.isEmpty else { throw WeChatStoreError.missingDatabase }
        let contactSnap = PathTool.join(snapshotDir, "DB/WCDB_Contact.sqlite")
        if PathTool.exists(contactSnap) {
            contactDB = try? SQLiteDB(path: contactSnap, readonly: false)
        }
        let sessionSnap = PathTool.join(snapshotDir, "session/session.db")
        if PathTool.exists(sessionSnap) {
            sessionDB = try? SQLiteDB(path: sessionSnap, readonly: false)
        }
        loadContacts()
        chatTables = loadChatTables()
        Log.info("store ready \(account.id): contacts=\(contacts.count) chatTables=\(chatTables.count)")
    }

    /// Pick a writable place for the snapshot: Library/Caches first, then
    /// Documents, then tmp. Each candidate is created and write-tested so a
    /// surprising failure names the directory and the errno instead of
    /// surfacing later as a generic "cannot write".
    private func prepareSnapshotDirectory() throws {
        let manager = FileManager.default
        let candidates: [URL] = [
            AppSettings.snapshotsURL.appendingPathComponent(snapshotUnique, isDirectory: true),
            AppSettings.documentsURL.appendingPathComponent("Snapshots/\(snapshotUnique)", isDirectory: true),
            URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("MoectSnapshots/\(snapshotUnique)", isDirectory: true),
        ]
        var failures: [String] = []
        for dir in candidates {
            let dirPath = dir.path
            let dbDir = PathTool.join(dirPath, "DB")
            do {
                try manager.createDirectory(atPath: dbDir, withIntermediateDirectories: true)
                try manager.createDirectory(atPath: PathTool.join(dirPath, "session"), withIntermediateDirectories: true)
                let probe = PathTool.join(dbDir, ".probe")
                try Data("ok".utf8).write(to: URL(fileURLWithPath: probe), options: [])
                try? manager.removeItem(atPath: probe)
                snapshotDir = dirPath
                messagePath = PathTool.join(dirPath, "DB/MM.sqlite")
                if dirPath != candidates[0].path {
                    Log.info("snapshot dir fallback: \(dirPath)")
                } else {
                    Log.info("snapshot dir ready: \(dirPath)")
                }
                return
            } catch {
                failures.append("\(PathTool.short(dirPath))：\(error.localizedDescription)")
            }
        }
        throw WeChatStoreError.snapshotFailed("没有可写的快照目录（\(failures.joined(separator: "；"))）")
    }

    static func posixDescription(_ action: String, _ path: String, _ code: Int32) -> String {
        let reason = String(cString: strerror(code))
        if code == ENOSPC {
            return "设备存储空间不足，\(action) \(PathTool.name(of: path)) 失败（errno 28）"
        }
        return "\(action) \(PathTool.name(of: path)) 失败（errno \(code)：\(reason)）"
    }

    /// Plain POSIX open/read/write copy. `FileManager.copyItem` goes through
    /// copyfile(3) and metadata preservation, which can be refused under the
    /// sandbox extensions hotd0g hands out; and a POSIX failure gives us an
    /// errno to report instead of a generic Cocoa message.
    static func copyFileContents(from source: String, to target: String) throws {
        let input = open(source, O_RDONLY | O_CLOEXEC)
        guard input >= 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: WeChatAccountStore.posixDescription("打开", source, code)])
        }
        defer { close(input) }

        if FileManager.default.fileExists(atPath: target) {
            try? FileManager.default.removeItem(atPath: target)
        }
        let output = open(target, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard output >= 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: WeChatAccountStore.posixDescription("写入", target, code)])
        }
        defer { close(output) }

        let chunkSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 1)
        defer { buffer.deallocate() }
        while true {
            let count = read(input, buffer, chunkSize)
            if count < 0 {
                if errno == EINTR { continue }
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                              userInfo: [NSLocalizedDescriptionKey: WeChatAccountStore.posixDescription("读取", source, code)])
            }
            if count == 0 { break }
            var offset = 0
            while offset < count {
                let written = write(output, buffer.advanced(by: offset), count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                                  userInfo: [NSLocalizedDescriptionKey: WeChatAccountStore.posixDescription("写入", target, code)])
                }
                offset += written
            }
        }
    }

    /// MM.sqlite plus message_<digits>.sqlite in the account's DB folder.
    private func shardFiles(in directory: String) -> [String] {
        var names: [String] = []
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) {
            for entry in entries {
                if entry == "MM.sqlite" {
                    names.append(entry)
                } else if entry.hasPrefix("message_"), entry.hasSuffix(".sqlite") {
                    let digits = entry.dropFirst("message_".count).dropLast(".sqlite".count)
                    if !digits.isEmpty, digits.allSatisfy({ $0.isNumber }) {
                        names.append(entry)
                    }
                }
            }
        }
        return names.sorted()
    }

    private func makeSnapshot() throws {
        let manager = FileManager.default

        func copy(_ source: String, to relative: String) throws {
            let target = PathTool.join(snapshotDir, relative)
            guard PathTool.exists(source) else { return }
            try? manager.createDirectory(atPath: PathTool.parent(of: target), withIntermediateDirectories: true)
            if PathTool.exists(target) { try? manager.removeItem(atPath: target) }
            do {
                try WeChatAccountStore.copyFileContents(from: source, to: target)
            } catch {
                throw WeChatStoreError.snapshotFailed("\(relative): \(error.localizedDescription)")
            }
        }

        // Message shards: MM.sqlite plus message_N.sqlite (newer WeChat splits
        // Chat_ tables across files). Copy every shard with its WAL/SHM pair.
        let dbDir = PathTool.parent(of: account.dbPath)
        var names = shardFiles(in: dbDir)
        if !names.contains("MM.sqlite") { names.insert("MM.sqlite", at: 0) }
        shardNames = names
        Log.info("message shards: \(names.joined(separator: ", "))")
        for name in names {
            let source = PathTool.join(dbDir, name)
            try copy(source, to: "DB/\(name)")
            try copy(source + "-wal", to: "DB/\(name)-wal")
            try copy(source + "-shm", to: "DB/\(name)-shm")
        }

        if let contactPath = account.contactDBPath {
            try copy(contactPath, to: "DB/WCDB_Contact.sqlite")
            try copy(contactPath + "-wal", to: "DB/WCDB_Contact.sqlite-wal")
            try copy(contactPath + "-shm", to: "DB/WCDB_Contact.sqlite-shm")
        }
        if let sessionPath = account.sessionDBPath {
            try copy(sessionPath, to: "session/session.db")
            try copy(sessionPath + "-wal", to: "session/session.db-wal")
        }

        // Without the WCDB zstd dictionary, the client's search index is the
        // only place a compressed body's text may survive in the clear.
        if WXMessageDictionary.shared.dictionary() == nil {
            let ftsRoot = PathTool.join(account.documentsPath, "fts")
            let ftsPath = PathTool.join(ftsRoot, "fts_message.db")
            if PathTool.exists(ftsPath) {
                Log.info("fts snapshot: bytes=\(PathTool.fileSize(ftsPath))")
                do {
                    try copy(ftsPath, to: "fts/fts_message.db")
                    try copy(ftsPath + "-wal", to: "fts/fts_message.db-wal")
                    try copy(ftsPath + "-shm", to: "fts/fts_message.db-shm")
                    Log.info("fts snapshot copied: \(PathTool.fileSize(PathTool.join(snapshotDir, "fts/fts_message.db")))")
                } catch {
                    Log.error("fts snapshot failed: \(error.localizedDescription)")
                }
            } else {
                Log.info("fts snapshot: no fts_message.db")
            }
        }
    }


    // MARK: - Contacts

    private func loadContacts() {
        var loaded: [String: Contact] = [:]
        var databases: [SQLiteDB] = []
        if let contactDB { databases.append(contactDB) }
        if let first = messageDBs.first { databases.append(first) }
        for db in databases {
            for table in ["Friend", "OpenIMContact"] where db.hasTable(table) {
                let columns = db.columnNames(of: table)
                guard columns.contains("userName") else { continue }
                let select = [
                    "userName",
                    columns.contains("dbContactRemark") ? "dbContactRemark" : "NULL",
                    columns.contains("dbContactChatRoom") ? "dbContactChatRoom" : "NULL",
                    columns.contains("dbContactHeadImage") ? "dbContactHeadImage" : "NULL",
                    columns.contains("type") ? "type" : "NULL",
                ].joined(separator: ", ")
                let rows = (try? db.query("SELECT \(select) FROM \(table)")) ?? []
                for row in rows {
                    guard let usrName = row.first?.stringValue, !usrName.isEmpty else { continue }
                    if loaded[usrName] != nil { continue }
                    let contact = ContactParser.parse(
                        usrName: usrName,
                        remarkBlob: row.count > 1 ? row[1].dataValue : nil,
                        chatroomBlob: row.count > 2 ? row[2].dataValue : nil,
                        headBlob: row.count > 3 ? row[3].dataValue : nil,
                        type: row.count > 4 ? Int(row[4].intValue ?? 0) : nil
                    )
                    loaded[usrName] = contact
                }
            }
        }
        contacts = loaded
        hashIndex = [:]
        for (usrName, _) in loaded {
            hashIndex[md5Hex(usrName)] = usrName
        }
    }

    func contact(for usrName: String) -> Contact? {
        contacts[usrName]
    }

    func contact(forHash hash: String) -> Contact? {
        guard let usrName = hashIndex[hash] else { return nil }
        return contacts[usrName]
    }

    func displayName(forUsrName usrName: String) -> String {
        if usrName == account.wxid { return selfName }
        if let contact = contacts[usrName] {
            let name = contact.displayName
            if !name.isEmpty { return name }
        }
        return usrName
    }

    func displayName(forSender senderId: String, in session: ChatSession) -> String {
        if let memberName = session.members[senderId], !memberName.isEmpty {
            return memberName
        }
        if let contact = contacts[senderId], !contact.displayName.isEmpty {
            return contact.displayName
        }
        return senderId
    }

    // MARK: - Chat tables

    private func loadChatTables() -> Set<String> {
        var hashes = Set<String>()
        var totalTables = 0
        for db in messageDBs {
            let tables = db.tableNames()
            totalTables += tables.count
            for table in tables where table.hasPrefix("Chat_") {
                let suffix = String(table.dropFirst(5))
                if suffix.count == 32 {
                    hashes.insert(suffix)
                }
            }
        }
        Log.info("loadChatTables: dbs=\(messageDBs.count) tables=\(totalTables) chat=\(hashes.count)")
        if hashes.isEmpty, let first = messageDBs.first {
            let sample = first.tableNames().prefix(24).joined(separator: ", ")
            Log.info("no Chat_ tables; sample: \(sample)")
        }
        return hashes
    }

    // MARK: - Sessions

    func loadSessions() -> [ChatSession] {
        var drafts: [String: SessionDraft] = [:]
        var order: [String] = []

        // 1. session.db SessionAbstract gives the user-visible ordering.
        if let db = sessionDB, db.hasTable("SessionAbstract") {
            let columns = db.columnNames(of: "SessionAbstract")
            let select = [
                columns.contains("ConStrRes1") ? "ConStrRes1" : "NULL",
                columns.contains("CreateTime") ? "CreateTime" : "0",
                columns.contains("unreadcount") ? "unreadcount" : "0",
                columns.contains("UsrName") ? "UsrName" : "''",
            ].joined(separator: ", ")
            let rows = (try? db.query("SELECT \(select) FROM SessionAbstract")) ?? []
            for row in rows {
                let usrName = row[3].stringValue ?? ""
                let hash = usrName.isEmpty ? "" : md5Hex(usrName)
                let extFileName = row[0].stringValue ?? ""
                var draft = SessionDraft(usrName: usrName,
                                         hash: hash,
                                         extFileName: extFileName,
                                         createTime: Int64(row[1].intValue ?? 0),
                                         unread: Int(row[2].intValue ?? 0))
                if !extFileName.isEmpty {
                    parseCellData(extFileName: extFileName, into: &draft)
                }
                if draft.usrName.isEmpty, !draft.hash.isEmpty {
                    // Cell data can carry the usrName when SessionAbstract lacks it.
                    draft.usrName = draft.usrNameFromCell
                }
                let key = draft.usrName.isEmpty ? draft.hash : draft.usrName
                if !key.isEmpty {
                    drafts[key] = draft
                    order.append(key)
                }
            }
        }

        // 2. Chat tables in MM.sqlite that SessionAbstract didn't list.
        for hash in chatTables {
            if drafts.values.contains(where: { $0.hash == hash }) { continue }
            let usrName = hashIndex[hash] ?? ""
            let key = usrName.isEmpty ? hash : usrName
            var draft = SessionDraft(usrName: usrName,
                                     hash: hash,
                                     extFileName: "",
                                     createTime: 0,
                                     unread: 0)
            draft.isOrphan = true
            drafts[key] = draft
            order.append(key)
        }

        var sessions: [ChatSession] = []
        for key in order {
            guard let draft = drafts[key] else { continue }
            guard let session = makeSession(draft) else { continue }
            sessions.append(session)
        }

        sessions.sort { lhs, rhs in
            let l = lhs.lastTime ?? .distantPast
            let r = rhs.lastTime ?? .distantPast
            if l != r { return l > r }
            return lhs.displayName.localizedCompare(rhs.displayName) == .orderedAscending
        }
        return sessions
    }

    private func makeSession(_ draft: SessionDraft) -> ChatSession? {
        var usrName = draft.usrName.isEmpty ? draft.usrNameFromCell : draft.usrName
        var hash = draft.hash
        if usrName.isEmpty, !hash.isEmpty, let mapped = hashIndex[hash] {
            usrName = mapped
        }
        if usrName.isEmpty {
            usrName = "未知会话 \(hash.prefix(8))"
        }
        if hash.isEmpty { hash = md5Hex(usrName) }

        guard chatTables.contains(hash) else { return nil }
        let table = "Chat_\(hash)"
        let dbs = shards(for: hash)
        guard !dbs.isEmpty else { return nil }
        var count = 0
        var lastRow: [SQLValue]?
        for db in dbs {
            count += Int(db.scalarInt("SELECT COUNT(*) FROM \"\(table)\""))
            if let first = (try? db.query("SELECT CreateTime, Des, Message, Type, MesLocalID FROM \"\(table)\" ORDER BY CreateTime DESC, MesLocalID DESC LIMIT 1"))?.first {
                if WeChatAccountStore.isNewer(first, than: lastRow) {
                    lastRow = first
                }
            }
        }
        if count == 0 { return nil }

        let contact = contacts[usrName]
        let isGroup = usrName.hasSuffix("@chatroom") || usrName.hasSuffix("@im.chatroom")
        let isOfficial = contact?.isOfficial ?? usrName.hasPrefix("gh_")

        var members = contact?.members ?? [:]
        for (key, value) in draft.members where members[key] == nil {
            members[key] = value
        }

        var displayName = ""
        if let contact, !contact.displayName.isEmpty, contact.displayName != usrName {
            displayName = contact.displayName
        }
        if displayName.isEmpty, !draft.displayName.isEmpty {
            displayName = draft.displayName
        }
        if displayName.isEmpty, isGroup, !draft.memberIds.isEmpty {
            let names = draft.memberIds.compactMap { id -> String? in
                if let member = members[id], !member.isEmpty { return member }
                if let c = contacts[id], !c.displayName.isEmpty { return c.displayName }
                return nil
            }
            if !names.isEmpty {
                displayName = names.prefix(4).joined(separator: "、")
                if names.count > 4 { displayName += " 等" }
            }
        }
        if displayName.isEmpty {
            displayName = contact?.displayName ?? usrName
        }

        var lastTime: Date?
        var lastText = ""
        if let lastRow {
            let unix = lastRow[0].intValue ?? 0
            if unix > 0 { lastTime = Date(timeIntervalSince1970: TimeInterval(unix)) }
            let des = Int(lastRow[1].intValue ?? 0)
            let decodedLast = MessageBodyDecoder.decode(lastRow[2])
            let type = Int(lastRow[3].intValue ?? 0)
            let msgId = lastRow[4].intValue ?? 0
            var raw = decodedLast.text
            if decodedLast.failed {
                if let fts = ftsText(hash: hash, localId: msgId, created: unix), !fts.isEmpty {
                    raw = fts
                }
            }
            lastText = previewText(raw: raw, type: type, des: des, isGroup: isGroup,
                                   hash: hash, messageId: msgId, members: members)
        }
        if lastText.isEmpty, !draft.lastText.isEmpty {
            lastText = draft.lastText
        }
        if lastTime == nil, draft.createTime > 0 {
            lastTime = Date(timeIntervalSince1970: TimeInterval(draft.createTime))
        }

        let avatar = MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                              accountHash: accountHash,
                                              shareRoot: shareRoot,
                                              contactHash: hash,
                                              contactName: usrName)

        return ChatSession(id: usrName,
                           usrName: usrName,
                           hash: hash,
                           displayName: displayName.isEmpty ? usrName : displayName,
                           isGroup: isGroup,
                           isOfficial: isOfficial,
                           lastTime: lastTime,
                           lastText: lastText,
                           unread: draft.unread,
                           messageCount: count,
                           members: members,
                           avatarPath: avatar)
    }

    private func previewText(raw: String, type: Int, des: Int, isGroup: Bool,
                             hash: String, messageId: Int64, members: [String: String]) -> String {
        var body = raw
        if isGroup, des != 0, let (sender, _, rest) = splitGroupSender(body) {
            body = rest
            let name = members[sender] ?? contacts[sender]?.displayName ?? sender
            let media = MediaResolver(documentsPath: account.documentsPath,
                                      accountHash: accountHash,
                                      shareRoot: shareRoot,
                                      chatHash: hash,
                                      messageId: messageId)
            let decoded = MessageDecoder.decode(rawType: type, content: body, media: media)
            var text = decoded.text.replacingOccurrences(of: "\n", with: " ")
            if text.count > 40 { text = String(text.prefix(40)) + "…" }
            return "\(name): \(WeChatEmoji.render(text))"
        }
        let media = MediaResolver(documentsPath: account.documentsPath,
                                  accountHash: accountHash,
                                  shareRoot: shareRoot,
                                  chatHash: hash,
                                  messageId: messageId)
        let decoded = MessageDecoder.decode(rawType: type, content: body, media: media)
        var text = decoded.text.replacingOccurrences(of: "\n", with: " ")
        if text.count > 48 { text = String(text.prefix(48)) + "…" }
        return WeChatEmoji.render(text)
    }

    // MARK: - Cell data

    private struct SessionDraft {
        var usrName: String
        var hash: String
        var extFileName: String
        var createTime: Int64
        var unread: Int
        var displayName: String = ""
        var memberIds: [String] = []
        var members: [String: String] = [:]
        var lastText: String = ""
        var usrNameFromCell: String = ""
        var isOrphan = false
    }

    private func parseCellData(extFileName: String, into draft: inout SessionDraft) {
        var relative = extFileName
        while relative.hasPrefix("/") { relative.removeFirst() }
        guard !relative.isEmpty else { return }
        let path = PathTool.join(account.documentsPath, relative)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else { return }
        let blob = ProtobufBlob(data)

        if draft.usrName.isEmpty, let usrName = blob.pathString([1, 1, 1]) {
            draft.usrNameFromCell = usrName
        }
        if let ids = blob.pathString([1, 3]), !ids.isEmpty {
            draft.memberIds = ContactParser.memberIds(from: ids)
        }
        if let name = blob.pathString([1, 1, 6]), !name.isEmpty {
            draft.displayName = name
        } else if let name = blob.pathString([1, 1, 4]), !name.isEmpty {
            draft.displayName = name
        }
        if let xml = blob.pathString([1, 5]), !xml.isEmpty {
            draft.members.merge(ContactParser.parseMembersXML(xml)) { old, _ in old }
        }
        if let last = blob.pathString([2, 11]) ?? blob.pathString([2, 10]), !last.isEmpty {
            draft.lastText = last.replacingOccurrences(of: "\n", with: " ")
        }
    }

    // MARK: - Messages

    private static let messageColumns = "MesLocalID, MesSvrID, CreateTime, Type, Des, Message"

    private struct MessageColumnSet {
        let select: String
        let id: String
        let time: String
        let message: String
        let hasCompression: Bool
    }

    /// Resolve the six columns we need against the table's real schema, so a
    /// casing or naming change does not silently empty the chat. Falls back
    /// to the classic names when anything looks unfamiliar.
    private func messageColumns(for table: String, db: SQLiteDB) -> MessageColumnSet {
        let cacheKey = table + "|" + db.path
        if let cached = messageSelectCache[cacheKey] { return cached }
        let actual = db.columnNames(of: table)
        let lower = actual.map { $0.lowercased() }
        // WCDB stores the compression flag for a compressed column in
        // WCDB_CT_<column> (2 = zstd dictionary, 4 = plain zstd).
        var ctColumn: String?
        if let index = lower.firstIndex(where: { $0.hasPrefix("wcdb_ct_") && ($0.contains("message") || $0.contains("content") || $0.contains("msg")) }) {
            ctColumn = actual[index].replacingOccurrences(of: "\"", with: "\"\"")
        }
        func columnSet(_ picked: [String]) -> MessageColumnSet {
            var parts = picked
            if let ctColumn { parts.append("\"\(ctColumn)\"") }
            return MessageColumnSet(select: parts.joined(separator: ", "),
                                    id: picked[0],
                                    time: picked[2],
                                    message: picked[5],
                                    hasCompression: ctColumn != nil)
        }
        let aliases: [[String]] = [
            ["meslocalid", "local_id", "msg_local_id", "message_local_id"],
            ["messvrid", "server_id", "msg_svr_id", "svr_id"],
            ["createtime", "create_time", "timestamp", "msg_create_time"],
            ["type", "local_type", "msg_type", "message_type"],
            ["des", "is_sender", "is_sender_", "direction"],
            ["message", "content", "message_content", "msg_content"],
        ]
        var picked: [String] = []
        for options in aliases {
            guard let index = lower.firstIndex(where: { options.contains($0) }) else {
                let fallback = columnSet(["\"MesLocalID\"", "\"MesSvrID\"", "\"CreateTime\"", "\"Type\"", "\"Des\"", "\"Message\""])
                messageSelectCache[cacheKey] = fallback
                return fallback
            }
            let escaped = actual[index].replacingOccurrences(of: "\"", with: "\"\"")
            picked.append("\"\(escaped)\"")
        }
        let result = columnSet(picked)
        messageSelectCache[cacheKey] = result
        return result
    }

    private func shards(for hash: String) -> [SQLiteDB] {
        let table = "Chat_\(hash)"
        if let cached = shardCache[table] { return cached }
        let result = messageDBs.filter { $0.hasTable(table) }
        shardCache[table] = result
        return result
    }

    /// Compare two message rows (CreateTime, then MesLocalID).
    static func isNewer(_ a: [SQLValue], than b: [SQLValue]?) -> Bool {
        guard let b else { return true }
        let ta = a.count > 2 ? (a[2].intValue ?? 0) : 0
        let tb = b.count > 2 ? (b[2].intValue ?? 0) : 0
        if ta != tb { return ta > tb }
        let ia = a.first?.intValue ?? 0
        let ib = b.first?.intValue ?? 0
        return ia > ib
    }

    private static func sortRowsAscending(_ rows: [[SQLValue]]) -> [[SQLValue]] {
        rows.sorted { a, b in
            let ta = a.count > 2 ? (a[2].intValue ?? 0) : 0
            let tb = b.count > 2 ? (b[2].intValue ?? 0) : 0
            if ta != tb { return ta < tb }
            let ia = a.first?.intValue ?? 0
            let ib = b.first?.intValue ?? 0
            return ia < ib
        }
    }

    private static func sortRowsDescending(_ rows: [[SQLValue]]) -> [[SQLValue]] {
        rows.sorted { a, b in
            let ta = a.count > 2 ? (a[2].intValue ?? 0) : 0
            let tb = b.count > 2 ? (b[2].intValue ?? 0) : 0
            if ta != tb { return ta > tb }
            let ia = a.first?.intValue ?? 0
            let ib = b.first?.intValue ?? 0
            return ia > ib
        }
    }

    /// Newest `limit` messages starting at `offset` (counted from the newest),
    /// merged across every shard that has the chat table. Returned oldest-first.
    func messages(for session: ChatSession, limit: Int = 300, offset: Int = 0) -> [ChatMessage] {
        guard chatTables.contains(session.hash) else { return [] }
        let table = "Chat_\(session.hash)"
        let dbs = shards(for: session.hash)
        guard !dbs.isEmpty else { return [] }
        let want = offset + limit
        var merged: [[SQLValue]] = []
        for db in dbs {
            let columns = messageColumns(for: table, db: db)
            let sql = "SELECT \(columns.select) FROM \"\(table)\" ORDER BY \(columns.time) DESC, \(columns.id) DESC LIMIT ?"
            let rows = (try? db.query(sql, [.integer(Int64(want))])) ?? []
            merged.append(contentsOf: rows)
        }
        let sorted = WeChatAccountStore.sortRowsDescending(merged)
        let slice = sorted.dropFirst(offset).prefix(limit)
        var out: [ChatMessage] = []
        out.reserveCapacity(slice.count)
        for row in slice {
            if let message = makeMessage(row: row, session: session) {
                out.append(message)
            }
        }
        return out.reversed()
    }

    func messageCount(for session: ChatSession) -> Int {
        guard chatTables.contains(session.hash) else { return 0 }
        let table = "Chat_\(session.hash)"
        return shards(for: session.hash).reduce(0) { $0 + Int($1.scalarInt("SELECT COUNT(*) FROM \"\(table)\"")) }
    }

    func searchMessages(in session: ChatSession, keyword: String, limit: Int = 300) -> [ChatMessage] {
        guard chatTables.contains(session.hash), !keyword.isEmpty else { return [] }
        let pattern = "%\(keyword)%"
        let table = "Chat_\(session.hash)"
        let dbs = shards(for: session.hash)
        guard !dbs.isEmpty else { return [] }
        var merged: [[SQLValue]] = []
        for db in dbs {
            let columns = messageColumns(for: table, db: db)
            let sql = "SELECT \(columns.select) FROM \"\(table)\" WHERE \(columns.message) LIKE ? ORDER BY \(columns.time) ASC, \(columns.id) ASC LIMIT ?"
            let rows = (try? db.query(sql, [.text(pattern), .integer(Int64(limit))])) ?? []
            merged.append(contentsOf: rows)
        }
        let sorted = WeChatAccountStore.sortRowsAscending(merged).prefix(limit)
        return sorted.compactMap { makeMessage(row: $0, session: session) }
    }

    func messages(for session: ChatSession, options: ExportOptions) -> [ChatMessage] {
        guard chatTables.contains(session.hash) else { return [] }
        let table = "Chat_\(session.hash)"
        let dbs = shards(for: session.hash)
        guard !dbs.isEmpty else { return [] }
        var merged: [[SQLValue]] = []
        for db in dbs {
            let columns = messageColumns(for: table, db: db)
            let sql = "SELECT \(columns.select) FROM \"\(table)\" ORDER BY \(columns.time) ASC, \(columns.id) ASC"
            let rows = (try? db.query(sql)) ?? []
            merged.append(contentsOf: rows)
        }
        let sorted = WeChatAccountStore.sortRowsAscending(merged)
        var out: [ChatMessage] = []
        out.reserveCapacity(sorted.count)
        for row in sorted {
            if let message = makeMessage(row: row, session: session) {
                if options.includes(message.time) {
                    out.append(message)
                }
            }
        }
        return out
    }

    private func makeMessage(row: [SQLValue], session: ChatSession) -> ChatMessage? {
        guard row.count >= 6 else { return nil }
        let localId = row[0].intValue ?? 0
        let serverId = row[1].intValue ?? 0
        let unix = row[2].intValue ?? 0
        let type = Int(row[3].intValue ?? 0)
        let des = Int(row[4].intValue ?? 0)
        let compressionType: Int? = row.count >= 7 ? Int(row[6].intValue ?? 0) : nil
        var decodedBody = MessageBodyDecoder.decode(row[5], compressionType: compressionType)
        if decodedBody.failed {
            if let fts = ftsText(hash: session.hash, localId: localId, created: unix), !fts.isEmpty {
                ftsLock.lock()
                let shouldLog = ftsLogs < 8
                if shouldLog { ftsLogs += 1 }
                ftsLock.unlock()
                if shouldLog {
                    Log.info("fts fallback: type=\(type) bytes=\(fts.count) head=\(fts.prefix(140))")
                }
                decodedBody = MessageBodyDecoder.Decoded(text: fts, compressed: true, failed: false, dictID: decodedBody.dictID)
            }
        }
        let raw = decodedBody.text

        var body = raw
        var senderId: String?
        if session.isGroup, des != 0, let (prefix, _, rest) = splitGroupSender(body) {
            senderId = prefix
            body = rest
        }

        let media = MediaResolver(documentsPath: account.documentsPath,
                                  accountHash: accountHash,
                                  shareRoot: shareRoot,
                                  chatHash: session.hash,
                                  messageId: localId)
        let decoded = MessageDecoder.decode(rawType: type, content: body, media: media, bodyUnavailable: decodedBody.failed)
        let isOutgoing = des == 0 || session.usrName == account.wxid

        let senderName: String
        if isOutgoing {
            senderName = selfName
        } else if session.isGroup {
            if let senderId, !senderId.isEmpty {
                senderName = displayName(forSender: senderId, in: session)
            } else {
                senderName = session.displayName
            }
        } else {
            senderName = session.displayName
        }

        return ChatMessage(id: localId,
                           serverId: serverId,
                           time: Date(timeIntervalSince1970: TimeInterval(unix)),
                           rawType: type,
                           kind: decoded.kind,
                           isOutgoing: isOutgoing,
                           senderId: senderId,
                           senderName: senderName,
                           text: decoded.text,
                           title: decoded.title,
                           subtitle: decoded.subtitle,
                           linkURL: decoded.linkURL,
                           imagePath: decoded.imagePath,
                           thumbPath: decoded.thumbPath,
                           mediaPath: decoded.mediaPath,
                           voiceSeconds: decoded.voiceSeconds,
                           appType: decoded.appType,
                           rawContent: raw)
    }

    /// Group messages from other members start with "wxid:\n".
    private func splitGroupSender(_ content: String) -> (sender: String, marker: String, rest: String)? {
        guard let range = content.range(of: ":\n") else { return nil }
        let prefix = String(content[..<range.lowerBound])
        guard !prefix.isEmpty, prefix.count <= 64 else { return nil }
        guard !prefix.contains("<"), !prefix.contains(">") else { return nil }
        if prefix.rangeOfCharacter(from: .whitespacesAndNewlines) != nil { return nil }
        let rest = String(content[range.upperBound...])
        return (sender: prefix, marker: ":\n", rest: rest)
    }

    // MARK: - Search index fallback (compressed bodies)

    private func loadFTSIfNeeded() {
        ftsLock.lock()
        if ftsLoaded {
            ftsLock.unlock()
            return
        }
        ftsLoaded = true
        ftsLock.unlock()

        let path = PathTool.join(snapshotDir, "fts/fts_message.db")
        guard PathTool.exists(path) else {
            Log.info("fts ready: snapshot missing at \(PathTool.short(path))")
            return
        }
        let opened: SQLiteDB
        do {
            opened = try SQLiteDB(path: path, readonly: false)
        } catch {
            Log.error("fts open failed: \(error.localizedDescription)")
            return
        }
        let db = opened
        var tables: [String] = []
        if let rows = try? db.query("SELECT name FROM sqlite_master WHERE type='table'") {
            for row in rows {
                guard let name = row.first?.stringValue else { continue }
                if name.hasPrefix("fts5_message_table_") && name.hasSuffix("_content") {
                    tables.append(name)
                }
            }
        }
        var users: [String: Int64] = [:]
        if db.hasTable("fts_username_id"), let rows = try? db.query("SELECT usernameid, UsrName FROM fts_username_id") {
            for row in rows {
                guard let uid = row.first?.intValue,
                      row.count > 1,
                      let usr = row[1].stringValue,
                      !usr.isEmpty else { continue }
                users[md5Hex(usr)] = uid
            }
        }
        ftsLock.lock()
        ftsDB = db
        ftsTables = tables
        ftsUserIDs = users
        ftsLock.unlock()
        if tables.isEmpty {
            let names = (try? db.query("SELECT name FROM sqlite_master WHERE type='table'"))?
                .compactMap { $0.first?.stringValue }.prefix(16).joined(separator: ",") ?? ""
            Log.info("fts ready: 0 tables; names=[\(names)]")
        } else {
            Log.info("fts ready: tables=\(tables.count) users=\(users.count)")
        }
    }

    private func ftsText(hash: String, localId: Int64, created: Int64) -> String? {
        let key = "\(hash)|\(localId)|\(created)"
        ftsLock.lock()
        if let cached = ftsCache[key] {
            ftsLock.unlock()
            return cached
        }
        if ftsMisses.contains(key) {
            ftsLock.unlock()
            return nil
        }
        ftsLock.unlock()

        loadFTSIfNeeded()
        ftsLock.lock()
        let db = ftsDB
        let tables = ftsTables
        let userID = ftsUserIDs[hash]
        ftsLock.unlock()
        guard let db, let userID, !tables.isEmpty else {
            ftsLock.lock(); ftsMisses.insert(key); ftsLock.unlock()
            return nil
        }

        var found: String?
        for table in tables {
            if let rows = try? db.query("SELECT c0 FROM \"\(table)\" WHERE c1 = ? AND c2 = ? AND c5 = ? LIMIT 1",
                                        [.integer(created), .integer(localId), .integer(userID)]),
               let value = rows.first?.first?.stringValue,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                found = value
                break
            }
        }
        ftsLock.lock()
        if let found { ftsCache[key] = found } else { ftsMisses.insert(key) }
        ftsLock.unlock()
        return found
    }

    // MARK: - Avatars

    func avatarPath(for session: ChatSession) -> String? {
        MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                 accountHash: accountHash,
                                 shareRoot: shareRoot,
                                 contactHash: session.hash,
                                 contactName: session.usrName)
    }

    func accountAvatarPath() -> String? {
        let candidates = [account.wxid, accountHash].compactMap { $0 }
        for value in candidates {
            let hash = value.count == 32 ? value : md5Hex(value)
            if let path = MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                                   accountHash: accountHash,
                                                   shareRoot: shareRoot,
                                                   contactHash: hash,
                                                   contactName: value) {
                return path
            }
        }
        return nil
    }
}
