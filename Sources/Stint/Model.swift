import Foundation

/// A break taken inside a segment. `end == nil` means the segment is paused right now.
struct Pause: Codable, Equatable {
    var start: Date
    var end: Date? = nil
}

/// One stretch of tracked time. `end == nil` means it is the running segment.
/// Pauses live inside the segment, so pause/resume keeps one continuous timer
/// instead of splitting the work into chunks; paused time never counts as work.
struct Segment: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var start: Date
    var end: Date? = nil
    var activity: String
    var category: String
    var comment: String = ""
    var pauses: [Pause] = []

    var isRunning: Bool { end == nil }
    var isPaused: Bool { end == nil && !pauses.isEmpty && pauses.last?.end == nil }
    /// Running and the clock is actually ticking (not paused).
    var isActive: Bool { isRunning && !isPaused }

    func pausedTime(now: Date = Date()) -> TimeInterval {
        let cap = end ?? now
        return pauses.reduce(0) { $0 + max(0, min($1.end ?? now, cap).timeIntervalSince(max($1.start, start))) }
    }
    func duration(now: Date = Date()) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start) - pausedTime(now: now))
    }

    init(start: Date, activity: String, category: String, comment: String = "") {
        self.start = start; self.activity = activity; self.category = category; self.comment = comment
    }

    /// Put hand-edited times back into shape: end never before start, pauses inside the
    /// segment, in order, none of zero length (the open one while paused excepted), and
    /// overlapping pauses merged. Every edit goes through here, so the UI can offer plain
    /// pickers without checking the neighbours itself.
    mutating func normalize(now: Date = Date()) {
        if let e = end, e < start { end = start }
        let cap = end ?? now
        var clean: [Pause] = []
        for var p in pauses {
            p.start = min(max(p.start, start), cap)
            if let pe = p.end { p.end = min(max(pe, p.start), cap) }
            if let pe = p.end, pe <= p.start { continue }
            clean.append(p)
        }
        clean.sort { $0.start < $1.start }
        var merged: [Pause] = []
        for p in clean {
            if var last = merged.last, p.start <= (last.end ?? now) {
                if let le = last.end, let pe = p.end { last.end = max(le, pe) } else { last.end = nil }
                merged[merged.count - 1] = last
            } else { merged.append(p) }
        }
        pauses = merged
    }

    // Tolerant decoding: segments.json written before pauses existed loads fine.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        activity = try c.decode(String.self, forKey: .activity)
        category = try c.decode(String.self, forKey: .category)
        comment = try c.decodeIfPresent(String.self, forKey: .comment) ?? ""
        pauses = try c.decodeIfPresent([Pause].self, forKey: .pauses) ?? []
    }
}

/// One row of a day's hours: activity × category.
struct Entry: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var activity: String
    var category: String
    var hours: Double
    var comment: String = ""
}

/// The reviewed/edited version of a day, kept so reopening the review keeps your edits.
struct Review: Codable, Equatable {
    var entries: [Entry]
    var editedAt: Date? = nil
    var loggedAt: Date? = nil
}

struct Config: Codable, Equatable {
    var activities: [String] = ["Project work", "Meetings", "Email & admin"]
    var categories: [String] = ["Billable", "Internal"]
    /// Frontmost apps that mean "work" (start nudge). Bundle ids, no permission needed.
    var workBundleIds: [String] = []
    /// Window-title substrings that mean "work" (case-insensitive). Needs Accessibility.
    var workTitleContains: [String] = []
    var startNudgeMinutes: Int = 5      // work window in front this long while stopped → nudge
    var awayMinutes: Int = 10           // no input this long while running → ask on return
    var nudgeSnoozeMinutes: Int = 15    // quiet period after a nudge
    var logReminderHour: Int = 16       // after this hour: remind if today isn't marked as logged
    /// Hour the work day rolls over. Work before it counts for the previous day, so a session
    /// that runs past midnight stays on the day it started. 0 = plain calendar midnight.
    var dayBoundaryHour: Int = 4
    var roundToHours: Double = 0.25
    // Pomodoro / plan. Blocks are minutes; sounds are names from /System/Library/Sounds
    // (Basso, Blow, Bottle, Frog, Funk, Glass, Hero, Morse, Ping, Pop, Purr, Sosumi, Submarine, Tink).
    var pomodoroWorkMinutes: Int = 25
    var pomodoroBreakMinutes: Int = 5
    var pomodoroLongBreakMinutes: Int = 15
    var pomodoroLongBreakEvery: Int = 4  // every Nth break is the long one
    /// Short breaks stay on the clock: a coffee break is part of a work hour, not a deduction.
    /// false = every planned break pauses the timer.
    var shortBreaksCountAsWork: Bool = true
    /// A planned break longer than this (lunch) always pauses the timer, whatever the above says.
    var shortBreakMaxMinutes: Int = 10
    var workEndSound: String = "Glass"
    var breakEndSound: String = "Hero"
    var planEndSound: String = "Blow"
    var lastActivity: String = ""
    var lastCategory: String = ""

    init() {}

    // Tolerant decoding: a hand-edited config.json missing keys falls back to defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        activities = try c.decodeIfPresent([String].self, forKey: .activities) ?? d.activities
        categories = try c.decodeIfPresent([String].self, forKey: .categories) ?? d.categories
        workBundleIds = try c.decodeIfPresent([String].self, forKey: .workBundleIds) ?? d.workBundleIds
        workTitleContains = try c.decodeIfPresent([String].self, forKey: .workTitleContains) ?? d.workTitleContains
        startNudgeMinutes = try c.decodeIfPresent(Int.self, forKey: .startNudgeMinutes) ?? d.startNudgeMinutes
        awayMinutes = try c.decodeIfPresent(Int.self, forKey: .awayMinutes) ?? d.awayMinutes
        nudgeSnoozeMinutes = try c.decodeIfPresent(Int.self, forKey: .nudgeSnoozeMinutes) ?? d.nudgeSnoozeMinutes
        logReminderHour = try c.decodeIfPresent(Int.self, forKey: .logReminderHour) ?? d.logReminderHour
        dayBoundaryHour = min(max(try c.decodeIfPresent(Int.self, forKey: .dayBoundaryHour) ?? d.dayBoundaryHour, 0), 12)
        roundToHours = try c.decodeIfPresent(Double.self, forKey: .roundToHours) ?? d.roundToHours
        pomodoroWorkMinutes = max(try c.decodeIfPresent(Int.self, forKey: .pomodoroWorkMinutes) ?? d.pomodoroWorkMinutes, 1)
        pomodoroBreakMinutes = max(try c.decodeIfPresent(Int.self, forKey: .pomodoroBreakMinutes) ?? d.pomodoroBreakMinutes, 1)
        pomodoroLongBreakMinutes = max(try c.decodeIfPresent(Int.self, forKey: .pomodoroLongBreakMinutes) ?? d.pomodoroLongBreakMinutes, 1)
        pomodoroLongBreakEvery = max(try c.decodeIfPresent(Int.self, forKey: .pomodoroLongBreakEvery) ?? d.pomodoroLongBreakEvery, 1)
        shortBreaksCountAsWork = try c.decodeIfPresent(Bool.self, forKey: .shortBreaksCountAsWork) ?? d.shortBreaksCountAsWork
        shortBreakMaxMinutes = try c.decodeIfPresent(Int.self, forKey: .shortBreakMaxMinutes) ?? d.shortBreakMaxMinutes
        workEndSound = try c.decodeIfPresent(String.self, forKey: .workEndSound) ?? d.workEndSound
        breakEndSound = try c.decodeIfPresent(String.self, forKey: .breakEndSound) ?? d.breakEndSound
        planEndSound = try c.decodeIfPresent(String.self, forKey: .planEndSound) ?? d.planEndSound
        lastActivity = try c.decodeIfPresent(String.self, forKey: .lastActivity) ?? ""
        lastCategory = try c.decodeIfPresent(String.self, forKey: .lastCategory) ?? ""
    }
}

/// JSON files under ~/Library/Application Support/Stint. Every save is an atomic
/// whole-file write, so a crash mid-write can never leave a half-written log.
enum Store {
    static let dir: URL = {
        // STINT_DATA_DIR points the app at another folder, so tests never touch real hours.
        let override = ProcessInfo.processInfo.environment["STINT_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = override ?? base.appendingPathComponent("Stint", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    static func load<T: Decodable>(_ name: String, default def: T) -> T {
        guard let data = try? Data(contentsOf: url(name)) else { return def }
        do { return try decoder.decode(T.self, from: data) }
        catch {
            // Keep the unreadable file around rather than silently overwriting it.
            try? FileManager.default.moveItem(at: url(name), to: url(name + ".broken-\(Int(Date().timeIntervalSince1970))"))
            NSLog("Stint: could not read \(name): \(error)")
            return def
        }
    }

    /// The same JSON the files hold, as an object to put in a request.
    static func json<T: Encodable>(_ value: T) -> Any? {
        (try? encoder.encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try decoder.decode(type, from: data) }

    static func save<T: Encodable>(_ value: T, as name: String) {
        do { try encoder.encode(value).write(to: url(name), options: .atomic) }
        catch { NSLog("Stint: could not write \(name): \(error)") }
    }
}

/// Day keys are "yyyy-MM-dd" work days. A work day runs
/// from `boundaryHour` to `boundaryHour`, not midnight to midnight: at 01:30 you are still on
/// the previous day's sheet, which is what late evenings need. Everything day-shaped in the
/// app — today's list, the running total, the review window, the exported hours — goes
/// through here, so moving the boundary moves all of them together.
enum Day {
    /// Mirrors `Config.dayBoundaryHour`; TimerModel keeps it in sync. 0 = calendar midnight.
    static var boundaryHour = 4

    static let formatter: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar.current; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"; return f
    }()

    /// `date` shifted back by the boundary, so its calendar day is the work day it belongs to.
    private static func shifted(_ date: Date) -> Date {
        Calendar.current.date(byAdding: .hour, value: -boundaryHour, to: date) ?? date
    }
    static func key(_ date: Date) -> String { formatter.string(from: shifted(date)) }
    /// The moment the work day containing `date` began (boundaryHour on its calendar date).
    static func start(_ date: Date) -> Date {
        let midnight = Calendar.current.startOfDay(for: shifted(date))
        return Calendar.current.date(byAdding: .hour, value: boundaryHour, to: midnight) ?? midnight
    }
    /// Noon on the work day containing `date` — a stable anchor for day-by-day stepping that
    /// stays inside the day whichever way the clock or DST moves.
    static func anchor(_ date: Date) -> Date {
        let midnight = Calendar.current.startOfDay(for: shifted(date))
        return Calendar.current.date(byAdding: .hour, value: 12, to: midnight) ?? midnight
    }
    /// True in the after-midnight tail, when the work day is yesterday's calendar date.
    static func isAfterMidnight(_ date: Date) -> Bool { key(date) != formatter.string(from: date) }
}

enum Fmt {
    static func hm(_ t: TimeInterval) -> String {
        let m = Int(t / 60); return m < 60 ? "\(m)m" : "\(m / 60)h \(String(format: "%02d", m % 60))m"
    }
    /// "12:34" — minutes and seconds, for a countdown.
    static func mmss(_ t: TimeInterval) -> String {
        let s = max(Int(t.rounded(.up)), 0); return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t); return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
    static func hours(_ h: Double) -> String {
        h == h.rounded() ? String(Int(h)) : String(format: "%.2f", h).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
    }
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let date: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f }()
}
