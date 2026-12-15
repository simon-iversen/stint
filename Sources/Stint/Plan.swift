import Foundation
import AppKit
import SwiftUI
import UserNotifications

/// One step of a plan: a stretch of work on an activity, or a break.
struct Block: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var isBreak: Bool
    var minutes: Int
    /// Work blocks only. nil = don't switch; keep whatever the timer is on.
    var activity: String? = nil
    var category: String? = nil

    static func work(_ minutes: Int, _ activity: String? = nil, _ category: String? = nil) -> Block {
        Block(isBreak: false, minutes: minutes, activity: activity, category: category)
    }
    static func rest(_ minutes: Int) -> Block { Block(isBreak: true, minutes: minutes) }

    var duration: TimeInterval { Double(max(minutes, 1)) * 60 }

    /// The classic cycle: work, short break, … with the last break a long one.
    static func pomodoro(work: Int, rest: Int, longRest: Int, every: Int) -> [Block] {
        var out: [Block] = []
        for k in 1...max(every, 1) { out.append(.work(work)); out.append(.rest(k == every ? longRest : rest)) }
        return out
    }
}

/// What plan.json holds: the blocks, and where in them the runner is (if it is running).
struct PlanState: Codable {
    var blocks: [Block] = []
    var loop: Bool = false
    var index: Int? = nil
    var remaining: TimeInterval = 0
    var lastTick: Date = Date()
    var timerPausedByPlan: Bool = false
}

/// A block placed on the clock: when it starts and ends if the plan runs as written.
struct Scheduled: Identifiable {
    let block: Block
    let start: Date
    let end: Date
    let done: Bool
    let isCurrent: Bool
    var id: String { block.id }
}

/// Drives the timer through a plan: switches activity when a work block starts, pauses for
/// the breaks that should pause (lunch, or all of them if you've set that), resumes when the
/// break is over, stops when the plan is done. A sound and a notification at each transition.
///
/// The timer stays the source of truth: Stop ends the plan, a manual Pause in a work block
/// freezes the block's clock, resuming early from a paused break jumps to the next work block.
@MainActor
final class PlanRunner: ObservableObject {
    static let shared = PlanRunner()
    private let model = TimerModel.shared

    @Published var blocks: [Block] {
        didSet {
            // Retyping the current block's length moves its deadline by the same amount.
            if let i = index, i < blocks.count, i < oldValue.count, oldValue.count == blocks.count,
               oldValue[i].id == blocks[i].id, oldValue[i].minutes != blocks[i].minutes {
                remaining += Double(blocks[i].minutes - oldValue[i].minutes) * 60
            }
            save()
        }
    }
    @Published var loop: Bool { didSet { save() } }
    @Published private(set) var index: Int? = nil
    @Published private(set) var remaining: TimeInterval = 0
    /// True while a planned break has the timer paused (so the nudger stays quiet).
    @Published private(set) var timerPausedByPlan = false
    private var lastTick = Date()
    private var ticker: Timer?

    var isRunning: Bool { index != nil }
    var current: Block? { index.flatMap { $0 < blocks.count ? blocks[$0] : nil } }
    var onBreak: Bool { current?.isBreak ?? false }

    private init() {
        let s = Store.load("plan.json", default: PlanState())
        blocks = s.blocks; loop = s.loop
        // Pick up a plan that was running when the app last quit (a rebuild, say): if the timer
        // is still running, continue where we were, catching up on the time that passed.
        if let i = s.index, i < s.blocks.count, model.isRunning {
            index = i; remaining = s.remaining - Date().timeIntervalSince(s.lastTick)
            timerPausedByPlan = s.timerPausedByPlan && model.isPaused
            var guardCount = 0
            while index != nil, remaining <= 0, guardCount < 100 { advance(announce: false); guardCount += 1 }
        }
        lastTick = Date()
        ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        RunLoop.main.add(ticker!, forMode: .common)
    }

    // MARK: rules

    /// Does this break take the timer off the clock? Short ones don't (unless configured to);
    /// anything longer than a coffee break — lunch — always does.
    func pausesTimer(_ b: Block) -> Bool {
        b.isBreak && (!model.config.shortBreaksCountAsWork || b.minutes > model.config.shortBreakMaxMinutes)
    }

    // MARK: control

    /// Start the plan from the first block. `activity`/`category` are used if the timer isn't
    /// running and the first work block doesn't name its own.
    func start(activity: String? = nil, category: String? = nil) {
        guard blocks.contains(where: { !$0.isBreak }) else { return }
        if let a = activity, let p = category, !model.isRunning {
            model.start(activity: a, category: p)
        }
        timerPausedByPlan = false
        enter(0, announce: false)
    }

    func startPomodoro(work: Int? = nil, rest: Int? = nil, activity: String, category: String) {
        let c = model.config
        blocks = Block.pomodoro(work: work ?? c.pomodoroWorkMinutes, rest: rest ?? c.pomodoroBreakMinutes,
                                longRest: max(c.pomodoroLongBreakMinutes, rest ?? c.pomodoroBreakMinutes), every: c.pomodoroLongBreakEvery)
        loop = true
        start(activity: activity, category: category)
    }

    /// Jump to the next block now.
    func skip() { advance(announce: false) }
    func extend(minutes: Int) { guard isRunning else { return }; remaining += Double(minutes) * 60; save() }

    /// Drop the plan; the timer is left as it is (paused stays paused, running stays running).
    func end() {
        index = nil; remaining = 0; timerPausedByPlan = false
        save()
    }

    func remove(at offsets: IndexSet) {
        guard let i = index else { blocks.remove(atOffsets: offsets); return }
        // Never remove what's done or in progress while running.
        blocks.remove(atOffsets: IndexSet(offsets.filter { $0 > i }))
    }
    func remove(id: String) {
        guard let j = blocks.firstIndex(where: { $0.id == id }) else { return }
        remove(at: IndexSet(integer: j))
    }
    func move(from source: IndexSet, to destination: Int) {
        if let i = index, source.contains(where: { $0 <= i }) || destination <= i { return }
        blocks.move(fromOffsets: source, toOffset: destination)
    }
    func binding(for id: String) -> Binding<Block>? {
        guard let j = blocks.firstIndex(where: { $0.id == id }) else { return nil }
        return Binding(get: { self.blocks.first { $0.id == id } ?? (j < self.blocks.count ? self.blocks[j] : .rest(5)) },
                       set: { new in if let k = self.blocks.firstIndex(where: { $0.id == id }) { self.blocks[k] = new } })
    }
    func clear() { guard !isRunning else { return }; blocks = []; loop = false }

    // MARK: the clock

    private func tick() {
        let now = Date()
        defer { lastTick = now }
        guard let i = index, i < blocks.count else { if index != nil { end() }; return }
        if !model.isRunning { end(); return }  // Stop was pressed: the plan is over too
        let b = blocks[i], dt = now.timeIntervalSince(lastTick)
        if b.isBreak {
            // Resumed by hand during a paused break: back to work early.
            if timerPausedByPlan && model.isActive { timerPausedByPlan = false; advance(announce: false); return }
            remaining -= dt
        } else if model.isActive {
            remaining -= dt   // a manual pause freezes the block
        }
        if remaining <= 0 { advance(announce: true) }
        else if Int(remaining) % 15 == 0 { save() }
    }

    private func advance(announce: Bool) {
        guard let i = index else { return }
        var next = i + 1
        if next >= blocks.count {
            if loop, !blocks.isEmpty { next = 0 } else { finish(); return }
        }
        enter(next, announce: announce, after: blocks[i])
    }

    private func enter(_ j: Int, announce: Bool, after previous: Block? = nil) {
        let b = blocks[j]
        index = j; remaining = b.duration
        if timerPausedByPlan { model.resume(); timerPausedByPlan = false }
        if !model.isRunning {
            let c = model.config
            model.start(activity: b.activity ?? (c.lastActivity.isEmpty ? c.activities.first ?? "Work" : c.lastActivity),
                        category: b.category ?? (c.lastCategory.isEmpty ? c.categories.first ?? "Internal" : c.lastCategory))
        }
        if b.isBreak {
            if pausesTimer(b) { model.pause(); timerPausedByPlan = true }
            if announce {
                Sound.play(model.config.workEndSound)
                Notify.post(title: "Break — \(b.minutes) min", body: timerPausedByPlan ? "Timer paused. It resumes when the break is over." : "Still on the clock. Back to work in \(b.minutes) min.")
            }
        } else {
            model.switchTo(activity: b.activity, category: b.category)
            if announce, let r = model.running {
                Sound.play((previous?.isBreak ?? false) ? model.config.breakEndSound : model.config.workEndSound)
                Notify.post(title: (previous?.isBreak ?? false) ? "Break's over" : "Next block",
                            body: "\(r.activity) · \(r.category) for \(b.minutes) min.")
            }
        }
        save()
    }

    private func finish() {
        index = nil; remaining = 0; timerPausedByPlan = false
        model.stop()
        Sound.play(model.config.planEndSound)
        Notify.post(title: "Plan complete", body: "Timer stopped. \(Fmt.hm(model.trackedToday)) tracked today — ⏱ → Review & log when you're ready.")
        save()
    }

    // MARK: projection

    /// Every block on the clock, from `now`: done ones flagged, the current one with what's
    /// left of it, the rest chained after — so you can see when the day ends before you commit.
    func schedule(now: Date) -> [Scheduled] {
        var t = now, out: [Scheduled] = []
        for (j, b) in blocks.enumerated() {
            if let i = index, j < i { out.append(Scheduled(block: b, start: t, end: t, done: true, isCurrent: false)); continue }
            let len = j == index ? max(remaining, 0) : b.duration
            out.append(Scheduled(block: b, start: t, end: t.addingTimeInterval(len), done: false, isCurrent: j == index))
            t = t.addingTimeInterval(len)
        }
        return out
    }

    struct Summary {
        var endsAt: Date?
        var work: TimeInterval = 0     // minutes of work blocks still ahead (incl. the rest of this one)
        var breaks: TimeInterval = 0
        var onClock: TimeInterval = 0  // what the timer will add: work + breaks that stay on the clock
        var perKey: [(String, TimeInterval)] = []
    }
    func summary(now: Date) -> Summary {
        var s = Summary()
        var order: [String] = [], sum: [String: TimeInterval] = [:]
        var lastActivity = model.running?.activity ?? model.config.lastActivity
        var lastType = model.running?.category ?? model.config.lastCategory
        for sc in schedule(now: now) where !sc.done {
            let len = sc.end.timeIntervalSince(sc.start)
            s.endsAt = sc.end
            if sc.block.isBreak {
                s.breaks += len
                if !pausesTimer(sc.block) { s.onClock += len }
            } else {
                s.work += len; s.onClock += len
                lastActivity = sc.block.activity ?? lastActivity; lastType = sc.block.category ?? lastType
                let key = lastActivity + " · " + lastType
                if sum[key] == nil { order.append(key); sum[key] = 0 }
                sum[key]! += len
            }
        }
        s.perKey = order.map { ($0, sum[$0]!) }
        return s
    }

    /// What the menu bar shows next to the elapsed time while a plan runs.
    var labelSuffix: String {
        guard let b = current else { return "" }
        let left = remaining >= 60 ? "\(Int((remaining / 60).rounded(.up)))m" : Fmt.mmss(remaining)
        return (b.isBreak ? "☕ " : "🍅 ") + left
    }

    // MARK: persistence

    private func save() {
        Store.save(PlanState(blocks: blocks, loop: loop, index: index, remaining: remaining,
                             lastTick: Date(), timerPausedByPlan: timerPausedByPlan), as: "plan.json")
    }
}

enum Sound {
    /// A system sound by name (Glass, Hero, …); silently nothing if the name is empty or unknown.
    static func play(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        if let s = NSSound(named: NSSound.Name(n)) { s.play(); return }
        if let s = NSSound(contentsOfFile: "/System/Library/Sounds/\(n).aiff", byReference: true) { s.play(); return }
        NSSound.beep()
    }
}

enum Notify {
    /// A plain notification; the sound is played separately so it's heard even when
    /// notification sounds are off.
    static func post(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.categoryIdentifier = "INFO"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "plan", content: c, trigger: nil)) { err in
            if let err { NSLog("Stint: notification failed: \(err)") }
        }
    }
}
