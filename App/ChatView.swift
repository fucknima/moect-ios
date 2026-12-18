//
//  ChatView.swift
//  Moect
//

import SwiftUI
import UIKit

struct ImagePreviewTarget: Identifiable {
    let id = UUID()
    let paths: [String?]
}

struct FilePreviewTarget: Identifiable {
    let id = UUID()
    let url: URL
}

struct ChatView: View {
    @EnvironmentObject private var app: AppModel
    let session: ChatSession

    @State private var messages: [ChatMessage] = []
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var query = ""
    @State private var searchResults: [ChatMessage] = []
    @State private var searchPending = false
    @State private var exportTarget: ExportTarget?
    @State private var previewTarget: ImagePreviewTarget?
    @State private var filePreviewTarget: FilePreviewTarget?
    @State private var scrollToken = 0

    private let pageSize = 200

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取消息…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !trimmedQuery.isEmpty {
                searchList
            } else {
                messageList
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(session.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索消息")
        .onChange(of: query) { _, value in
            performSearch(value)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        exportTarget = ExportTarget(sessions: [session])
                    } label: {
                        Label("导出此会话", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        Task { await reloadLatest() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $exportTarget) { target in
            ExportSheet(sessions: target.sessions)
        }
        .sheet(item: $previewTarget) { target in
            ImagePreviewSheet(paths: target.paths)
        }
        .sheet(item: $filePreviewTarget) { target in
            PreviewSheet(url: target.url)
        }
        .task {
            await loadInitial()
        }
        .onChange(of: VoicePlayer.shared.playbackError) { _, message in
            if let message, !message.isEmpty {
                app.notice = message
                VoicePlayer.shared.playbackError = nil
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Lists

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if hasMore {
                        Button {
                            Task { await loadMore() }
                        } label: {
                            if isLoadingMore {
                                ProgressView()
                                    .padding(.vertical, 6)
                            } else {
                                Text("加载更早的消息")
                                    .font(.caption)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 12)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoadingMore)
                    }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if showTimeSeparator(at: index) {
                            TimeSeparator(date: message.time)
                        }
                        MessageBubble(message: message,
                                      session: session,
                                      onImageTap: { paths in
                                          previewTarget = ImagePreviewTarget(paths: paths)
                                      },
                                      onFileTap: { url in
                                          filePreviewTarget = FilePreviewTarget(url: url)
                                      })
                    }
                    if messages.isEmpty {
                        EmptyStateView(symbol: "bubble.left.and.bubble.right",
                                       title: "没有消息",
                                       message: "这个会话在所选数据库中没有可读取的消息。")
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .onChange(of: scrollToken) { _, _ in
                scrollToBottom(proxy, animated: false)
            }
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        let jump = {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            } else {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
        // First pass right after layout, one short retry in case the lazy
        // stack had not measured its last row yet.
        DispatchQueue.main.async(execute: jump)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: jump)
    }

    private var searchList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if searchPending {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在搜索…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    Text(searchResults.isEmpty ? "没有匹配的消息" : "搜索到 \(searchResults.count) 条消息")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                }
                ForEach(searchResults) { message in
                    MessageBubble(message: message,
                                  session: session,
                                  onImageTap: { paths in
                                      previewTarget = ImagePreviewTarget(paths: paths)
                                  },
                                  onFileTap: { url in
                                      filePreviewTarget = FilePreviewTarget(url: url)
                                  })
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func showTimeSeparator(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let current = messages[index].time
        let previous = messages[index - 1].time
        return current.timeIntervalSince(previous) > 300
    }

    // MARK: - Data

    @MainActor
    private func loadInitial() async {
        if messages.isEmpty { isLoading = true }
        let page = await app.loadMessages(for: session, limit: pageSize, offset: 0)
        messages = page
        hasMore = page.count >= pageSize
        isLoading = false
        scrollToken += 1
    }

    @MainActor
    private func reloadLatest() async {
        let page = await app.loadMessages(for: session, limit: pageSize, offset: 0)
        messages = page
        hasMore = page.count >= pageSize
        scrollToken += 1
    }

    @MainActor
    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        let page = await app.loadMessages(for: session, limit: pageSize, offset: messages.count)
        if page.isEmpty {
            hasMore = false
        } else {
            messages = page + messages
            hasMore = page.count >= pageSize
        }
        isLoadingMore = false
    }

    private func performSearch(_ value: String) {
        let keyword = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            searchResults = []
            searchPending = false
            return
        }
        searchPending = true
        Task {
            let results = await app.searchMessages(in: session, keyword: keyword)
            await MainActor.run {
                if query.trimmingCharacters(in: .whitespacesAndNewlines) == keyword {
                    searchResults = results
                    searchPending = false
                }
            }
        }
    }
}

// MARK: - Separator

struct TimeSeparator: View {
    let date: Date

    var body: some View {
        Text(separatorText)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .padding(.vertical, 2)
    }

    private var separatorText: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "今天 " + Format.timeOnly.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 " + Format.timeOnly.string(from: date)
        }
        return Format.dateTime.string(from: date)
    }
}

// MARK: - Message bubble

struct MessageBubble: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var voicePlayer = VoicePlayer.shared
    let message: ChatMessage
    let session: ChatSession
    let onImageTap: ([String?]) -> Void
    var onFileTap: ((URL) -> Void)? = nil

    private var imageCandidates: [String?] {
        [message.imagePath, message.thumbPath]
    }

    private var isSystemStyle: Bool {
        message.kind == .system || message.kind == .notice
    }

    var body: some View {
        if isSystemStyle {
            Text(message.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 2)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if message.isOutgoing { Spacer(minLength: 44) }
                if !message.isOutgoing {
                    AvatarView(name: message.senderName, path: avatarPath, size: 36)
                }
                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    if session.isGroup && !message.isOutgoing {
                        Text(message.senderName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 3)
                    }
                    content
                    Text(Format.timeOnly.string(from: message.time))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 3)
                }
                if message.isOutgoing {
                    AvatarView(name: message.senderName, path: selfAvatarPath, size: 36)
                }
                if !message.isOutgoing { Spacer(minLength: 44) }
            }
        }
    }

    private var selfAvatarPath: String? {
        app.store?.accountAvatarPath()
    }

    private var avatarPath: String? {
        guard let store = app.store else { return nil }
        if message.isOutgoing { return store.accountAvatarPath() }
        if session.isGroup, let senderId = message.senderId {
            return MediaResolver.avatarPath(documentsPath: store.account.documentsPath,
                                            accountHash: store.account.folderHash,
                                            shareRoot: store.shareRoot,
                                            contactHash: md5Hex(senderId),
                                            contactName: senderId)
        }
        return session.avatarPath
    }

    private var voiceIconName: String {
        guard let path = message.mediaPath else { return "waveform.slash" }
        if voicePlayer.playingPath == path { return "pause.circle.fill" }
        if voicePlayer.loadingPath == path { return "ellipsis.circle" }
        return "waveform"
    }

    private var bubbleBackground: Color {
        message.isOutgoing ? Color(red: 0.58, green: 0.92, blue: 0.40) : Color(.systemBackground)
    }

    private var bubbleTextColor: Color {
        message.isOutgoing ? Color.black : Color.primary
    }

    @ViewBuilder
    private var content: some View {
        switch message.kind {
        case .text:
            bubble {
                Text(WeChatEmoji.render(message.text))
                    .foregroundStyle(bubbleTextColor)
                    .textSelection(.enabled)
            }

        case .image:
            if imageCandidates.contains(where: { $0 != nil }) {
                Button {
                    onImageTap(imageCandidates)
                } label: {
                    MessageImageView(paths: imageCandidates, maxWidth: 220, maxHeight: 280)
                }
                .buttonStyle(.plain)
            } else {
                bubble { Text("[图片]").foregroundStyle(.secondary) }
            }

        case .voice:
            Button {
                if let path = message.mediaPath {
                    voicePlayer.toggle(path: path)
                }
            } label: {
                bubble {
                    HStack(spacing: 6) {
                        Image(systemName: voiceIconName)
                        Text(message.voiceSeconds.map { "语音 \($0)″" } ?? "语音")
                        if message.mediaPath == nil {
                            Text("无音频文件")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(bubbleTextColor)
                }
            }
            .buttonStyle(.plain)
            .disabled(message.mediaPath == nil)

        case .video:
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                if let thumb = message.thumbPath {
                    ZStack {
                        MessageImageView(paths: [thumb], maxWidth: 220, maxHeight: 260)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 3)
                    }
                } else {
                    bubble { Text("[视频]").foregroundStyle(bubbleTextColor) }
                }
            }

        case .emoji:
            if let thumb = message.thumbPath {
                Button {
                    onImageTap([thumb])
                } label: {
                    MessageImageView(paths: [thumb], maxWidth: 130, maxHeight: 130)
                }
                .buttonStyle(.plain)
            } else {
                bubble { Text("[动画表情]").foregroundStyle(bubbleTextColor) }
            }

        case .location:
            card(title: message.text, detail: message.subtitle, symbol: "mappin.and.ellipse")

        case .card:
            card(title: message.title ?? message.text, detail: message.subtitle, symbol: "person.crop.rectangle")

        case .link:
            card(title: message.title ?? message.text, detail: message.subtitle, symbol: "link", url: message.linkURL)

        case .file:
            Button {
                if let path = message.mediaPath {
                    onFileTap?(URL(fileURLWithPath: path))
                }
            } label: {
                card(title: message.title ?? message.text, detail: message.subtitle, symbol: "doc")
            }
            .buttonStyle(.plain)
            .disabled(message.mediaPath == nil)

        case .music:
            card(title: message.title ?? message.text, detail: message.subtitle, symbol: "music.note", url: message.linkURL)

        case .miniProgram:
            card(title: message.title ?? message.text, detail: message.subtitle, symbol: "square.grid.2x2")

        case .channels:
            card(title: message.title ?? message.text, detail: message.subtitle, symbol: "play.rectangle")

        case .forward:
            card(title: message.title ?? "聊天记录", detail: message.subtitle, symbol: "arrowshape.turn.up.right")

        case .redPacket:
            card(title: "微信红包", detail: message.title ?? message.subtitle, symbol: "envelope.fill")

        case .transfer:
            card(title: "转账 \(message.title ?? "")".trimmingCharacters(in: .whitespaces),
                 detail: message.subtitle, symbol: "yensign.circle")

        case .quote:
            bubble {
                VStack(alignment: .leading, spacing: 6) {
                    Text(WeChatEmoji.render(message.text))
                        .foregroundStyle(bubbleTextColor)
                    if let subtitle = message.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(message.isOutgoing ? Color.black.opacity(0.62) : .secondary)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Color.green.opacity(0.65))
                                    .frame(width: 3)
                            }
                    }
                }
            }

        case .call:
            bubble { Text(WeChatEmoji.render(message.text)).foregroundStyle(bubbleTextColor) }

        case .system, .notice:
            EmptyView()

        case .other:
            bubble {
                VStack(alignment: .leading, spacing: 4) {
                    Text(WeChatEmoji.render(message.text))
                        .foregroundStyle(bubbleTextColor)
                    if let subtitle = message.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func bubble<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.text
                } label: {
                    Label("复制文本", systemImage: "doc.on.doc")
                }
            }
    }

    private func card(title: String, detail: String?, symbol: String, url: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(bubbleTextColor)
                    .lineLimit(3)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(message.isOutgoing ? Color.black.opacity(0.62) : .secondary)
                    .lineLimit(4)
            }
            if let url, !url.isEmpty {
                Text(url)
                    .font(.system(size: 10))
                    .foregroundStyle(message.isOutgoing ? Color.black.opacity(0.5) : Color.blue)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: 250, alignment: .leading)
        .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Images

struct MessageImageView: View {
    let paths: [String?]
    var maxWidth: CGFloat = 220
    var maxHeight: CGFloat = 280
    @State private var image: UIImage?

    private var cacheKey: String {
        paths.compactMap { $0 }.joined(separator: "|")
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: min(150, maxWidth), height: min(110, maxHeight))
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: cacheKey) {
            let candidates = paths
            guard candidates.contains(where: { $0 != nil }) else {
                image = nil
                return
            }
            let loaded = await Task.detached(priority: .utility) {
                LocalImageLoader.load(candidates: candidates)
            }.value
            image = loaded
        }
    }
}

struct ImagePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let paths: [String?]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                MessageImageView(paths: paths, maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            }
            .navigationTitle("图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
        }
    }
}
