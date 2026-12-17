//
//  AppModel.swift
//  Moect
//
//  Shared state: connection, accounts, sessions, and the current account store.
//

import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case locating
        case ready
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var progressMessage: String = ""
    @Published var steps: [LocateStep] = []
    @Published var containerPath: String?
    @Published var shareRoot: String?
    @Published var accounts: [WeChatAccount] = []
    @Published var selectedAccountID: String?
    @Published var sessions: [ChatSession] = []
    @Published var loadingSessions = false
    @Published var storeError: String?
    @Published var notice: String?
    @Published var failureHint: String?

    private(set) var store: WeChatAccountStore?
    private(set) var storeAccountID: String?
    private var locateTask: Task<Void, Never>?
    private var sessionsTask: Task<Void, Never>?

    var selectedAccount: WeChatAccount? {
        if let selectedAccountID, let account = accounts.first(where: { $0.id == selectedAccountID }) {
            return account
        }
        return accounts.first
    }

    var isConnected: Bool { containerPath != nil && !accounts.isEmpty }

    // MARK: - Locate

    func connect() {
        guard phase != .locating else { return }
        phase = .locating
        progressMessage = "准备定位微信数据…"
        steps = []
        notice = nil
        failureHint = nil

        locateTask?.cancel()
        locateTask = Task.detached(priority: .userInitiated) { [weak self] in
            // A user-initiated retry should really try now, not sit out the
            // 60s backoff left by an earlier failure.
            WCHotd0gClearBackoff()
            let result = WeChatLocator.locate { message in
                Task { @MainActor [weak self] in
                    self?.progressMessage = message
                }
            }
            await MainActor.run { [weak self] in
                self?.apply(result)
            }
        }
    }

    private func apply(_ result: LocateResult) {
        steps = result.steps
        containerPath = result.containerPath
        shareRoot = result.shareRoot
        accounts = result.accounts
        if let error = result.error {
            phase = .failed(error)
            failureHint = (error.contains("hotd0g") || error.contains("授权"))
                ? SignatureInfo.hotd0gFailureHint()
                : nil
            sessions = []
            return
        }
        failureHint = nil
        phase = .ready
        let remembered = UserDefaults.standard.string(forKey: "selectedAccountID")
        if let remembered, accounts.contains(where: { $0.id == remembered }) {
            selectedAccountID = remembered
        } else {
            selectedAccountID = accounts.first?.id
        }
        loadSessions()
    }

    func selectAccount(_ id: String) {
        guard selectedAccountID != id else { return }
        selectedAccountID = id
        UserDefaults.standard.set(id, forKey: "selectedAccountID")
        loadSessions()
    }

    // MARK: - Sessions

    func loadSessions() {
        guard let account = selectedAccount else {
            sessions = []
            loadingSessions = false
            return
        }
        loadingSessions = true
        storeError = nil
        let share = shareRoot
        sessionsTask?.cancel()
        sessionsTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let newStore = WeChatAccountStore(account: account, shareRoot: share)
                try newStore.prepare()
                let loaded = newStore.loadSessions()
                await MainActor.run { [weak self] in
                    guard let self else { newStore.closeDatabases(); return }
                    self.store?.closeDatabases()
                    self.store = newStore
                    self.storeAccountID = account.id
                    self.sessions = loaded
                    self.loadingSessions = false
                    self.storeError = nil
                    Log.info("sessions loaded: \(loaded.count)")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.sessions = []
                    self?.store = nil
                    self?.storeAccountID = nil
                    self?.loadingSessions = false
                    self?.storeError = error.localizedDescription
                    Log.error("prepare store failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Messages

    func loadMessages(for session: ChatSession, limit: Int, offset: Int) async -> [ChatMessage] {
        guard let store else { return [] }
        let result = await Task.detached(priority: .userInitiated) {
            store.messages(for: session, limit: limit, offset: offset)
        }.value
        return result
    }

    func searchMessages(in session: ChatSession, keyword: String) async -> [ChatMessage] {
        guard let store else { return [] }
        let result = await Task.detached(priority: .userInitiated) {
            store.searchMessages(in: session, keyword: keyword)
        }.value
        return result
    }

    // MARK: - Export

    @discardableResult
    func enqueueExport(sessions: [ChatSession], options: ExportOptions) -> UUID? {
        guard let account = selectedAccount, !sessions.isEmpty else { return nil }
        let request = ExportRequest(account: account, shareRoot: shareRoot, sessions: sessions, options: options)
        return JobCenter.shared.enqueue(request)
    }

    // MARK: - Maintenance

    func clearSnapshots() {
        store?.closeDatabases()
        store = nil
        storeAccountID = nil
        try? FileManager.default.removeItem(at: AppSettings.snapshotsURL)
        notice = "数据库快照缓存已清理"
        if selectedAccount != nil {
            loadSessions()
        }
    }

    var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// hotd0g reaches /private/var/mobile/Containers and /private/var/mobile/Media.
    var hotd0gReachable: Bool {
        WCHotd0gCanReach(WeChatLocator.containersRoot)
    }

    var hotd0gReachText: String {
        hotd0gReachable ? "可达 /private/var/mobile/Containers" : "当前路径不在 hotd0g 可达范围"
    }
}
