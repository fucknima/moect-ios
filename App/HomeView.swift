//
//  HomeView.swift
//  Moect
//

import SwiftUI

struct ExportTarget: Identifiable {
    let id = UUID()
    let sessions: [ChatSession]
}

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @State private var query = ""
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var exportTarget: ExportTarget?

    private var filtered: [ChatSession] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return app.sessions }
        return app.sessions.filter {
            $0.displayName.lowercased().contains(q) || $0.usrName.lowercased().contains(q)
        }
    }

    private var selectedSessions: [ChatSession] {
        filtered.filter { selected.contains($0.id) }
    }

    var body: some View {
        List {
            connectionSection
            if app.phase == .ready {
                if app.accounts.count > 1 { accountSection }
                stepsSectionIfNeeded
                sessionsSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Moect")
        .navigationDestination(for: ChatSession.self) { session in
            ChatView(session: session)
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索会话")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if app.isConnected && !app.sessions.isEmpty {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                selectionBar
            }
        }
        .sheet(item: $exportTarget) { target in
            ExportSheet(sessions: target.sessions)
        }
        .onChange(of: app.selectedAccountID) { _, _ in
            selected.removeAll()
        }
        .refreshable {
            if app.phase == .ready { app.connect() }
        }
    }

    // MARK: - Connection section

    @ViewBuilder
    private var connectionSection: some View {
        switch app.phase {
        case .idle:
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "link.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("连接微信")
                                .font(.headline)
                            Text("通过 hotd0g 找到微信数据容器并读取会话")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        app.connect()
                    } label: {
                        Text("连接微信")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)
            } footer: {
                Text("不需要 App Group。hotd0g 只读地取得微信容器访问权，不修改微信数据。")
            }

        case .locating:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在定位微信…")
                            .font(.headline)
                        Text(app.progressMessage.isEmpty ? "扫描容器与数据库" : app.progressMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }

        case .failed(let message):
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("连接失败")
                            .font(.headline)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let hint = app.failureHint, !hint.isEmpty {
                            Text(hint)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                }
                Button("重试") { app.connect() }
            }

        case .ready:
            Section {
                HStack(spacing: 12) {
                    if let account = app.selectedAccount {
                        AvatarView(name: account.displayName, path: accountAvatarPath(account), size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.displayName)
                                .font(.headline)
                                .lineLimit(1)
                            Text(account.secondaryLine.isEmpty ? PathTool.short(app.containerPath ?? "") : account.secondaryLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    } else {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已连接微信")
                                .font(.headline)
                            Text(PathTool.short(app.containerPath ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        app.connect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("刷新")
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        Section("微信账号") {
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
                            Text(account.secondaryLine)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if app.selectedAccount?.id == account.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var stepsSectionIfNeeded: some View {
        if !app.steps.isEmpty {
            Section {
                DisclosureGroup("定位步骤（\(app.steps.filter { $0.ok }.count)/\(app.steps.count)）") {
                    ForEach(app.steps) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(step.ok ? .green : .orange)
                                .font(.caption)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.title)
                                    .font(.caption.weight(.medium))
                                Text(step.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sessions

    @ViewBuilder
    private var sessionsSection: some View {
        if app.loadingSessions {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在读取会话…")
                        .foregroundStyle(.secondary)
                }
            }
        } else if let error = app.storeError {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("读取会话失败")
                        .font(.headline)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重试") { app.loadSessions() }
                }
                .padding(.vertical, 4)
            }
        } else if app.sessions.isEmpty {
            Section {
                EmptyStateView(symbol: "tray",
                               title: "没有找到会话",
                               message: "微信的 DB/MM.sqlite 中没有可读取的 Chat_ 会话表，或该账号还没有聊天记录。")
            }
        } else if filtered.isEmpty {
            Section {
                EmptyStateView(symbol: "magnifyingglass",
                               title: "没有匹配的会话",
                               message: "换一个关键词试试。")
            }
        } else {
            Section {
                ForEach(filtered) { session in
                    if selecting {
                        Button {
                            toggle(session)
                        } label: {
                            SessionRow(session: session, selected: selected.contains(session.id))
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink(value: session) {
                            SessionRow(session: session, selected: nil)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("\(filtered.count) 个会话")
                    Spacer()
                    let total = filtered.reduce(0) { $0 + $1.messageCount }
                    Text("\(total) 条消息")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button(allFilteredSelected ? "取消全选" : "全选") {
                if allFilteredSelected {
                    for session in filtered { selected.remove(session.id) }
                } else {
                    for session in filtered { selected.insert(session.id) }
                }
            }
            .buttonStyle(.bordered)

            Spacer()

            Button {
                let sessions = selectedSessions
                guard !sessions.isEmpty else { return }
                exportTarget = ExportTarget(sessions: sessions)
            } label: {
                Label("导出 \(selected.count) 个会话", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func accountAvatarPath(_ account: WeChatAccount) -> String? {
        guard let wxid = account.wxid, !wxid.isEmpty else { return nil }
        return MediaResolver.avatarPath(documentsPath: account.documentsPath,
                                        accountHash: account.folderHash,
                                        shareRoot: app.shareRoot,
                                        contactHash: md5Hex(wxid),
                                        contactName: wxid)
    }

    private var allFilteredSelected: Bool {
        !filtered.isEmpty && filtered.allSatisfy { selected.contains($0.id) }
    }

    private func toggle(_ session: ChatSession) {
        if selected.contains(session.id) {
            selected.remove(session.id)
        } else {
            selected.insert(session.id)
        }
    }
}

struct SessionRow: View {
    let session: ChatSession
    let selected: Bool?

    var body: some View {
        HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.green : Color.secondary)
            }
            AvatarView(name: session.displayName, path: session.avatarPath, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(session.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if session.isGroup { TagBadge(text: "群聊") }
                    if session.isOfficial { TagBadge(text: "公众号", tint: .orange) }
                    Spacer(minLength: 4)
                    Text(Format.relativeDate(session.lastTime))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 6) {
                    Text(session.lastText.isEmpty ? " " : session.lastText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if session.unread > 0 {
                        Text(session.unread > 99 ? "99+" : "\(session.unread)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}
