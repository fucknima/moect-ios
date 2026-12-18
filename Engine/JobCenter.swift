//
//  JobCenter.swift
//  Moect
//
//  Serial export queue. Jobs persist to Documents/jobs.json so finished
//  archives survive relaunches; a job interrupted by a relaunch is marked
//  failed instead of pretending to still run.
//

import Foundation
import Combine

@MainActor
final class JobCenter: ObservableObject {
    static let shared = JobCenter()

    @Published private(set) var jobs: [ExportJob] = []
    @Published private(set) var runningID: UUID?

    private var requests: [UUID: ExportRequest] = [:]
    private var queue: [UUID] = []
    private var worker: Task<Void, Never>?
    private let fileURL: URL = AppSettings.documentsURL.appendingPathComponent("jobs.json")

    private init() {
        load()
    }

    var runningJob: ExportJob? {
        guard let runningID else { return nil }
        return jobs.first { $0.id == runningID }
    }

    // MARK: - Enqueue

    @discardableResult
    func enqueue(_ request: ExportRequest) -> UUID {
        let first = request.sessions.first?.displayName ?? "会话"
        let title = request.sessions.count > 1
            ? "\(first) 等 \(request.sessions.count) 个会话"
            : first
        let job = ExportJob(title: title,
                            format: request.options.format,
                            sessionCount: request.sessions.count,
                            createdAt: Date(),
                            state: .queued,
                            progress: 0,
                            detail: "等待中",
                            outputPath: nil,
                            byteSize: 0,
                            sessionTitles: Array(request.sessions.prefix(4).map { $0.displayName }))
        jobs.insert(job, at: 0)
        requests[job.id] = request
        queue.append(job.id)
        persist()
        startNextIfNeeded()
        return job.id
    }

    // MARK: - Queue

    private func startNextIfNeeded() {
        guard runningID == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let request = requests[id],
              let index = jobs.firstIndex(where: { $0.id == id }) else {
            startNextIfNeeded()
            return
        }
        runningID = id
        jobs[index].state = .running
        jobs[index].progress = 0.02
        jobs[index].detail = "准备导出…"
        persist()

        worker = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let output = try ExportEngine.run(request: request) { fraction, detail in
                    Task { @MainActor [weak self] in
                        self?.update(id: id, fraction: fraction, detail: detail)
                    }
                }
                await MainActor.run { [weak self] in
                    self?.finish(id: id, output: output)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.fail(id: id, error: error)
                }
            }
        }
    }

    private func update(id: UUID, fraction: Double, detail: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].progress = min(max(fraction, 0), 0.99)
        if !detail.isEmpty { jobs[index].detail = detail }
    }

    private func finish(id: UUID, output: ExportOutput) {
        if let index = jobs.firstIndex(where: { $0.id == id }) {
            jobs[index].state = .finished
            jobs[index].progress = 1
            jobs[index].detail = "\(output.messageCount) 条消息 · \(output.fileCount) 个文件"
            jobs[index].outputPath = output.shareURL.path
            jobs[index].byteSize = output.byteSize
        }
        requests.removeValue(forKey: id)
        runningID = nil
        persist()
        startNextIfNeeded()
    }

    private func fail(id: UUID, error: Error) {
        Log.error("export failed: \(error.localizedDescription)")
        if let index = jobs.firstIndex(where: { $0.id == id }) {
            jobs[index].state = .failed
            jobs[index].progress = 0
            jobs[index].detail = error.localizedDescription
        }
        requests.removeValue(forKey: id)
        runningID = nil
        persist()
        startNextIfNeeded()
    }

    // MARK: - Management

    func remove(_ job: ExportJob) {
        guard job.id != runningID else { return }
        if let path = job.outputPath, !path.isEmpty {
            try? FileManager.default.removeItem(atPath: path)
        }
        jobs.removeAll { $0.id == job.id }
        requests.removeValue(forKey: job.id)
        persist()
    }

    func clearFinished() {
        let removed = jobs.filter { $0.state == .finished || $0.state == .failed }
        jobs.removeAll { $0.state == .finished || $0.state == .failed }
        _ = removed
        persist()
    }

    func refresh() {
        objectWillChange.send()
    }

    // MARK: - Persistence

    private func persist() {
        do {
            let data = try JSONEncoder().encode(jobs)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Log.error("jobs persist failed: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([ExportJob].self, from: data) else {
            return
        }
        jobs = list.map { job in
            var copy = job
            if copy.state == .running || copy.state == .queued {
                copy.state = .failed
                copy.detail = "上次导出被中断"
                copy.progress = 0
            }
            return copy
        }
    }
}
