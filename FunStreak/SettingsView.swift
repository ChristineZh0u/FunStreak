import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(L10n.storageKey) private var languageRaw = AppLanguage.system.rawValue
    @AppStorage("displayName") private var displayName = ""
    @AppStorage("askForPhoto") private var askForPhoto = true
    @AppStorage(NotifySwitches.postsKey) private var notifyPosts = true
    @AppStorage(NotifySwitches.likesKey) private var notifyLikes = true
    @AppStorage(NotifySwitches.commentsKey) private var notifyComments = true
    @AppStorage(NotifySwitches.nudgesKey) private var notifyNudges = true
    @AppStorage(ReminderSwitches.sleepKey) private var notifySleep = true
    @AppStorage(ReminderSwitches.limitKey) private var notifyLimit = true
    @AppStorage(PhotoBlur.key) private var blurOthers = false
    @State private var nameDraft = ""
    @State private var confirmDeleteAll = false

    init() { NotifySwitches.migrate() }

    var body: some View {
        NavigationStack {
            Form {
                // Our own title right under the status bar, like Today and Feed (no empty bar row above it).
                Section {
                    CampfireHeader(title: tr("Settings"))
                        .accessibilityIdentifier("settings-title")
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
                .listSectionSeparator(.hidden)
                .edgeToEdgeSection()
                Picker(tr("Language"), selection: $languageRaw) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).foregroundStyle(Theme.text).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .campfireRow()

                Section {
                    NavigationLink(value: AllHabitsRoute.list) { Text(tr("All my habits")) }
                        .accessibilityIdentifier("all-habits")
                } footer: {
                    Text(tr("Personal and group habits in one list. Tap one to edit it, plan a break or delete it."))
                }
                .campfireRow()

                Section {
                    Toggle(tr("Ask for a photo after check-in"), isOn: $askForPhoto).accessibilityIdentifier("ask-photo-toggle")
                    Toggle(tr("New posts from others"), isOn: $notifyPosts).accessibilityIdentifier("notify-posts-toggle")
                    Toggle(tr("Likes"), isOn: $notifyLikes).accessibilityIdentifier("notify-likes-toggle")
                    Toggle(tr("Comments on my posts and threads I joined"), isOn: $notifyComments).accessibilityIdentifier("notify-comments-toggle")
                    Toggle(tr("Nudges from friends"), isOn: $notifyNudges).accessibilityIdentifier("notify-nudges-toggle")
                    Toggle(tr("Sleep reminders"), isOn: $notifySleep).accessibilityIdentifier("notify-sleep-toggle")
                        .onChange(of: notifySleep) { _, _ in model.scheduleReminderRefresh() }
                    Toggle(tr("Screen Time warnings"), isOn: $notifyLimit).accessibilityIdentifier("notify-limit-toggle")
                        .onChange(of: notifyLimit) { _, _ in model.scheduleReminderRefresh() }
                    Toggle(tr("Blur photos from others"), isOn: $blurOthers).accessibilityIdentifier("blur-others-toggle")
                } footer: {
                    Text(tr("Personal photos stay on this iPhone and are not in backups. Save your own photos to keep a copy.") + "\n" + tr("Notifications can arrive late. The Activity list in the Feed is always complete.")).foregroundStyle(Theme.textSecondary)
                }
                .campfireRow()

                if model.cloudEnabled || model.publicSync != nil {
                    Section { AvatarRow() } footer: {
                        Text(tr("The people in your groups see this picture.")).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                }
                if model.cloudEnabled {
                    Section {
                        TextField(tr("Your name"), text: $nameDraft).foregroundStyle(Theme.text)
                            .onAppear { nameDraft = displayName }
                            .onChange(of: nameDraft) { _, new in
                                if new.count > NameRule.maxLength { nameDraft = String(new.prefix(NameRule.maxLength)); return }
                                _ = model.setDisplayName(new)            // saved as soon as it passes the rule; "Me" and blanks never are
                            }
                            .accessibilityIdentifier("name-setting")
                        if !nameDraft.isEmpty && NameRule.check(nameDraft) == nil {
                            Text(tr("Use 1 to 30 characters. \"Me\" can't be used.")).font(.footnote).foregroundStyle(Theme.warn)
                        }
                    } header: {
                        Text(tr("Your name in shared streaks")).foregroundStyle(Theme.textSecondary)
                    } footer: {
                        Text(tr("Shown to the people in your shared streaks. Names already shared keep the old name.")).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                    Section {
                        HStack {
                            Text(tr("Shared data")).foregroundStyle(Theme.text)
                            Spacer()
                            MoreMenu(identifier: "shared-data-more") {
                                Button(SharingTexts.deleteAllTitle, systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                            }
                            .disabled(model.sharingBusy)
                        }
                        if let e = model.sharingError { Text(verbatim: e).font(.footnote).foregroundStyle(Theme.warn) }
                    } header: {
                        Text(tr("Shared Streaks")).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                }

                Section {
                    NavigationLink { SharedStreaksListView() } label: {
                        Label(tr("Shared streaks"), systemImage: "person.2").foregroundStyle(Theme.text)
                    }
                    .accessibilityIdentifier("settings-shared-streaks")
                }
                .campfireRow()
                PasteInviteSection()
                HiddenPeopleSection()
                AboutSection()
                FeedbackRow()
                DebugReportRow()

                // The old people-groups: the saved copy, and a note while leaving them waits (review M5a #5, #18).
                if model.groupsBackupURL != nil || model.groupsMigrationPending {
                    Section {
                        if model.groupsMigrationPending {
                            Text(SharingTexts.migrationPendingNote).foregroundStyle(Theme.text)
                            Button(tr("Try again")) { Task { await model.resumeGroupsMigration() } }
                                .disabled(model.sharingBusy)
                                .accessibilityIdentifier("migration-retry")
                        }
                        if let url = model.groupsBackupURL {
                            ShareLink(item: url) { Label(tr("Saved copy of old groups"), systemImage: "square.and.arrow.up") }
                        }
                    } header: {
                        Text(tr("Old groups")).foregroundStyle(Theme.textSecondary)
                    } footer: {
                        Text(tr("The copy has other people's names and results. It is deleted 90 days after your old groups are gone."))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                }

                // Developer only: never in a TestFlight or App Store (Release) build.
                #if DEBUG
                Section {
                    NavigationLink { CloudKitSpikeView() } label: { Text(verbatim: "CloudKit spike (M0)").foregroundStyle(Theme.text) }
                    NavigationLink { PublicDBProbeView() } label: { Text(verbatim: "Public DB probe (Plan B P0)").foregroundStyle(Theme.text) }
                } header: { Text(verbatim: "Developer").foregroundStyle(Theme.textSecondary) }
                .campfireRow()
                #endif
            }
            .campfireScreen()
            .contentMargins(.top, 0, for: .scrollContent)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AllHabitsRoute.self) { route in
                switch route {
                case .list: AllHabitsView()
                case .habit(let id): HabitDetailView(habitID: id)
                }
            }
            .navigationDestination(for: TodayRoute.self) { route in
                if case .shared(let id) = route { SharedStreakDetailView(streakID: id) } else { SharedStreaksListView() }
            }
            .confirmationDialog(SharingTexts.deleteAllTitle, isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button(SharingTexts.deleteAllTitle, role: .destructive) { Task { await model.deleteAllSharedData() } }
            } message: { Text(SharingTexts.deleteAllMessage) }
        }
    }
}

private extension View {
    /// A Form section with no side or top margin, so the shared header sits where it does on Today and Feed.
    @ViewBuilder func edgeToEdgeSection() -> some View {
        if #available(iOS 26, *) {
            listSectionMargins(.horizontal, 0).listSectionMargins(.top, 0)
        } else {
            // shortcut: iOS 17/18 Forms keep a 16-20 pt side margin; undo the usual 16. Exact again once 26 is the minimum.
            padding(.horizontal, -16)
        }
    }
}
