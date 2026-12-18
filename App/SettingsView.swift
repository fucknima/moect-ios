//
//  SettingsView.swift
//  Moect
//

import SwiftUI
import UniformTypeIdentifiers

struct InfoRow: View {
    let title: String
    let value: String
    var mono: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 14))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 1)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var showClearConfirm = false
    @State private var showDictImporter = false
    @State private var dictStatus = WXMessageDictionary.shared.statusText
    @State private var autoConnect = AppSettings.autoConnect

    private func accountAvatarPath(_ account: WeChatAccount) -> String? {
        guard let wxid = account.wxid, !wxid.isEmpty else { return nil }
        return MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                        accountHash: account.folderHash,
                                        shareRoot: app.shareRoot,
                                        contactHash: md5Hex(wxid),
                                        contactName: wxid)
    }

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            Section {
                Toggle("打开时自动连接", isOn: $autoConnect)
                    .onChange(of: autoConnect) { _, value in
                        AppSettings.autoConnect = value
                    }
                InfoRow(title: "系统", value: app.systemVersion)
                InfoRow(title: "hotd0g 通道", value: app.hotd0gReachText)
                InfoRow(title: "微信容器", value: app.containerPath ?? "尚未连接")
                InfoRow(title: "微信共享目录", value: app.shareRoot ?? "未定位（头像使用占位图）")
                InfoRow(title: "授权句柄", value: "\(SandboxBroker.shared.count) 个")
            } header: {
                Text("环境")
            } footer: {
                Text("开启后每次启动应用都会自动读取当前账号的会话，无需点击“连接微信”。")
            }

            Section {
                if app.accounts.isEmpty {
                    Text("尚未连接微信，或微信容器中没有可读账号。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(app.accounts) { account in
                        Button {
                            app.selectAccount(account.id)
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(name: account.displayName, path: accountAvatarPath(account), size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(account.secondaryLine.isEmpty ? account.folderHash : account.secondaryLine)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                if app.selectedAccount?.id == account.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("微信账号")
            } footer: {
                if app.accounts.count > 1 {
                    Text("点选切换当前读取的账号。")
                }
            }

            Section {
                InfoRow(title: "状态", value: dictStatus, mono: false)
                Button {
                    showDictImporter = true
                } label: {
                    Label("导入 MsgDict.zstd", systemImage: "square.and.arrow.down")
                }
                Text("新版微信用 zstd 字典压缩长文本、文件/链接消息和表情 XML；字典在微信 App 里。可以自动从 WeChat.app 读取，也可以从微信 IPA 的 Payload/WeChat.app/MsgDict.zstd 取出后在这里导入。导入后重新连接即可生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("消息压缩字典")
            }

            Section {
                Button {
                    showClearConfirm = true
                } label: {
                    Label("清理数据库快照缓存", systemImage: "trash")
                }
                Text("导出文件位于「文件」App → 我的 iPhone → Moect → Exports。清理快照只删除缓存副本，不会删除导出文件或微信数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("导出与缓存")
            }

            Section("诊断") {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("定位步骤与日志", systemImage: "stethoscope")
                }
            }

            Section("关于") {
                InfoRow(title: "版本", value: version, mono: false)
                Text("Moect iOS 在 iPhone 上读取、预览并导出自有微信聊天记录为离线归档。容器访问使用 hotd0g（GPL-3.0，来自 WCLab / lostfnm 的 hotd0g），不需要 App Group，界面与解析实现独立编写。仅用于导出自己的数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle("设置")
        .fileImporter(isPresented: $showDictImporter, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let message = WXMessageDictionary.shared.importFile(at: url)
                dictStatus = WXMessageDictionary.shared.statusText
                app.notice = message
                if WXMessageDictionary.shared.dictionary() != nil {
                    app.connect()
                }
            case .failure(let error):
                app.notice = "选择文件失败：\(error.localizedDescription)"
            }
        }
        .alert("清理数据库快照？", isPresented: $showClearConfirm) {
            Button("清理", role: .destructive) {
                app.clearSnapshots()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除缓存中的微信数据库副本；清理后会自动重新读取会话。")
        }
    }
}
