import MessageUI
import SwiftUI

/// "Send feedback" (Settings): an email the person writes and sends themselves. Nothing leaves the phone by itself, and the mail
/// holds only what they typed, plus app version, iOS version, phone model and language when they turn that switch on.
/// Never a habit name, a person's name, an id or a photo.
enum Feedback {
    enum Kind: String, CaseIterable, Identifiable {
        case idea, problem, other
        var id: String { rawValue }
        /// The subject always uses English, so the reader sorts the mail whatever the sender's language.
        var subjectWord: String { rawValue.capitalized }
        var title: String {
            switch self {
            case .idea: tr("Idea")
            case .problem: tr("Problem")
            case .other: tr("Other")
            }
        }
    }

    static let maxLength = 2000

    struct Info: Equatable {
        var version = "?", build = "?", os = "?", device = "?", locale = "?"
    }

    static func info(bundle: Bundle = .main) -> Info {
        let e = DebugReport.environment(cloudStatus: "", bundle: bundle)
        return Info(version: e.version, build: e.build, os: e.os, device: e.device, locale: e.locale)
    }

    /// What the person typed, cut to the limit, with spaces at the ends removed.
    static func clean(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength)) }

    /// "Fun Streak feedback: Idea 1.0 (134)". The version part is there only when the switch is on.
    static func subject(_ kind: Kind, includeInfo: Bool, info: Info) -> String {
        "Fun Streak feedback: \(kind.subjectWord)" + (includeInfo ? " \(info.version) (\(info.build))" : "")
    }

    static func body(_ text: String, includeInfo: Bool, info: Info) -> String {
        let typed = clean(text)
        guard includeInfo else { return typed }
        return typed + "\n\n--\nApp: \(info.version) (\(info.build))\n\(info.os)\nPhone: \(info.device)\nLanguage: \(info.locale)"
    }
}

struct FeedbackRow: View {
    @State private var showing = false
    var body: some View {
        Section {
            Button { showing = true } label: { Label(tr("Send feedback"), systemImage: "envelope").foregroundStyle(Theme.text) }
                .buttonStyle(PressEffectStyle())
                .accessibilityIdentifier("send-feedback")
        }
        .campfireRow()
        .sheet(isPresented: $showing) { FeedbackSheet() }
    }
}

struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Feedback.Kind.idea
    @State private var text = ""
    @State private var includeInfo = false
    @State private var mail = false
    @State private var copied = false

    private var trimmed: String { Feedback.clean(text) }
    private var info: Feedback.Info { Feedback.info() }
    private var subject: String { Feedback.subject(kind, includeInfo: includeInfo, info: info) }
    private var body_: String { Feedback.body(text, includeInfo: includeInfo, info: info) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Type"), selection: $kind) {
                        ForEach(Feedback.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("feedback-type")
                }
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .onChange(of: text) { _, new in if new.count > Feedback.maxLength { text = String(new.prefix(Feedback.maxLength)) } }
                        .accessibilityLabel(Text(tr("Your feedback")))
                        .accessibilityValue(Text(tr("\(String(text.count)) of \(String(Feedback.maxLength)) characters")))
                        .accessibilityIdentifier("feedback-text")
                    Text(verbatim: "\(text.count) / \(Feedback.maxLength)").font(.caption).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing).accessibilityHidden(true)
                }
                Section {
                    Toggle(tr("Include app version and phone model"), isOn: $includeInfo).accessibilityIdentifier("feedback-include-info")
                } footer: {
                    Text(tr("Nothing is sent until you tap Send. The email has only what you type, plus app version and phone model if you turn this on."))
                        .foregroundStyle(Theme.textSecondary)
                }
                Section {
                    if MFMailComposeViewController.canSendMail() {
                        Button(tr("Send")) { mail = true }.buttonStyle(.campfirePrimary).disabled(trimmed.isEmpty)
                            .accessibilityIdentifier("feedback-send")
                    } else {
                        Text(tr("Mail is not set up on this iPhone. Copy your feedback or share it.")).font(.footnote).foregroundStyle(Theme.textSecondary)
                        Button(copied ? tr("Copied") : tr("Copy")) { UIPasteboard.general.string = body_; copied = true }
                            .buttonStyle(.campfireSecondary).disabled(trimmed.isEmpty)
                        ShareLink(item: body_, subject: Text(verbatim: subject)) { Text(tr("Share")).frame(maxWidth: .infinity) }
                            .buttonStyle(.campfireSecondary).disabled(trimmed.isEmpty)
                    }
                }
                .listRowBackground(Color.clear)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle(tr("Send feedback"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } } }
            .sheet(isPresented: $mail) {
                MailComposer(to: AppModel.supportEmail, subject: subject, body: body_, attachment: nil) { sent in
                    mail = false
                    if sent { dismiss() }
                }
            }
        }
    }
}
