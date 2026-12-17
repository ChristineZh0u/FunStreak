import SwiftUI
import UserNotifications

/// Which question the pre-prompt asks (docs/NOTIFY_JOIN_PLAN.md 5).
enum NotifyMoment: String, Identifiable {
    case owner, joiner
    var id: String { rawValue }
}

/// Join notifications: the permission question, the "off" line, and opening the group from a tapped push.
extension AppModel {
    private var notifyCenter: UNUserNotificationCenter { .current() }

    /// After the first invite or the first request: remember to ask (once per moment, and only while the system has not been asked).
    @MainActor
    func queueNotifyPrompt(_ moment: NotifyMoment) async {
        guard publicStore is CloudKitPublicStore else { return }                 // never in tests or -noCloud runs
        let key = "notifyPromptShown.\(moment.rawValue)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let settings = await notifyCenter.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        pendingNotify = moment
    }

    /// Called when the sheet that was on screen (the invite link, the join sheet) goes away: now show the question.
    @MainActor
    func presentPendingNotifyPrompt() {
        guard let m = pendingNotify else { return }
        pendingNotify = nil
        UserDefaults.standard.set(true, forKey: "notifyPromptShown.\(m.rawValue)")
        notifyPrompt = m
    }

    /// "Turn on": the system question, then register (the alerts are CloudKit pushes).
    @MainActor
    func allowNotifications() async {
        notifyPrompt = nil
        _ = try? await notifyCenter.requestAuthorization(options: [.alert, .sound])
        UIApplication.shared.registerForRemoteNotifications()
        await refreshNotifyStatus()
    }

    @MainActor
    func refreshNotifyStatus() async {
        let s = await notifyCenter.notificationSettings()
        notificationsOff = s.authorizationStatus == .denied
    }

    /// The visible join-request push was refused by the server, so the app says it itself when it finds a new request while it is
    /// in the background (the silent push woke it). Nothing when the app is open: the group screen shows the request. Fixed text.
    @MainActor
    func postJoinRequestNote() {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.body = tr("Someone wants to join your shared streak. Open Fun Streak to answer.")
        c.sound = .default
        notifyCenter.add(UNNotificationRequest(identifier: Self.joinRequestNoteID, content: c, trigger: nil))
    }

    static let joinRequestNoteID = "join-request-local"

    /// Where a join request lands: the group that has one (I own it), else Today > Groups, where the banner says which.
    @MainActor
    func openJoinRequests() {
        UserDefaults.standard.set(0, forKey: "selectedTab")
        let asking = data.sharedStreaks.filter { $0.pub?.isOwner == true && $0.pub?.requests.isEmpty == false && $0.endedDay == nil }
        if asking.count == 1 { openSharedID = asking[0].id; return }
        UserDefaults.standard.set(TodayViewModel.Mode.groups.rawValue, forKey: "todayMode")
    }

    /// A tapped push: open the group whose subscription it came from.
    @MainActor
    func openFromNotification() {
        if let p = NotifyRouter.shared.tappedPost {
            NotifyRouter.shared.tappedPost = nil
            if p.item == "nudge" {                                  // a nudge opens the group under Today > Groups
                UserDefaults.standard.set(0, forKey: "selectedTab")
                openSharedID = p.streak
                return
            }
            openPost(streak: p.streak, item: p.item)
            return
        }
        if NotifyRouter.shared.tappedJoinNote {
            NotifyRouter.shared.tappedJoinNote = false
            openJoinRequests()
            return
        }
        guard let sid = NotifyRouter.shared.tappedSubscriptionID else { return }
        NotifyRouter.shared.tappedSubscriptionID = nil
        for s in data.sharedStreaks {
            guard let pub = s.pub else { continue }
            var ids: [String] = []
            if let t = pub.requestTag { ids.append(PublicStoreLimits.subscriptionID(t, alert: .joinRequest)) }
            for (t, a) in zip(pub.answerTags, [PushAlert.accepted, .declined]) { ids.append(PublicStoreLimits.subscriptionID(t, alert: a)) }
            // Open it on Today, whatever tab was showing (it used to open behind Settings or the Feed).
            if ids.contains(sid) { UserDefaults.standard.set(0, forKey: "selectedTab"); openSharedID = s.id; return }
        }
    }
}

/// The plain question before the system one (the system asks only once, so ours comes first and can be "Not now").
struct NotifyPromptSheet: View {
    @EnvironmentObject private var model: AppModel
    let moment: NotifyMoment

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Image(systemName: "bell.badge").font(.system(size: 44)).foregroundStyle(Theme.warn).accessibilityHidden(true)
            Text(moment == .owner ? tr("Get a notification when someone asks to join?") : tr("Get a notification when the owner answers?"))
                .font(.title3.bold()).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            Text(tr("You will hear it on this phone. The notification never shows names or anything private."))
                .font(.subheadline).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button(tr("Turn on")) { Task { await model.allowNotifications() } }
                .buttonStyle(.campfirePrimary).accessibilityIdentifier("notify-turn-on")
            Button(tr("Not now")) { model.notifyPrompt = nil }
                .buttonStyle(.campfireSecondary).accessibilityIdentifier("notify-not-now")
        }
        .padding(Theme.Space.xl)
        .background(Theme.page.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}

/// One quiet line on a group screen when notifications are off.
struct NotifyOffLine: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.notificationsOff {
            HStack {
                Text(tr("Notifications are off. Turn them on in Settings to hear about requests and answers."))
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
                Button(tr("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.footnote.weight(.semibold)).frame(minHeight: 44)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
