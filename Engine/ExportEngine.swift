//
//  ExportEngine.swift
//  Moect
//
//  One export run: snapshot account -> write selected format -> optional ZIP.
//

import Foundation

struct ExportOutput {
    let folderURL: URL
    let shareURL: URL
    let isZip: Bool
    let messageCount: Int
    let fileCount: Int
    let byteSize: Int64
}

enum ExportEngine {
    static func run(request: ExportRequest, progress: @escaping (Double, String) -> Void) throws -> ExportOutput {
        let store = WeChatAccountStore(account: request.account, shareRoot: request.shareRoot)
        try store.prepare()
        defer { store.closeDatabases() }

        let manager = FileManager.default
        try manager.createDirectory(at: AppSettings.exportsURL, withIntermediateDirectories: true)

        let folderName = uniqueFolderName()
        let folderURL = AppSettings.exportsURL.appendingPathComponent(folderName, isDirectory: true)
        try manager.createDirectory(at: folderURL, withIntermediateDirectories: true)

        progress(0.02, "准备导出…")

        var messageCount = 0
        var fileCount = 0
        var primaryFileURL: URL?
        let options = request.options

        switch options.format {
        case .html:
            let result = try HTMLExporter.export(account: request.account,
                                                 store: store,
                                                 sessions: request.sessions,
                                                 options: options,
                                                 rootURL: folderURL,
                                                 progress: { fraction, detail in
                                                     progress(0.05 + fraction * 0.85, detail)
                                                 })
            messageCount = result.messageCount
            fileCount = result.fileCount

        case .txt:
            let fileURL = folderURL.appendingPathComponent("\(safeAccountName(request.account))-聊天记录.txt")
            primaryFileURL = fileURL
            let result = try PlainExporters.exportTXT(store: store, sessions: request.sessions, options: options, to: fileURL) { fraction, detail in
                progress(0.05 + fraction * 0.85, detail)
            }
            messageCount = result.messageCount
            fileCount = result.fileCount

        case .csv:
            let fileURL = folderURL.appendingPathComponent("\(safeAccountName(request.account))-聊天记录.csv")
            primaryFileURL = fileURL
            let result = try PlainExporters.exportCSV(store: store, sessions: request.sessions, options: options, to: fileURL) { fraction, detail in
                progress(0.05 + fraction * 0.85, detail)
            }
            messageCount = result.messageCount
            fileCount = result.fileCount

        case .json:
            let fileURL = folderURL.appendingPathComponent("\(safeAccountName(request.account))-聊天记录.json")
            primaryFileURL = fileURL
            let result = try PlainExporters.exportJSON(store: store, account: request.account, sessions: request.sessions, options: options, to: fileURL) { fraction, detail in
                progress(0.05 + fraction * 0.85, detail)
            }
            messageCount = result.messageCount
            fileCount = result.fileCount
        }

        Log.info("export: format=\(options.format) sessions=\(request.sessions.count) messages=\(messageCount) files=\(fileCount)")

        var shareURL = primaryFileURL ?? folderURL
        var isZip = false
        if options.packageZip {
            progress(0.93, "打包 ZIP…")
            let zipURL = try zipFolder(folderURL)
            let zipBytes = PathTool.fileSize(zipURL.path)
            guard zipBytes > 22 else {
                throw NSError(domain: "Moect", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "导出结果为空：压缩包没有内容"])
            }
            try? manager.removeItem(at: folderURL)
            shareURL = zipURL
            isZip = true
        }

        let size = sizeOfItem(shareURL)
        Log.info("export done: zip=\(isZip) bytes=\(size) path=\(shareURL.lastPathComponent) messages=\(messageCount)")
        progress(1.0, "完成")
        return ExportOutput(folderURL: folderURL,
                            shareURL: shareURL,
                            isZip: isZip,
                            messageCount: messageCount,
                            fileCount: fileCount,
                            byteSize: size)
    }

    static func zipFolder(_ folderURL: URL) throws -> URL {
        let zipURL = folderURL.deletingLastPathComponent()
            .appendingPathComponent(folderURL.lastPathComponent + ".zip")
        let writer = try ZipWriter(url: zipURL)
        let manager = FileManager.default
        let folderName = folderURL.lastPathComponent
        var fileCount = 0
        var totalBytes: UInt64 = 0
        // Compare canonical paths: FileManager hands back /private/var/... URLs
        // while documentsURL is /var/..., and a raw hasPrefix would drop every file.
        let canonicalBase = PathTool.canonical(folderURL.path)
        if let enumerator = manager.enumerator(at: folderURL,
                                                includingPropertiesForKeys: nil,
                                                options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let fullPath = fileURL.path
                let canonical = PathTool.canonical(fullPath)
                guard canonical.hasPrefix(canonicalBase + "/") else { continue }
                var isDir: ObjCBool = false
                guard manager.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue else { continue }
                let relative = String(canonical.dropFirst(canonicalBase.count + 1))
                let size = UInt64(PathTool.fileSize(fullPath))
                do {
                    try writer.addFile(at: fullPath, name: folderName + "/" + relative)
                } catch {
                    Log.error("zip add failed: \(relative) bytes=\(size) — \(error.localizedDescription)")
                    throw error
                }
                fileCount += 1
                totalBytes += size
            }
        }
        Log.info("zip: folder=\(folderURL.lastPathComponent) files=\(fileCount) bytes=\(totalBytes)")
        try writer.finish()
        Log.info("zip done: bytes=\(PathTool.fileSize(zipURL.path))")
        return zipURL
    }

    static func uniqueFolderName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "Moect-" + formatter.string(from: Date())
        var name = base
        var suffix = 2
        while PathTool.exists(AppSettings.exportsURL.appendingPathComponent(name).path) {
            name = "\(base)-\(suffix)"
            suffix += 1
        }
        return name
    }

    static func safeAccountName(_ account: WeChatAccount) -> String {
        Format.folderName(account.displayName, maxLength: 24)
    }

    static func sizeOfItem(_ url: URL) -> Int64 {
        let manager = FileManager.default
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return PathTool.fileSize(url.path)
        }
        var total: Int64 = 0
        if let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true {
                    total += Int64(values?.fileSize ?? 0)
                }
            }
        }
        return total
    }
}
