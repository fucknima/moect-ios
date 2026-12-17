//
//  ExportSheet.swift
//  Moect
//

import SwiftUI

struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var jobs: JobCenter

    let sessions: [ChatSession]

    @State private var format: ExportFormat = AppSettings.exportFormat
    @State private var useTimeRange = false
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var endDate = Date()
    @State private var includeImages = !AppSettings.skipImages
    @State private var includeVideos = !AppSettings.skipVideos
    @State private var includeVoices = !AppSettings.skipVoices
    @State private var includeStickers = !AppSettings.skipStickers
    @State private var includeAvatars = !AppSettings.skipAvatars
    @State private var packageZip = AppSettings.packageZip

    private var totalMessages: Int {
        sessions.reduce(0) { $0 + $1.messageCount }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("会话") {
                    HStack {
                        Text("\(sessions.count) 个会话")
                            .font(.headline)
                        Spacer()
                        Text("约 \(totalMessages) 条消息")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sessions.prefix(4)) { session in
                        HStack(spacing: 8) {
                            AvatarView(name: session.displayName, path: session.avatarPath, size: 26)
                            Text(session.displayName)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Text("\(session.messageCount) 条")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if sessions.count > 4 {
                        Text("…以及另外 \(sessions.count - 4) 个会话")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("格式") {
                    Picker("导出格式", selection: $format) {
                        ForEach(ExportFormat.allCases) { item in
                            VStack(alignment: .leading) {
                                Text(item.title)
                            }
                            .tag(item)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("时间范围") {
                    Toggle("只导出指定日期", isOn: $useTimeRange)
                    if useTimeRange {
                        DatePicker("开始", selection: $startDate, displayedComponents: .date)
                        DatePicker("结束", selection: $endDate, displayedComponents: .date)
                    }
                }

                if format == .html {
                    Section {
                        Toggle("图片", isOn: $includeImages)
                        Toggle("视频", isOn: $includeVideos)
                        Toggle("语音", isOn: $includeVoices)
                        Toggle("表情", isOn: $includeStickers)
                        Toggle("头像", isOn: $includeAvatars)
                    } header: {
                        Text("媒体")
                    } footer: {
                        Text("关闭后 HTML 归档只保留文字提示，体积更小。视频和语音会原样复制（语音为 SILK/AMR 的 .aud 文件）。")
                    }
                }

                Section("打包") {
                    Toggle("导出后压缩为 ZIP", isOn: $packageZip)
                }

                Section {
                    Button {
                        startExport()
                    } label: {
                        HStack {
                            Spacer()
                            Label("开始导出", systemImage: "square.and.arrow.up")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(sessions.isEmpty)
                } footer: {
                    Text("导出任务在后台串行执行；完成后可在「任务」页分享、预览或删除。")
                }
            }
            .navigationTitle("导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func startExport() {
        var start: Date?
        var end: Date?
        if useTimeRange {
            let calendar = Calendar.current
            let lower = calendar.startOfDay(for: min(startDate, endDate))
            let upperDay = calendar.startOfDay(for: max(startDate, endDate))
            start = lower
            end = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: upperDay) ?? upperDay
        }

        let options = ExportOptions(format: format,
                                    startDate: start,
                                    endDate: end,
                                    includeImages: includeImages,
                                    includeVideos: includeVideos,
                                    includeVoices: includeVoices,
                                    includeAvatars: includeAvatars,
                                    includeStickers: includeStickers,
                                    packageZip: packageZip)
        AppSettings.exportFormat = format
        AppSettings.skipImages = !includeImages
        AppSettings.skipVideos = !includeVideos
        AppSettings.skipVoices = !includeVoices
        AppSettings.skipStickers = !includeStickers
        AppSettings.skipAvatars = !includeAvatars
        AppSettings.packageZip = packageZip

        if app.enqueueExport(sessions: sessions, options: options) != nil {
            app.notice = "已加入导出任务（\(sessions.count) 个会话）"
        } else {
            app.notice = "无法创建导出任务：未连接账号"
        }
        dismiss()
    }
}
