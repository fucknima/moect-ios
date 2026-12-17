//
//  TasksView.swift
//  Moect
//

import SwiftUI
import QuickLook

struct PreviewTarget: Identifiable {
    let id = UUID()
    let url: URL
}

struct TasksView: View {
    @EnvironmentObject private var jobs: JobCenter
    @State private var preview: PreviewTarget?

    var body: some View {
        List {
            if jobs.jobs.isEmpty {
                EmptyStateView(symbol: "tray.and.arrow.down",
                               title: "还没有导出任务",
                               message: "在「会话」页选择会话并导出，任务会显示在这里。导出完成后可以直接预览、分享或删除。")
            } else {
                ForEach(jobs.jobs) { job in
                    JobRow(job: job, onPreview: { preview = PreviewTarget(url: $0) })
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if job.id != jobs.runningID {
                                Button(role: .destructive) {
                                    jobs.remove(job)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            if job.state == .finished, let url = job.outputURL {
                                ShareLink(item: url) {
                                    Label("分享", systemImage: "square.and.arrow.up")
                                }
                                .tint(.green)
                            }
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("任务")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if jobs.jobs.contains(where: { $0.state == .finished || $0.state == .failed }) {
                    Button("清除已完成") { jobs.clearFinished() }
                        .font(.subheadline)
                }
            }
        }
        .sheet(item: $preview) { target in
            PreviewSheet(url: target.url)
        }
    }
}

struct JobRow: View {
    let job: ExportJob
    let onPreview: (URL) -> Void

    private var formatColor: Color {
        switch job.format {
        case .html: return .green
        case .json: return .blue
        case .txt: return .orange
        case .csv: return .purple
        }
    }

    private var subtitle: String {
        let time = Format.relativeDate(job.createdAt)
        let count = "\(job.sessionCount) 个会话"
        return "\(time) · \(count)"
    }

    /// For an unzipped HTML folder, preview its index.html. Zips and plain
    /// files are previewed directly when QuickLook can open them.
    private var previewURL: URL? {
        guard let url = job.outputURL else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue {
            let index = url.appendingPathComponent("index.html")
            return FileManager.default.fileExists(atPath: index.path) ? index : nil
        }
        return url.pathExtension.lowercased() == "zip" ? nil : url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Text(job.format.shortTitle)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(formatColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(formatColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                stateIcon
            }

            switch job.state {
            case .running, .queued:
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: min(max(job.progress, 0), 1))
                        .tint(.green)
                    HStack {
                        Text(job.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(job.progress * 100))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            case .failed:
                Text(job.detail)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .finished:
                HStack(spacing: 10) {
                    Text(job.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if job.byteSize > 0 {
                        Text(Format.bytes(job.byteSize))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let url = job.outputURL {
                        ShareLink(item: url) {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        if let previewURL {
                            Button {
                                onPreview(previewURL)
                            } label: {
                                Label("预览", systemImage: "eye")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var stateIcon: some View {
        switch job.state {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

// MARK: - QuickLook preview

struct PreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL

    var body: some View {
        NavigationStack {
            QuickLookPreview(url: url)
                .ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Text(url.lastPathComponent)
                            .font(.footnote)
                            .lineLimit(1)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        context.coordinator.url = url
        uiViewController.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
