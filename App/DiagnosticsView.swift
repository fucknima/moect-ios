//
//  DiagnosticsView.swift
//  Moect
//

import SwiftUI

struct DiagnosticsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var logText = ""
    @State private var logFileURL: URL?
    @State private var hotd0gDiagnostics = ""
    @State private var signatureSummary = ""
    @State private var signatureProblem: String?

    var body: some View {
        List {
            Section("运行环境") {
                InfoRow(title: "系统版本", value: app.systemVersion)
                InfoRow(title: "hotd0g 可达", value: app.hotd0gReachText)
                InfoRow(title: "授权句柄", value: SandboxBroker.shared.summary)
                InfoRow(title: "hotd0g 诊断", value: hotd0gDiagnostics.isEmpty ? "读取中…" : hotd0gDiagnostics)
            }

            Section("签名") {
                InfoRow(title: "本 App 的签名", value: signatureSummary.isEmpty ? "读取中…" : signatureSummary)
                if let signatureProblem, !signatureProblem.isEmpty {
                    Text(signatureProblem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("微信") {
                InfoRow(title: "数据容器", value: app.containerPath ?? "未连接")
                InfoRow(title: "共享目录（头像）", value: app.shareRoot ?? "未定位")
                InfoRow(title: "账号数量", value: "\(app.accounts.count)")
                ForEach(app.accounts) { account in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(account.folderHash + (account.isPlainDatabase ? " · 明文 MM.sqlite" : " · 已加密"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !app.steps.isEmpty {
                Section("最近一次定位") {
                    ForEach(app.steps) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(step.ok ? .green : .orange)
                                .font(.caption)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.subheadline.weight(.medium))
                                Text(step.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }

            Section("日志") {
                ScrollView {
                    Text(logText.isEmpty ? "暂无日志" : logText)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 320)
                HStack(spacing: 12) {
                    Button("刷新") {
                        logText = Log.exportText
                    }
                    if let logFileURL {
                        ShareLink(item: logFileURL) {
                            Label("分享日志", systemImage: "square.and.arrow.up")
                        }
                    }
                    Spacer()
                    Button("清空", role: .destructive) {
                        Log.clear()
                        logText = ""
                    }
                }
                .font(.subheadline)
            }
        }
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            logText = Log.exportText
            logFileURL = Log.exportFileURL()
            let diagnostics = await Task.detached(priority: .utility) {
                WCHotd0gDiagnostics()
            }.value
            hotd0gDiagnostics = diagnostics
            let info = SignatureInfo.current()
            signatureSummary = info.summary
            signatureProblem = info.identityProblem
        }
        .refreshable {
            logText = Log.exportText
            logFileURL = Log.exportFileURL()
        }
    }
}
