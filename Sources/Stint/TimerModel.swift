import Foundation
import AppKit

/// All timer state. Single instance, main-thread only; views observe it, the Nudger drives it.
@MainActor
final class TimerModel: ObservableObject {
    static let shared = TimerModel()

    @Published private(set) var segments: [Segment]
    @Published var config: Config
    @Published private(set) var reviews: [String: Review]
    @Published var now = Date()
    /// Non-nil while a "start the timer?" nudge is pending; shown in the menu bar label.
    @Published var startNudge: String? = nil
    @Published var accessibilityGranted = AXIsProcessTrusted()

    private var ticker: Timer?

    /// True until the first launch has written its settings file.
    let isFirstRun: Bool

    private init() {
        isFirstRun = !FileManager.default.fileExists(atPath: Store.url("config.json").path)
        segments = Store.load("segments.json", default: [Segment]())
        config = Store.load("config.json", default: Config())
        reviews = Store.load("reviews.json", default: [String: Review]())
        Day.boundaryHour = config.dayBoundaryHour
        // Write the config back on every launch, not just the first. Decoding is tolerant, so a
        // setting the file never mentions is invisible — you can't edit a key you can't see.
        // Round-tripping it means every setting, including ones added by a new build, is listed.
        Store.save(config, as: "config.json")
        ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        RunLoop.main.add(ticker!, forMode: .common)
    }

    // MARK: running segment

    var running: Segment? { segments.first { $0.isRunning } }
    var isRunning: Bool { running != nil }
    var isPaused: Bool { running?.isPaused ?? false }
    /// Running and the clock is actually ticking.
    var isActive: Bool { running?.isActive ?? false }

    /// `at` lets you start as of a few minutes ago ("forgot to start"); it never reaches back
    /// past the end of the previous segment, so backdating can't overlap what's already logged.
    func start(activity: String, category: String, comment: String = "", at: Date = Date()) {
        if isRunning { stop() }
        let floor = segments.compactMap(\.end).max() ?? .distantPast
        let begin = min(max(at, floor, Day.start(Date())), Date())
        segments.append(Segment(start: begin, activity: activity, category: category, comment: comment))
        config.lastActivity = activity; config.lastCategory = category
        startNudge = nil
        save()
    }

    func stop(at end: Date = Date()) {
        guard let i = segments.firstIndex(where: { $0.isRunning }) else { return }
        if let j = segments[i].pauses.indices.last, segments[i].pauses[j].end == nil {
            // Stopping while paused: the work really ended when the pause began.
            let pausedAt = segments[i].pauses.remove(at: j).start
            segments[i].end = max(min(end, pausedAt), segments[i].start)
        } else {
            segments[i].end = max(end, segments[i].start)
        }
        // A stray click that lasted under a minute is noise, not work.
        if segments[i].duration() < 60 { segments.remove(at: i) }
        save()
    }

    /// Freeze the clock without ending the segment; resume() continues from the same total.
    /// `at` backdates the pause ("forgot to pause"), never before the last resume.
    func pause(at: Date = Date()) {
        guard let i = segments.firstIndex(where: { $0.isRunning }), !segments[i].isPaused else { return }
        let floor = segments[i].pauses.last?.end ?? segments[i].start
        segments[i].pauses.append(Pause(start: min(max(at, floor), Date())))
        save()
    }

    /// `at` backdates the resume ("forgot to resume"), never before the pause began.
    func resume(at: Date = Date()) {
        guard let i = segments.firstIndex(where: { $0.isRunning }),
              let j = segments[i].pauses.indices.last, segments[i].pauses[j].end == nil else { return }
        let end = min(max(at, segments[i].pauses[j].start), Date())
        // A pause under a minute was a misclick, not a break: drop it.
        if end.timeIntervalSince(segments[i].pauses[j].start) < 60 { segments[i].pauses.remove(at: j) }
        else { segments[i].pauses[j].end = end }
        save()
    }

    /// Change activity/type while running: closes the current segment and opens a new one.
    /// Comment stays with the old segment; the new one starts empty.
    func switchTo(activity: String? = nil, category: String? = nil) {
        guard let r = running else { return }
        let a = activity ?? r.activity, p = category ?? r.category
        if a == r.activity && p == r.category { return }
        if r.duration() < 60 {
            // Changed your mind right after starting: just fix the running segment.
            updateRunning { $0.activity = a; $0.category = p }
        } else {
            stop(); start(activity: a, category: p)
        }
        config.lastActivity = a; config.lastCategory = p
        save()
    }

    /// Edit any segment — running or finished, today or earlier. Times are normalized
    /// afterwards, so callers can set one field and trust the rest to follow.
    func update(segmentId: String, _ mutate: (inout Segment) -> Void) {
        guard let i = segments.firstIndex(where: { $0.id == segmentId }) else { return }
        let wasRunning = segments[i].isRunning
        mutate(&segments[i])
        if wasRunning { segments[i].end = nil }  // the running segment stays running
        segments[i].normalize(now: now)
        save()
    }

    func updateRunning(_ mutate: (inout Segment) -> Void) {
        guard let r = running else { return }
        update(segmentId: r.id, mutate)
    }

    /// Away handling (idle, sleep, lock): cut the away time out of the running segment.
    func subtractAway(since awayStart: Date) {
        guard let r = running, r.isActive, awayStart > r.start else { return }
        stop(at: awayStart)
        start(activity: r.activity, category: r.category)
    }

    func delete(segmentId: String) { segments.removeAll { $0.id == segmentId }; save() }

    /// Swap one segment for the pieces the Adjust window made of it (a split by activity, say).
    /// The pieces are ordered; only the last may be running. If the timer was stopped while the
    /// window was open, that stop stands: the last piece takes the live end.
    func replace(segmentId: String, with pieces: [Segment]) {
        guard let i = segments.firstIndex(where: { $0.id == segmentId }), !pieces.isEmpty else { return }
        var ps = pieces
        for j in ps.indices {
            if j < ps.count - 1, ps[j].end == nil { ps[j].end = ps[j + 1].start }
            ps[j].normalize(now: now)
        }
        if let liveEnd = segments[i].end, ps[ps.count - 1].end == nil { ps[ps.count - 1].end = liveEnd }
        // A piece under a minute is a slip of the picker, not work.
        ps.removeAll { !$0.isRunning && $0.duration(now: now) < 60 }
        segments.replaceSubrange(i...i, with: ps)
        save()
    }

    // MARK: per-day views

    func segments(on day: Date) -> [Segment] {
        let k = Day.key(day)
        return segments.filter { Day.key($0.start) == k }.sorted { $0.start < $1.start }
    }
    func tracked(on day: Date) -> TimeInterval { segments(on: day).reduce(0) { $0 + $1.duration(now: now) } }
    /// The work day in progress — yesterday's date when it's past midnight but before the boundary.
    var trackedToday: TimeInterval { tracked(on: now) }

    /// Group the day's segments by activity × category, round to the configured step.
    /// Rounds each group, so a 1-minute accidental start rounds away to nothing.
    func proposedEntries(on day: Date) -> [Entry] {
        var order: [String] = [], sum: [String: TimeInterval] = [:], comments: [String: [String]] = [:]
        for s in segments(on: day) {
            let key = s.activity + "\u{1F}" + s.category
            if sum[key] == nil { order.append(key); sum[key] = 0; comments[key] = [] }
            sum[key]! += s.duration(now: now)
            let c = s.comment.trimmingCharacters(in: .whitespaces)
            if !c.isEmpty && !comments[key]!.contains(c) { comments[key]!.append(c) }
        }
        let step = max(config.roundToHours, 0.05)
        return order.compactMap { key in
            let parts = key.components(separatedBy: "\u{1F}")
            let hours = (sum[key]! / 3600 / step).rounded() * step
            guard hours > 0 else { return nil }
            return Entry(activity: parts[0], category: parts[1], hours: hours, comment: comments[key]!.joined(separator: "; "))
        }
    }

    func review(for day: Date) -> Review {
        reviews[Day.key(day)] ?? Review(entries: proposedEntries(on: day))
    }
    func saveReview(_ review: Review, for day: Date) { reviews[Day.key(day)] = review; save() }
    func resetReview(for day: Date) { reviews[Day.key(day)] = nil; save() }
    func isLogged(_ day: Date) -> Bool { reviews[Day.key(day)]?.loggedAt != nil }

    /// "I've put these hours where they belong." Keeps the rows as they were at that moment.
    func markLogged(entries: [Entry], day: Date) {
        var r = reviews[Day.key(day)] ?? Review(entries: entries)
        r.entries = entries; r.loggedAt = Date()
        reviews[Day.key(day)] = r
        save()
    }
    func unmarkLogged(_ day: Date) { reviews[Day.key(day)]?.loggedAt = nil; save() }

    /// Edited or logged days keep their rows, so time tracked afterwards isn't in them. True
    /// when that gap is big enough to be worth pointing out.
    func rowsDifferFromTracked(on day: Date) -> Bool {
        guard let r = reviews[Day.key(day)] else { return false }
        let hours = r.entries.reduce(0) { $0 + $1.hours }
        return abs(hours - tracked(on: day) / 3600) >= max(config.roundToHours * 2, 0.5)
    }

    // MARK: label

    var labelText: String {
        if let r = running { return (r.isPaused ? "⏸ " : "⏱ ") + Fmt.clock(r.duration(now: now)).dropLast(3) }
        if startNudge != nil { return "⏱ start?" }
        return "⏱"
    }

    // MARK: persistence

    func save() {
        Store.save(segments, as: "segments.json")
        Store.save(config, as: "config.json")
        Store.save(reviews, as: "reviews.json")
        Sync.shared.changed()
    }
    /// Called by the settings window after every change.
    func configChanged() {
        Day.boundaryHour = config.dayBoundaryHour
        Store.save(config, as: "config.json")
        Sync.shared.changed()
    }

    /// When another device last started, paused or stopped the timer.
    private(set) var changedElsewhere = Date.distantPast

    /// What Sync got from the server. Saved, but not sent back.
    func takeFromServer(segments new: [Segment], reviews newReviews: [String: Review], config newConfig: Config) {
        if new != segments {
            func live(_ s: Segment?) -> [String] { s.map { [$0.id, "\($0.isPaused)", "\($0.pauses.count)"] } ?? [] }
            let before = live(running)
            segments = new
            if live(running) != before {
                changedElsewhere = Date()
                startNudge = nil
            }
        }
        if newReviews != reviews { reviews = newReviews }
        var c = newConfig
        // The menu offers what was tracked last, wherever that was.
        if let last = segments.last { c.lastActivity = last.activity; c.lastCategory = last.category }
        if c != config { config = c; Day.boundaryHour = c.dayBoundaryHour }
        Store.save(segments, as: "segments.json")
        Store.save(config, as: "config.json")
        Store.save(reviews, as: "reviews.json")
    }
}
