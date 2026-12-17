//
//  RootView.swift
//  Moect
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var jobs: JobCenter
    @AppStorage(SettingsKey.hasSeenIntro) private var hasSeenIntro = false
    @State private var showIntro = false

    var body: some View {
        TabView {
            NavigationStack {
                HomeView()
            }
            .tabItem {
                Label("会话", systemImage: "bubble.left.and.bubble.right.fill")
            }

            NavigationStack {
                TasksView()
            }
            .tabItem {
                Label("任务", systemImage: "square.and.arrow.up.on.square.fill")
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("设置", systemImage: "gearshape.fill")
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = app.notice {
                NoticeBanner(text: notice)
                    .padding(.bottom, 64)
                    .onTapGesture { app.notice = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: app.notice)
        .onChange(of: app.notice) { _, newValue in
            guard let newValue else { return }
            Task {
                try? await Task.sleep(nanoseconds: 2_400_000_000)
                if app.notice == newValue { app.notice = nil }
            }
        }
        .task {
            if !hasSeenIntro {
                showIntro = true
            }
            try? FileManager.default.createDirectory(at: AppSettings.exportsURL, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: AppSettings.snapshotsURL)
        }
        .sheet(isPresented: $showIntro) {
            IntroView {
                hasSeenIntro = true
                showIntro = false
            }
        }
    }
}

struct IntroView: View {
    let onDone: () -> Void

    private let points: [(String, String, String)] = [
        ("wrench.and.screwdriver.fill", "容器访问",
         "借助 worse_query 取得微信数据容器的访问权，只读取 Documents 下已有的文件，不修改微信数据。"),
        ("bubble.left.and.bubble.right.fill", "会话与消息",
         "列出好友、群聊和公众号会话，按时间查看消息气泡，支持图片、语音、视频、表情、链接、文件、引用与合并转发。"),
        ("square.and.arrow.up.fill", "离线归档",
         "把一个或多个会话导出为 HTML 离线归档、JSON、TXT 或 CSV，可打包 ZIP 并通过系统分享或「文件」App 取走。"),
        ("exclamationmark.triangle.fill", "使用条件",
         "需要 iOS 26 / 27 与包含 App Group 的签名（如 SideStore / AltStore / 开发者证书）。请只在自己的设备上导出自己的聊天记录。"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(.green)
                        Text("Moect")
                            .font(.largeTitle.bold())
                        Text("在 iPhone 上读取并归档微信聊天记录")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)

                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: point.0)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.green)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(point.1)
                                    .font(.headline)
                                Text(point.2)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Button(action: onDone) {
                        Text("开始使用")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 30)
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}
