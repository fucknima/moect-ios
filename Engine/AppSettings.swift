//
//  AppSettings.swift
//  Moect
//

import Foundation

enum SettingsKey {
    static let hasSeenIntro = "hasSeenIntro"
    static let autoConnect = "autoConnect"
    static let skipImages = "skipImages"
    static let skipVideos = "skipVideos"
    static let skipVoices = "skipVoices"
    static let skipAvatars = "skipAvatars"
    static let skipStickers = "skipStickers"
    static let packageZip = "packageZip"
    static let exportFormat = "exportFormat"
}

enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case html
    case json
    case txt
    case csv

    var id: String { rawValue }

    var title: String {
        switch self {
        case .html: return "HTML 离线归档"
        case .json: return "JSON"
        case .txt: return "TXT"
        case .csv: return "CSV"
        }
    }

    var shortTitle: String {
        switch self {
        case .html: return "HTML"
        case .json: return "JSON"
        case .txt: return "TXT"
        case .csv: return "CSV"
        }
    }

    /// HTML copies assets; the text formats only reference what they need.
    var bundlesAssets: Bool { self == .html }
}

enum AppSettings {
    static let defaultGroupID = "group.com.kestrel.moect"

    // Never a user-editable preference: the group is whatever the signer
    // actually granted. SandboxBroker and WeChatLocator ask this every time.
    static var appGroupID: String { AppGroupResolver.active }

    static var hasSeenIntro: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.hasSeenIntro) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.hasSeenIntro) }
    }

    static var autoConnect: Bool {
        get {
            if UserDefaults.standard.object(forKey: SettingsKey.autoConnect) == nil { return true }
            return UserDefaults.standard.bool(forKey: SettingsKey.autoConnect)
        }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.autoConnect) }
    }

    static var exportFormat: ExportFormat {
        get {
            let raw = UserDefaults.standard.string(forKey: SettingsKey.exportFormat) ?? ""
            return ExportFormat(rawValue: raw) ?? .html
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: SettingsKey.exportFormat) }
    }

    static var skipImages: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.skipImages) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.skipImages) }
    }

    static var skipVideos: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.skipVideos) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.skipVideos) }
    }

    static var skipVoices: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.skipVoices) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.skipVoices) }
    }

    static var skipAvatars: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.skipAvatars) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.skipAvatars) }
    }

    static var skipStickers: Bool {
        get { UserDefaults.standard.bool(forKey: SettingsKey.skipStickers) }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.skipStickers) }
    }

    static var packageZip: Bool {
        get {
            if UserDefaults.standard.object(forKey: SettingsKey.packageZip) == nil { return true }
            return UserDefaults.standard.bool(forKey: SettingsKey.packageZip)
        }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.packageZip) }
    }

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    static var exportsURL: URL {
        documentsURL.appendingPathComponent("Exports", isDirectory: true)
    }

    static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    static var snapshotsURL: URL {
        cacheURL.appendingPathComponent("Snapshots", isDirectory: true)
    }
}
