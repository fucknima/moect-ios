//
//  SettingsView.swift
//  Moect
//

import SwiftUI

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

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            Section("环境") {
                InfoRow(title: "系统", value: app.systemVersion)
                InfoRow(title: "App Group",
                        value: app.appGroupSnapshot.hasAccessible
                            ? app.appGroupSnapshot.active
                            : "不可用（签名未授权 App Group）")
                InfoRow(title: "worse_query", value: app.escapeSupported ? "系统在支持范围内（iOS 26+）" : app.escapeWindowText)
                InfoRow(title: "微信容器", value: app.containerPath ?? "尚未连接")
                InfoRow(title: "微信共享目录", value: app.shareRoot ?? "未定位（头像使用占位图）")
                InfoRow(title: "blobswap", value: BlobswapSupport.activeRoots.isEmpty ? "未获得根授权，使用 worse_query 逐路径授权" : "已获得 \(BlobswapSupport.activeRoots.count) 个根")
            }

            Section("微信账号") {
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
                                AvatarView(name: account.displayName, path: nil, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(account.secondaryLine.isEmpty ? account.id : account.secondaryLine)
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
                Text("Moect iOS 在 iPhone 上读取、预览并导出自有微信聊天记录为离线归档。容器访问使用 worse_query（GPL-3.0），界面与解析实现独立编写。仅用于导出自己的数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle("设置")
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
