import Foundation
import UserNotifications

/// The two reminder switches (Settings > Notifications), both on by default.
enum ReminderSwitches {
    static let sleepKey = "notifySleepReminders"
    static let limitKey = "notifyLimitWarnings"
    static var sleepOn: Bool { UserDefaults.standard.object(forKey: sleepKey) as? Bool ?? true }
    static var limitOn: Bool { UserDefaults.standard.object(forKey: limitKey) as? Bool ?? true }
}

/// Local reminders: sleep habits (SleepReminders) and Screen Time limit warnings (ScreenLimitWarnings, posted by the
/// Screen Time extension). Local only: no server, nothing shared.
extension AppModel {
    /// Unit tests never touch the real notification center.
    private static var isUnitTest: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    /// Coalesces many changes in a row into one refresh a moment later.
    func scheduleReminderRefresh() {
        guard !Self.isUnitTest else { return }
        reminderTask?.cancel()
        reminderTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.refreshReminders()
        }
    }

    @MainActor
    func refreshReminders() async {
        writeLimitWarningConfigs()
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(SleepReminders.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard ReminderSwitches.sleepOn else { return }
        for r in sleepReminderPlan() {
            guard let h = habit(r.habitID) else { continue }
            let c = UNMutableNotificationContent()
            (c.title, c.body) = sleepReminderText(r, habit: h)
            c.sound = .default
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireAt)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: c,
                                                         trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// Every sleep habit's reminders from its own settings and each night's state.
    func sleepReminderPlan() -> [SleepReminders.Reminder] {
        let index = ResultIndex.index(effectiveResults)
        return data.habits.compactMap { h -> [SleepReminders.Reminder]? in
            guard let sleep = h.sleep else { return nil }
            let excused = ExceptionRules.excusedDays(data.exceptions, habit: h.id)
            let shared = sharedStreak(linkedTo: h.id) != nil
            return SleepReminders.plan(habitID: h.id, settings: sleep, streak: current(habit: h.id), shared: shared, now: currentTime,
                                       calendar: calendar) { night in
                let r = index[ResultIndex.Key(memberID: AppData.meID, habitID: h.id, day: night)]
                return SleepReminders.Night(due: h.schedule.isDue(night), onBreak: excused.contains(night),
                                            tapped: (r?.status ?? .none) != .none, settled: r?.settled == true)
            }
        }.flatMap { $0 }
    }

    func sleepReminderText(_ r: SleepReminders.Reminder, habit h: Habit) -> (String, String) {
        let streak = current(habit: h.id)
        switch r.kind {
        case .bedtime:
            let bed = SleepSettler(calendar: calendar).bedtime(night: r.night.start(in: timeZone), settings: h.sleep ?? SleepSettings())
            return (tr("Bedtime soon"), tr("\(h.name): tap Going to bed before \(bed.formatted(date: .omitted, time: .shortened))."))
        case .atRisk:
            return (tr("Your streak is about to end"), tr("\(h.name): it is bedtime. Tap Going to bed to keep your \(String(streak)) night streak."))
        case .morning:
            return (tr("Good morning"), tr("Open Fun Streak so last night counts for your group."))
        }
    }

    /// The texts, quiet days and lit nights the Screen Time extension needs for each limit habit and sleep habit, in the app's
    /// language. It posts "almost out of time" at 80%, "your fire went out" when the limit passes, and the morning result note.
    /// No app names and no habit names: nothing private on the lock screen.
    func writeLimitWarningConfigs() {
        let today = todayKey
        for h in data.habits {
            guard h.screenLimit != nil || h.sleep != nil else {
                if ScreenLimitWarnings.load(habit: h.id) != nil { ScreenLimitWarnings.remove(habit: h.id) }    // cheap on every change
                continue
            }
            let excused = ExceptionRules.excusedDays(data.exceptions, habit: h.id)
            let quiet = (-2..<14).map { today.adding($0) }.filter { excused.contains($0) || !h.schedule.isDue($0) }
            let streak = current(habit: h.id)
            var config = ScreenLimitWarnings.Config(
                enabled: h.sleep != nil ? ReminderSwitches.sleepOn : ReminderSwitches.limitOn,
                warnTitle: tr("Almost out of time"),
                warnBody: tr("Your fire is about to go out 🔥"),
                overTitle: tr("Your fire went out 💨"),
                overBody: tr("Limit passed."),
                quietDays: quiet)
            if h.sleep != nil {
                // The fire is lit by "Going to bed": the nights tapped (tonight and the two before).
                config.litDays = (-2...1).map { today.adding($0) }.filter { d in
                    (data.results.first { $0.habitID == h.id && $0.memberID == AppData.meID && $0.day == d }?.status ?? .none) != .none
                }
                config.unlit = ScreenLimitWarnings.Texts(
                    warnTitle: tr("Almost at your sleep limit"),
                    warnBody: tr("Phone use after bedtime is almost at your limit."),
                    overTitle: tr("Phone used past your sleep limit"),
                    overBody: tr("Tonight will not count."))
                config.result = ScreenLimitWarnings.Result(
                    countedTitle: tr("Last night counted 🔥"),
                    countedBody: tr("Streak \(String(streak + 1)) 🔥"),
                    missedTitle: streak >= 1 ? tr("Last night did not count. Streak reset") : tr("Last night did not count"),
                    phoneBody: tr("Phone used after bedtime."),
                    notTappedBody: tr("You did not tap Going to bed."),
                    hadStreak: streak >= 1)
            }
            if ScreenLimitWarnings.load(habit: h.id) != config { ScreenLimitWarnings.save(config, habit: h.id) }
        }
    }

    /// Asked once when the person saves a sleep or limit habit (reminders need the permission). Never in UI tests.
    @MainActor
    func askForReminderPermissionIfNeeded() async {
        guard !Self.isUnitTest, !ProcessInfo.processInfo.arguments.contains("-uiTestSeed") else { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refreshNotifyStatus()
    }
}
