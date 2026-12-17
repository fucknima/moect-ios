//
//  SignatureInfo.swift
//  Moect
//
//  hotd0g goes through siriactionsd, which only answers apps it can match to
//  an installed bundle. It identifies a client by the part after the team ID
//  in the signature's `application-identifier` (or by the code-signing
//  identifier when there is none), then refuses the connection when iOS has
//  no app under that bundle ID. A re-sign tool that writes a wildcard or
//  another ID into `application-identifier` therefore gets XPC interrupted
//  followed by 4097.
//
//  Read both values from our own signature and report whether siriactionsd
//  would see the same bundle ID that is installed.
//

import Foundation
import CoreFoundation
import Darwin

struct SignatureInfo {
    let bundleID: String
    let applicationIdentifier: String?
    let signingIdentifier: String?
    let clientBundleID: String?

    var matchesInstalled: Bool {
        guard let clientBundleID, !clientBundleID.isEmpty else { return false }
        return clientBundleID == bundleID
    }

    /// nil when the signature looks right for siriactionsd.
    var identityProblem: String? {
        guard let seen = clientBundleID, !seen.isEmpty else {
            return "签名里既没有 application-identifier 也没有签名标识符，siriactionsd 无法识别这个 App。换一个重签工具重新签名。"
        }
        if seen != bundleID {
            if seen == "*" {
                return "描述文件是通配 App ID（application-identifier 为通配），siriactionsd 会把本 App 认成 \"*\"，与实际安装的 \"\(bundleID)\" 对不上，于是切断连接。换一个 App ID 与 Bundle ID 匹配的显式描述文件重签，或在重签工具里开启「使用证书的 Bundle ID」/「Match provisioning identifier」。"
            }
            return "siriactionsd 会把本 App 认成 \"\(seen)\"（来自 application-identifier），但实际安装的 Bundle ID 是 \"\(bundleID)\"。两边对不上时 siriactionsd 会切断连接（XPC 4097）。用与本 Bundle ID 匹配的显式描述文件重签，或在重签工具里开启「使用证书的 Bundle ID」/「Match provisioning identifier」（会按证书的 App ID 改写 Bundle ID）。"
        }
        return nil
    }

    var summary: String {
        var lines: [String] = []
        lines.append("Bundle ID: \(bundleID)")
        lines.append("application-identifier: \(applicationIdentifier ?? "（无）")")
        lines.append("签名标识符: \(signingIdentifier ?? "（无）")")
        lines.append("siriactionsd 识别为: \(clientBundleID ?? "（无）")")
        lines.append(matchesInstalled ? "签名与 Bundle ID: 一致" : "签名与 Bundle ID: 不一致")
        return lines.joined(separator: "\n")
    }

    /// Actionable text shown under a hotd0g failure.
    static func hotd0gFailureHint() -> String {
        let info = current()
        if let problem = info.identityProblem { return problem }
        return "siriactionsd 拒绝或切断了连接（XPC 4097）：先重启设备再试；确认「快捷指令」App 还在、Siri 没被「屏幕使用时间」限制。「快捷指令」被删掉的话装回来。若重启后仍失败，再检查签名 application-identifier 与 Bundle ID 是否一致。"
    }

    static func current() -> SignatureInfo {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var appID: String?
        var signing: String?

        if let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW | RTLD_LOCAL) {
            defer { dlclose(security) }
            typealias TaskCreateFn = @convention(c) (UnsafeRawPointer?) -> Unmanaged<CFTypeRef>?
            typealias TaskCopyEntFn = @convention(c) (CFTypeRef?, CFString, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
            typealias TaskCopySignFn = @convention(c) (CFTypeRef?, UnsafeMutableRawPointer?) -> Unmanaged<CFString>?

            if let createSym = dlsym(security, "SecTaskCreateFromSelf"),
               let copyEntSym = dlsym(security, "SecTaskCopyValueForEntitlement") {
                let create = unsafeBitCast(createSym, to: TaskCreateFn.self)
                let copyEnt = unsafeBitCast(copyEntSym, to: TaskCopyEntFn.self)
                if let taskRef = create(nil) {
                    let task = taskRef.takeRetainedValue()
                    if let value = copyEnt(task, "application-identifier" as CFString, nil)?.takeRetainedValue() {
                        appID = value as? String
                    }
                    if let signSym = dlsym(security, "SecTaskCopySigningIdentifier") {
                        let copySign = unsafeBitCast(signSym, to: TaskCopySignFn.self)
                        if let found = copySign(task, nil)?.takeRetainedValue() {
                            signing = found as String
                        }
                    }
                }
            }
        }

        let client = clientBundleID(applicationIdentifier: appID, signingIdentifier: signing)

        return SignatureInfo(bundleID: bundleID,
                             applicationIdentifier: appID,
                             signingIdentifier: signing,
                             clientBundleID: client)
    }

    /// What siriactionsd derives as the caller's bundle ID: everything after
    /// the team ID in application-identifier, or the signing identifier when
    /// there is no application-identifier.
    static func clientBundleID(applicationIdentifier: String?, signingIdentifier: String?) -> String? {
        if let appID = applicationIdentifier, !appID.isEmpty {
            if let dot = appID.firstIndex(of: ".") {
                let rest = String(appID[appID.index(after: dot)...])
                return rest.isEmpty ? nil : rest
            }
            return appID
        }
        if let signing = signingIdentifier, !signing.isEmpty {
            return signing
        }
        return nil
    }
}
