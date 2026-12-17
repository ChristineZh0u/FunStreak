import CryptoKit
import Foundation
import SwiftUI
import MessageUI
import UIKit

/// The last sync errors, kept in memory only (gone when the app quits). Text is scrubbed when it is written.
/// The newest result of each kind of push subscription save (member, react, comment, photo, join alerts): which one works,
/// and what the server said when one fails. Part of the debug report.
enum PushLog {
    private static let lock = NSLock()
    private static var results: [String: String] = [:]
    static func note(_ kind: String, ok: Bool, message: String = "") {
        lock.lock(); results[kind] = ok ? "ok" : "FAILED \(message)"; lock.unlock()
    }
    static var lines: [String] { lock.lock(); defer { lock.unlock() }; return results.keys.sorted().map { "- \($0): \(results[$0] ?? "")" } }
    static func reset() { lock.lock(); results = [:]; lock.unlock() }
}

enum DebugErrorLog {
    private static let lock = NSLock()
    private static var items: [String] = []       // guarded by `lock`
    static let cap = 20

    static func record(_ error: Error, at date: Date = Date()) {
        let line = "\(DebugReport.clock(date)) \(DebugReport.describe(error))"
        lock.lock(); items.append(line); if items.count > cap { items.removeFirst(items.count - cap) }; lock.unlock()
    }
    static var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    static func reset() { lock.lock(); items = []; lock.unlock() }
}

/// Settings > "Send debug report": plain text the person reads first and sends themselves. No habit names, notes, photos,
/// member names, keys, iCloud IDs or record names: streaks are a salted short hash, errors are scrubbed.
enum DebugReport {
    struct Environment {
        var version = "?", build = "?", os = "?", device = "?", locale = "?", timeZone = "?"
        var iCloud = "?", cloudKit = "?"
    }

    /// One random salt per install, so a hash cannot be matched to a streak ID anywhere else.
    static func salt() -> String {
        let key = "debugReportSalt"
        if let s = UserDefaults.standard.string(forKey: key) { return s }
        let s = UUID().uuidString
        UserDefaults.standard.set(s, forKey: key)
        return s
    }

    static func shortID(_ id: UUID, salt: String) -> String {
        SHA256.hash(data: Data((salt + id.uuidString).utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
    }

    static func clock(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Long ids, record names and user IDs (any run of 16+ id characters) and e-mail-like text become `<id>`.
    static func scrub(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "[A-Za-z0-9_.+-]+@[A-Za-z0-9.-]+", with: "<email>", options: .regularExpression)
        t = t.replacingOccurrences(of: "[A-Za-z0-9_-]{16,}", with: "<id>", options: .regularExpression)
        return String(t.prefix(160))
    }

    /// Code + domain + a short scrubbed text.
    static func describe(_ error: Error) -> String {
        if let f = error as? StepFailure { return "\(f.step.rawValue): \(describe(f.raw ?? f.error))" }
        let ns = error as NSError
        let code = ns.domain == "CKErrorDomain" ? CloudErrorReport.codeText(ns.code) : "\(ns.code)"
        return scrub("\(ns.domain) \(code) \(error)")
    }

    static func environment(cloudStatus: String, bundle: Bundle = .main) -> Environment {
        var e = Environment()
        e.version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        e.build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        e.os = "iOS " + UIDevice.current.systemVersion
        var u = utsname(); uname(&u)
        e.device = withUnsafePointer(to: &u.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
        e.locale = Locale.current.identifier
        e.timeZone = TimeZone.current.identifier
        e.iCloud = cloudStatus
        #if DEBUG
        e.cloudKit = "Development (debug build)"
        #else
        e.cloudKit = "Production (TestFlight / App Store)"
        #endif
        return e
    }

    static func subject(_ e: Environment) -> String { "Fun Streak debug report \(e.version) (\(e.build))" }

    static func text(_ env: Environment, streaks: [SharedStreak], errors: [String], salt: String, now: Date = Date(),
                     sync: [String] = []) -> String {
        var out = ["Fun Streak debug report", clock(now), "",
                   "App: \(env.version) (\(env.build))", "System: \(env.os), \(env.device)",
                   "Locale: \(env.locale), time zone \(env.timeZone)",
                   "iCloud account: \(env.iCloud)", "CloudKit: \(env.cloudKit)", ""]
        let shared = streaks.filter { $0.pub != nil }
        out.append("Shared streaks: \(shared.count)")
        for s in shared {
            guard let pub = s.pub else { continue }
            let people = pub.roster.filter { $0.state == .approved }.count
            out.append("- \(shortID(s.id, salt: salt)): \(pub.isOwner ? "owner" : "member"), \(max(people, s.members.count)) members, state \(pub.joinState.rawValue), key version \(pub.generation), hub epoch \(pub.epoch)")
            if pub.isOwner { out.append("  waiting requests: \(pub.requests.count)\(pub.requestsFlooded ? " (flooded)" : "")") }
            if let c = pub.requestCheck {
                out.append("  last check \(clock(c.at)): \(c.listed) listed, \(c.shown) shown, \(c.skippedUnreadable) unreadable, \(c.skippedOther) other skipped")
                if let e = c.error { out.append("  check error: \(scrub(e))") }
                out.append("  push: " + (c.push.map { "FAILED " + scrub($0) } ?? "subscribed at last check"))
            } else {
                out.append("  no check yet")
            }
        }
        if !sync.isEmpty { out.append(""); out.append("Sync:"); out += sync.map { "- " + $0 } }
        out.append("")
        out.append("Push subscriptions:")
        out += PushLog.lines.isEmpty ? ["- none saved yet"] : PushLog.lines.map { scrub($0) }
        out.append("")
        out.append("Last sync errors (\(errors.count)):")
        out += errors.isEmpty ? ["- none"] : errors.map { "- " + scrub($0) }
        return out.joined(separator: "\n")
    }
}

extension AppModel {
    var debugReportText: String {
        let status: String
        switch cloudStatus {
        case .unknown: status = "unknown"
        case .available: status = "signed in"
        case .noAccount: status = "no account"
        case .restricted: status = "restricted"
        case .unavailable: status = "unavailable"
        }
        let env = DebugReport.environment(cloudStatus: status)
        var sync = [lastSyncAt.map { "last synced \(DebugReport.clock($0)) (\(Int(currentTime.timeIntervalSince($0))) s ago)" } ?? "not synced yet"]
        sync += SyncTiming.lines
        return DebugReport.text(env, streaks: data.sharedStreaks, errors: DebugErrorLog.all, salt: DebugReport.salt(), sync: sync)
    }
}

/// Settings > Send debug report: shows the exact text, then sends it only when the person taps.
struct DebugReportRow: View {
    @State private var showing = false
    var body: some View {
        Section {
            Button { showing = true } label: { Label(tr("Send debug report"), systemImage: "ladybug").foregroundStyle(Theme.text) }
                .accessibilityIdentifier("send-debug-report")
        }
        .campfireRow()
        .sheet(isPresented: $showing) { DebugReportSheet() }
    }
}

struct DebugReportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var report = ""
    @State private var mail = false
    @State private var copied = false
    @State private var mailTrouble: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let env = DebugReport.environment(cloudStatus: "")
                    if MFMailComposeViewController.canSendMail() {
                        Button(tr("Send by email")) { mailTrouble = nil; mail = true }.buttonStyle(.campfirePrimary)
                            .accessibilityIdentifier("debug-report-send")
                    } else {
                        Text(tr("Mail is not set up on this iPhone. Copy the report or share it.")).font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    if let mailTrouble {
                        Text(verbatim: mailTrouble).font(.footnote).foregroundStyle(Theme.warn).accessibilityIdentifier("debug-report-trouble")
                    }
                    // Copy and Share are always here, above the text so they show without scrolling: a report never ends in a dead end.
                    Button(copied ? tr("Copied") : tr("Copy")) { UIPasteboard.general.string = report; copied = true }.buttonStyle(.campfireSecondary)
                        .accessibilityIdentifier("debug-report-copy")
                    ShareLink(item: report, subject: Text(verbatim: DebugReport.subject(env))) { Text(tr("Share")).frame(maxWidth: .infinity) }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("debug-report-share")
                }
                .listRowBackground(Color.clear)
                Section {
                    Text(tr("This is everything that will be sent. It has no habit names, notes, photos or names of people. Nothing is sent until you tap Send."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: report).font(.caption.monospaced()).foregroundStyle(Theme.text).textSelection(.enabled)
                        .accessibilityIdentifier("debug-report-text")
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle(tr("Send debug report"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } } }
            .sheet(isPresented: $mail) {
                MailComposer(to: AppModel.supportEmail, subject: DebugReport.subject(DebugReport.environment(cloudStatus: "")),
                             body: report, attachment: nil) { outcome in
                    mail = false
                    switch outcome {
                    case .sent, .saved: dismiss()
                    case .cancelled: break                                   // stay here: nothing was sent, the choices are still at the top
                    case .failed: mailTrouble = tr("The email could not be opened. Copy the report or share it instead.")
                    }
                }
            }
        }
        .onAppear { report = model.debugReportText }
    }
}

/// How long my last check-ins took from the tap until the sync that sent them finished (no content, numbers only).
enum SyncTiming {
    private static let key = "syncTimingCheckIns"
    static func noteCheckInSent(after seconds: TimeInterval) {
        var list = UserDefaults.standard.array(forKey: key) as? [Double] ?? []
        list.append((seconds * 10).rounded() / 10)
        UserDefaults.standard.set(Array(list.suffix(5)), forKey: key)
    }
    static var lines: [String] {
        let list = UserDefaults.standard.array(forKey: key) as? [Double] ?? []
        return list.isEmpty ? [] : ["last check-ins sent after (s): " + list.map { String(format: "%.1f", $0) }.joined(separator: ", ")]
    }
}
