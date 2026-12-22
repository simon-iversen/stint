import Foundation
import AppKit
import ApplicationServices
import UserNotifications

/// Watches for the two ways a manual timer goes wrong — forgot to start, forgot to stop —
/// and nothing else. It never records time by itself.
///
/// Forgot to start: timer stopped, and a "work" window (an app picked in Settings, or a
/// window whose title contains one of the words picked there) has been frontmost for N minutes
/// with you actually typing → notification with a "Start" button + menu bar label "start?".
///
/// Forgot to stop: timer running and no keyboard/mouse input for N minutes, or the Mac slept
/// or locked → when you come back, one dialog: subtract the away time, keep it, or stop at the
/// moment you left.
@MainActor
final class Nudger: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Nudger()
    private let model = TimerModel.shared
    private var timer: Timer?
    private var workStreak: TimeInterval = 0
    private var snoozeUntil = Date.distantPast
    private var awayStart: Date? = nil
    private var awayAsked = false
    private var logReminderDay = ""
    private let tick: TimeInterval = 30

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let startAction = UNNotificationAction(identifier: "START", title: "Start timer", options: [])
        let resumeAction = UNNotificationAction(identifier: "RESUME", title: "Resume timer", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "START_NUDGE", actions: [startAction], intentIdentifiers: []),
            UNNotificationCategory(identifier: "RESUME_NUDGE", actions: [resumeAction], intentIdentifiers: []),
            UNNotificationCategory(identifier: "INFO", actions: [], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(wentAway), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(cameBack), name: NSWorkspace.didWakeNotification, object: nil)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(wentAway), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(cameBack), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)

        timer = Timer(timeInterval: tick, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
        RunLoop.main.add(timer!, forMode: .common)
    }

    // MARK: sampling

    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Focused window title of the frontmost app via Accessibility (nil without the grant).
    static func frontWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    /// Returns a short description of the work context in front, or nil if it's not work.
    func workContext() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? "an app"
        if let bid = app.bundleIdentifier, model.config.workBundleIds.contains(bid) { return name }
        guard model.accessibilityGranted, let title = Self.frontWindowTitle(pid: app.processIdentifier) else { return nil }
        let t = title.lowercased()
        if model.config.workTitleContains.contains(where: { !$0.isEmpty && t.contains($0.lowercased()) }) {
            return "\(name): \(title.count > 60 ? String(title.prefix(60)) + "…" : title)"
        }
        return nil
    }

    private func poll() {
        let idle = Self.idleSeconds()
        model.accessibilityGranted = AXIsProcessTrusted()
        let cfg = model.config

        if model.isActive {
            workStreak = 0
            if awayStart == nil, idle >= Double(cfg.awayMinutes * 60) {
                awayStart = Date().addingTimeInterval(-idle); awayAsked = false
            } else if let since = awayStart, idle < tick, !awayAsked {
                Task { await askAboutAway(since: since) }
            }
        } else if model.isPaused {
            // Paused: the clock is frozen, so away time can't leak in. Watch instead for
            // "forgot to resume": working in a work window while the timer is paused —
            // unless a plan paused it for a break, which resumes on its own.
            awayStart = nil
            if PlanRunner.shared.timerPausedByPlan { workStreak = 0; return }
            if idle < 120, workContext() != nil { workStreak += tick } else { workStreak = 0 }
            if workStreak >= Double(cfg.startNudgeMinutes * 60), Date() >= snoozeUntil, let ctx = workContext() {
                nudgeResume(context: ctx)
            }
        } else {
            awayStart = nil
            if idle < 120, workContext() != nil { workStreak += tick } else { workStreak = 0 }
            if workStreak >= Double(cfg.startNudgeMinutes * 60), Date() >= snoozeUntil, let ctx = workContext() {
                nudgeStart(context: ctx)
            }
            remindToLogIfNeeded()
        }
    }

    // MARK: forgot to start

    private func nudgeStart(context: String) {
        snoozeUntil = Date().addingTimeInterval(Double(model.config.nudgeSnoozeMinutes * 60))
        workStreak = 0
        model.startNudge = context
        let last = model.config.lastActivity.isEmpty ? "" : " (\(model.config.lastActivity) · \(model.config.lastCategory))"
        notify(title: "Timer isn't running", body: "\(context) has been in front for \(model.config.startNudgeMinutes) min. Start\(last)?",
               category: "START_NUDGE", id: "start-nudge")
    }

    /// Timer paused but a work window has been in front: probably forgot to resume.
    private func nudgeResume(context: String) {
        snoozeUntil = Date().addingTimeInterval(Double(model.config.nudgeSnoozeMinutes * 60))
        workStreak = 0
        guard let r = model.running else { return }
        notify(title: "Timer is paused", body: "\(context) has been in front for \(model.config.startNudgeMinutes) min while \(r.activity) · \(r.category) is paused. Resume?",
               category: "RESUME_NUDGE", id: "resume-nudge")
    }

    // MARK: forgot to stop

    @objc private func wentAway() {
        Task { @MainActor in
            guard self.model.isActive, self.awayStart == nil else { return }
            self.awayStart = Date(); self.awayAsked = false
        }
    }
    @objc private func cameBack() {
        Task { @MainActor in
            guard let since = self.awayStart else { return }
            let gap = Date().timeIntervalSince(since)
            if gap < Double(self.model.config.awayMinutes * 60) { self.awayStart = nil; return }
            if !self.awayAsked { await self.askAboutAway(since: since) }
        }
    }

    private func askAboutAway(since: Date) async {
        awayAsked = true
        // The timer may have been used from the web page while this Mac was away. Then the time is
        // already right, and there is nothing to ask.
        await Sync.shared.catchUp(atMost: 8)
        guard let r = model.running, r.isActive, model.changedElsewhere < since else { awayStart = nil; return }
        let gap = Date().timeIntervalSince(since)
        let alert = NSAlert()
        alert.messageText = "Away for \(Fmt.hm(gap))"
        alert.informativeText = "The timer kept running on \(r.activity) · \(r.category) since \(Fmt.time.string(from: since)). What should happen with those \(Fmt.hm(gap))?"
        alert.addButton(withTitle: "Subtract them")
        alert.addButton(withTitle: "Keep them")
        alert.addButton(withTitle: "Stop timer at \(Fmt.time.string(from: since))")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn: model.subtractAway(since: since)
        case .alertThirdButtonReturn: model.stop(at: since)
        default: break
        }
        awayStart = nil
    }

    // MARK: forgot to log

    private func remindToLogIfNeeded() {
        let today = Date(), key = Day.key(today)
        guard logReminderDay != key,
              Calendar.current.component(.hour, from: today) >= model.config.logReminderHour,
              !model.isLogged(today), model.trackedToday >= 15 * 60 else { return }
        logReminderDay = key
        notify(title: "Log today's hours?", body: "\(Fmt.hm(model.trackedToday)) tracked today and not marked as logged yet. Open ⏱ → Review & log.",
               category: "INFO", id: "log-reminder")
    }

    // MARK: notifications

    private func notify(title: String, body: String, category: String, id: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.categoryIdentifier = category; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil)) { err in
            if let err { NSLog("Stint: notification failed: \(err)") }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler handler: @escaping () -> Void) {
        let action = response.actionIdentifier
        Task { @MainActor in
            if action == "START" {
                let m = TimerModel.shared
                let a = m.config.lastActivity.isEmpty ? (m.config.activities.first ?? "Work") : m.config.lastActivity
                let p = m.config.lastCategory.isEmpty ? (m.config.categories.first ?? "Internal") : m.config.lastCategory
                m.start(activity: a, category: p)
            } else if action == "RESUME" {
                TimerModel.shared.resume()
            }
            handler()
        }
    }
}
