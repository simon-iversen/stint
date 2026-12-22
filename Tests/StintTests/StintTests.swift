import XCTest
import SwiftUI
@testable import Stint

/// Runs against a temporary data folder (STINT_DATA_DIR), never the real one.
@MainActor
final class StintTests: XCTestCase {
    nonisolated(unsafe) static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stint-tests-\(UUID().uuidString)")
    override class func setUp() { setenv("STINT_DATA_DIR", dir.path, 1) }
    override class func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var model: TimerModel { TimerModel.shared }
    private func at(_ dayOffset: Int, _ h: Int, _ m: Int = 0) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: dayOffset, to: Day.anchor(Date()))!
        return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: day)!
    }
    private func seg(_ s: Date, _ e: Date, _ a: String, _ c: String, _ note: String = "") -> Segment {
        var x = Segment(start: s, activity: a, category: c, comment: note); x.end = e; return x
    }
    /// The model has no "insert" of its own, so swap a throwaway segment for the given ones.
    private func insert(_ segs: [Segment]) {
        model.start(activity: "tmp", category: "tmp")
        let id = model.running!.id
        model.replace(segmentId: id, with: segs)
        XCTAssertFalse(model.isRunning)
    }
    override func setUp() async throws {
        await MainActor.run {
            if model.isRunning { model.stop() }
            for s in model.segments { model.delete(segmentId: s.id) }
            for k in model.reviews.keys { model.resetReview(for: Day.formatter.date(from: k)!.addingTimeInterval(12 * 3600)) }
            model.config = Config()
        }
    }

    func testUsesTemporaryFolder() { XCTAssertEqual(Store.dir.path, Self.dir.path) }

    func testPauseIsNotCounted() {
        var s = seg(at(-1, 9), at(-1, 12), "A", "B")
        s.pauses = [Pause(start: at(-1, 10), end: at(-1, 10, 30))]
        XCTAssertEqual(s.duration(), 2.5 * 3600)
    }

    func testReportGroupsRoundsAndRespectsEdits() {
        insert([seg(at(-2, 9), at(-2, 10, 5), "Design", "Billable", "logo"),
                seg(at(-2, 11), at(-2, 12), "Design", "Billable", "logo"),
                seg(at(-1, 9), at(-1, 10), "Email", "Internal")])
        var rows = model.hours(from: at(-2, 0), to: at(-1, 23))
        XCTAssertEqual(rows.map(\.entry.hours), [2, 1])
        XCTAssertEqual(rows[0].entry.comment, "logo")
        model.saveReview(Review(entries: [Entry(activity: "Email", category: "Internal", hours: 3)]), for: at(-1, 12))
        rows = model.hours(from: at(-1, 12), to: at(-1, 12))
        XCTAssertEqual(rows.map(\.entry.hours), [3])
        XCTAssertTrue(model.rowsDifferFromTracked(on: at(-1, 12)))
    }

    func testMarkAndUnmarkLogged() {
        insert([seg(at(-1, 9), at(-1, 10), "Email", "Internal")])
        model.markLogged(entries: model.review(for: at(-1, 12)).entries, day: at(-1, 12))
        XCTAssertTrue(model.isLogged(at(-1, 12)))
        model.unmarkLogged(at(-1, 12))
        XCTAssertFalse(model.isLogged(at(-1, 12)))
    }

    /// Just looking at a day must not freeze it: later tracking still has to show up.
    func testOpeningReviewDoesNotSaveTheDay() {
        insert([seg(Day.start(Date()), Day.start(Date()).addingTimeInterval(3600), "Email", "Internal")])
        let w = show(ReviewView().environmentObject(model), 720, 560)
        XCTAssertNil(model.reviews[Day.key(Date())])
        w.close()
    }

    func testCSVFollowsRegionAndQuotes() {
        let d = at(0, 12)
        let rows = [HoursRow(day: d, entry: Entry(activity: "Møte; kunde", category: "Billable", hours: 1.25, comment: "said \"hi\""))]
        let k = Day.formatter.string(from: d)
        XCTAssertEqual(Exporter.csv(rows, locale: Locale(identifier: "nb_NO")),
                       "Date;Activity;Category;Hours;Comment\r\n\(k);\"Møte; kunde\";Billable;1,25;\"said \"\"hi\"\"\"\r\n")
        XCTAssertEqual(Exporter.csv(rows, locale: Locale(identifier: "en_US")),
                       "Date,Activity,Category,Hours,Comment\r\n\(k),Møte; kunde,Billable,1.25,\"said \"\"hi\"\"\"\r\n")
    }

    func testRanges() {
        var cal = Calendar(identifier: .gregorian); cal.firstWeekday = 2; cal.timeZone = .current
        let now = cal.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 12))!   // a Tuesday
        func span(_ r: ReportRange) -> String { let b = r.days(now: now, calendar: cal)!; return Day.formatter.string(from: b.0) + " " + Day.formatter.string(from: b.1) }
        XCTAssertEqual(span(.thisWeek), "2026-03-30 2026-04-05")
        XCTAssertEqual(span(.lastWeek), "2026-03-23 2026-03-29")
        XCTAssertEqual(span(.thisMonth), "2026-03-01 2026-03-31")
        XCTAssertEqual(span(.lastMonth), "2026-02-01 2026-02-28")
    }

    func testNameListDropsBlanksAndRepeats() { XCTAssertEqual(NameList.clean([" A ", "", "A", "B"]), ["A", "B"]) }

    func testSyncCode() {
        XCTAssertEqual(Sync.Connection(code: " https://a.example/api/stint#stint_x \n")?.token, "stint_x")
        XCTAssertNotNil(Sync.Connection(code: "http://localhost:8790/api/stint#dev"))
        for bad in ["", "https://a.example/api", "https://a.example/api#", "http://a.example/api#x", "ftp://a.example#x"] {
            XCTAssertNil(Sync.Connection(code: bad), bad)
        }
    }

    /// STINT_SYNC_TEST=<code of an empty test server> runs the Mac side against a real server,
    /// with `other` playing the web page.
    func testSyncAgainstServer() async throws {
        guard let code = ProcessInfo.processInfo.environment["STINT_SYNC_TEST"] else { throw XCTSkip("STINT_SYNC_TEST not set") }
        let c = Sync.Connection(code: code)!, sync = Sync.shared
        @discardableResult func other(_ body: [String: Any]) async throws -> [String: Any] {
            var r = URLRequest(url: c.url); r.httpMethod = "POST"
            r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
            r.httpBody = try JSONSerialization.data(withJSONObject: body.merging(["action": "view"]) { a, _ in a })
            return try JSONSerialization.jsonObject(with: try await URLSession.shared.data(for: r).0) as! [String: Any]
        }
        func settle() async { sync.now(); await sync.finished() }
        func onServer() async throws -> [[String: Any]] { try await other([:])["segments"] as! [[String: Any]] }

        // Existing history and settings go up, in more than one batch.
        model.config.activities = ["Client A", "Client B"]
        insert((0..<450).map { seg(at(-2, 0).addingTimeInterval(Double($0) * 180), at(-2, 0).addingTimeInterval(Double($0) * 180 + 120), "Client A", "Billable") })
        model.saveReview(Review(entries: [Entry(activity: "Client A", category: "Billable", hours: 3)], editedAt: Date()), for: at(-2, 12))
        await sync.connect(c)
        await settle()
        var there = try await onServer()
        XCTAssertEqual(there.count, 450)
        let settings = try await other([:])["config"] as! [String: Any]
        XCTAssertEqual(settings["activities"] as! [String], ["Client A", "Client B"])
        XCTAssertEqual(model.segments.count, 450)

        // Started on the Mac, paused and stopped elsewhere.
        model.start(activity: "Client B", category: "Internal", at: Date().addingTimeInterval(-3600))
        await settle()
        let id = model.running!.id
        try await other(["op": "pause", "expect": id])
        await settle()
        XCTAssertTrue(model.isPaused)
        XCTAssertGreaterThan(model.changedElsewhere, Date().addingTimeInterval(-60))
        // The Mac hasn't heard about the stop when it presses Resume: the stop stands.
        try await other(["op": "stop", "expect": id])
        model.resume()
        await settle()
        XCTAssertFalse(model.isRunning)

        // Started elsewhere, commented and stopped on the Mac.
        try await other(["op": "start", "expect": NSNull(), "activity": "Client A", "category": "Billable",
                         "at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))])
        await settle()
        XCTAssertEqual(model.running?.activity, "Client A")
        XCTAssertEqual(model.config.lastActivity, "Client A")
        model.updateRunning { $0.comment = "æøå" }
        // A change made while a request is under way isn't lost.
        sync.now(); await Task.yield(); model.updateRunning { $0.comment = "æøå 2" }
        await sync.finished(); await settle()
        there = try await onServer()
        XCTAssertEqual(there.last?["comment"] as? String, "æøå 2")
        model.stop(); model.delete(segmentId: model.segments.first!.id)
        await settle()
        there = try await onServer()
        XCTAssertFalse(there.contains { $0["end"] == nil })
        XCTAssertEqual(there.count, model.segments.count)

        // A new Mac gets everything, and its own default settings don't replace the real ones.
        let all = model.segments, days = model.reviews
        sync.disconnect()
        for s in model.segments { model.delete(segmentId: s.id) }
        for k in model.reviews.keys { model.resetReview(for: Day.formatter.date(from: k)!.addingTimeInterval(12 * 3600)) }
        model.config = Config()
        await sync.connect(c); await settle()
        XCTAssertEqual(model.segments, all)
        XCTAssertEqual(model.reviews, days)
        XCTAssertEqual(model.config.activities, ["Client A", "Client B"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: Store.url("sync.json").path)[.posixPermissions] as? Int, 0o600)

        // In step: nothing more to send, and the revision stands still.
        let rev = try await other([:])["rev"] as! Int
        await settle()
        let after = try await other([:])["rev"] as! Int
        XCTAssertEqual(rev, after)
        sync.disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: Store.url("sync.json").path))
    }

    /// STINT_SNAPSHOTS=<folder> writes a picture of every window there.
    func testSnapshots() throws {
        guard let out = ProcessInfo.processInfo.environment["STINT_SNAPSHOTS"] else { throw XCTSkip("STINT_SNAPSHOTS not set") }
        model.config.activities = ["Website redesign", "Client meetings", "Email & admin"]
        model.config.lastActivity = "Website redesign"; model.config.lastCategory = "Billable"
        var segs: [Segment] = []
        for d in [-3, -2, -1] {
            segs.append(seg(at(d, 9), at(d, 11, 30), "Website redesign", "Billable", "front page"))
            segs.append(seg(at(d, 12), at(d, 13), "Client meetings", "Billable"))
            segs.append(seg(at(d, 13), at(d, 14, 15), "Email & admin", "Internal"))
        }
        insert(segs)
        func shot(_ name: String, _ v: some View, _ w: CGFloat, _ h: CGFloat) throws {
            let win = show(v.environmentObject(model), w, h)
            let view = win.contentView!
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
            win.close()
        }
        try shot("menu-idle", MenuView(), 340, 400)
        model.start(activity: "Website redesign", category: "Billable", at: Date().addingTimeInterval(-3000))
        try shot("menu-running", MenuView(), 340, 440)
        try shot("review", ReviewView(), 720, 520)
        try shot("report", ReportView(), 620, 620)
        try shot("settings", SettingsView(), 560, 600)
        try shot("settings-timer", TimerSettings(config: .constant(model.config)), 560, 440)
        try shot("settings-reminders", ReminderSettings(config: .constant(model.config)), 560, 440)
        try shot("settings-sync", SyncSettings(), 560, 300)
        try shot("plan", PlanView(), 700, 420)
    }

    private func show(_ v: some View, _ w: CGFloat, _ h: CGFloat) -> NSWindow {
        let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: w, height: h), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: v.frame(width: w, height: h).background(Color(nsColor: .windowBackgroundColor)))
        win.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        return win
    }
}
