import Foundation

/// Optional: keeps this Mac in step with a Stint server, so the timer can also be started and
/// stopped from a web page and carries on when the Mac is closed. Without a code nothing here runs.
///
/// Every change still happens locally first and is then sent, so the menu is instant and works
/// offline. `shadow` is what the server had when we last heard from it: whatever differs from it
/// is a change to send, together with the revision it was made on. If the server has a newer
/// revision of that item, the server's version wins and comes back in the answer.
@MainActor
final class Sync: ObservableObject {
    static let shared = Sync()

    enum Status: Equatable { case off, ok(Date), offline, problem(String) }
    @Published private(set) var status: Status = .off

    struct Connection: Codable, Equatable {
        var url: URL
        var token: String

        /// The code from the web page: https://server/path#token. Plain http only on this Mac.
        init?(code: String) {
            let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "#", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty, let u = URL(string: parts[0]), let host = u.host,
                  u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else { return nil }
            url = u; token = parts[1]
        }
    }
    struct Known<T: Codable & Equatable>: Codable, Equatable { var rev: Int; var value: T }
    /// What the server had when we last heard from it.
    struct Shadow: Codable, Equatable {
        var rev = 0
        var segments: [String: Known<Segment>] = [:]
        var reviews: [String: Known<Review>] = [:]
        var config: Known<Config>? = nil
    }
    private struct Saved: Codable { var connection: Connection; var shadow: Shadow }

    private(set) var connection: Connection?
    private var shadow = Shadow()
    private var hasRead = false
    private var inFlight: Task<Void, Never>?
    private var again = false
    private var pushSoon: Task<Void, Never>?
    private var poller: Timer?
    private static let file = "sync.json"
    private static let pollSeconds: TimeInterval = 15
    private static let batch = 200   // the server's limit per request

    var isOn: Bool { connection != nil }
    var host: String { connection?.url.host ?? "" }

    func start() {
        if let s = Store.load(Self.file, default: Saved?.none) { connection = s.connection; shadow = s.shadow; run() }
    }

    private func run() {
        poller?.invalidate()
        poller = Timer(timeInterval: Self.pollSeconds, repeats: true) { [weak self] _ in Task { @MainActor in self?.now() } }
        RunLoop.main.add(poller!, forMode: .common)
        now()
    }

    func connect(_ c: Connection) async {
        connection = c; shadow = Shadow(); hasRead = false; persist()
        run()
        await finished()
    }

    /// Back to a timer that lives only on this Mac. Nothing is deleted, here or on the server.
    func disconnect() {
        poller?.invalidate(); poller = nil; pushSoon?.cancel()
        connection = nil; shadow = Shadow(); status = .off
        try? FileManager.default.removeItem(at: Store.url(Self.file))
    }

    /// Something changed here. Waits a moment, so typing a comment isn't a request per letter.
    func changed() {
        guard isOn else { return }
        pushSoon?.cancel()
        pushSoon = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { self?.now() }
        }
    }

    /// Sync now; if one is under way, another follows it.
    func now() {
        guard isOn else { return }
        if inFlight != nil { again = true; return }
        inFlight = Task {
            repeat { again = false; await exchange() } while again && isOn && !isOffline
            inFlight = nil
        }
    }
    private var isOffline: Bool { if case .ok = status { return false }; return true }

    func finished() async { while let t = inFlight { await t.value } }

    /// Catch up before deciding something that depends on what other devices did, but don't wait
    /// long: right after waking, a Mac often has no network yet.
    func catchUp(atMost seconds: TimeInterval) async {
        guard isOn else { return }
        let deadline = Date().addingTimeInterval(seconds), began = Date()
        while Date() < deadline {
            now()
            try? await Task.sleep(nanoseconds: 500_000_000)
            if case .ok(let t) = status, t >= began { return }
        }
    }

    // MARK: one exchange

    private struct Change { let kind: String, id: String, base: Int, data: Any? }
    private struct Answer: Decodable { var rev: Int; var unchanged: Bool?; var items: [Item]? }
    private struct Item: Decodable {
        let kind: String, id: String, rev: Int, deleted: Bool
        var segment: Segment?, review: Review?, config: Config?
        enum Keys: String, CodingKey { case kind, id, rev, deleted, data }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            kind = try c.decode(String.self, forKey: .kind); id = try c.decode(String.self, forKey: .id)
            rev = try c.decode(Int.self, forKey: .rev); deleted = try c.decode(Bool.self, forKey: .deleted)
            guard !deleted else { return }
            switch kind {
            case "segment": segment = try c.decode(Segment.self, forKey: .data)
            case "review": review = try c.decode(Review.self, forKey: .data)
            case "config": config = try c.decode(Config.self, forKey: .data)
            default: break
            }
        }
    }
    private struct Failure: Error { let message: String }

    /// The last picked activity follows the timer itself, so it isn't a setting to send.
    private static func shared(_ c: Config) -> Config { var x = c; x.lastActivity = ""; x.lastCategory = ""; return x }

    private func changes(_ m: TimerModel) -> [Change] {
        var out: [Change] = []
        let config = Self.shared(m.config)
        if config != shadow.config?.value { out.append(Change(kind: "config", id: "main", base: shadow.config?.rev ?? 0, data: Store.json(config))) }
        for s in m.segments where s != shadow.segments[s.id]?.value {
            out.append(Change(kind: "segment", id: s.id, base: shadow.segments[s.id]?.rev ?? 0, data: Store.json(s)))
        }
        let ids = Set(m.segments.map(\.id))
        for (id, k) in shadow.segments where !ids.contains(id) { out.append(Change(kind: "segment", id: id, base: k.rev, data: nil)) }
        for (day, r) in m.reviews where r != shadow.reviews[day]?.value {
            out.append(Change(kind: "review", id: day, base: shadow.reviews[day]?.rev ?? 0, data: Store.json(r)))
        }
        for (day, k) in shadow.reviews where m.reviews[day] == nil { out.append(Change(kind: "review", id: day, base: k.rev, data: nil)) }
        return out
    }

    private func exchange() async {
        guard let c = connection else { return }
        let m = TimerModel.shared
        let sent = Snapshot(m), pending = changes(m)
        // A new connection reads first: what the server already has wins over this Mac's copy.
        let part = shadow.rev == 0 && shadow.config == nil && !hasRead ? [] : Array(pending.prefix(Self.batch))
        do {
            let a = try await post(c, ["action": "sync", "since": shadow.rev, "changes": part.map {
                ["kind": $0.kind, "id": $0.id, "base": $0.base, "data": $0.data ?? NSNull()] as [String: Any]
            }])
            guard connection == c else { return }   // disconnected meanwhile
            hasRead = true
            if a.unchanged != true { take(a, sent: sent, into: m) }
            status = .ok(Date())
            if pending.count > part.count { again = true }
        } catch let f as Failure {
            if connection == c { status = .problem(f.message) }
        } catch is DecodingError {
            if connection == c { status = .problem("The server sent something this version of Stint can't read.") }
        } catch {
            if connection == c { status = .offline }
        }
    }

    private struct Snapshot {
        let segments: [String: Segment], reviews: [String: Review], config: Config
        @MainActor init(_ m: TimerModel) {
            segments = Dictionary(m.segments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            reviews = m.reviews; config = m.config
        }
    }

    /// Put the server's items in place, except where this Mac changed the same item while the
    /// request was under way: that change stays and goes out next.
    private func take(_ a: Answer, sent: Snapshot, into m: TimerModel) {
        var segments = Dictionary(m.segments.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        var reviews = m.reviews, config = m.config
        for i in a.items ?? [] {
            switch i.kind {
            case "segment":
                shadow.segments[i.id] = i.segment.map { Known(rev: i.rev, value: $0) }
                if segments[i.id] == sent.segments[i.id] { segments[i.id] = i.segment } else { again = true }
            case "review":
                shadow.reviews[i.id] = i.review.map { Known(rev: i.rev, value: $0) }
                if reviews[i.id] == sent.reviews[i.id] { reviews[i.id] = i.review } else { again = true }
            case "config":
                guard let c = i.config else { continue }
                shadow.config = Known(rev: i.rev, value: Self.shared(c))
                if Self.shared(config) == Self.shared(sent.config) {
                    let a = config.lastActivity, k = config.lastCategory
                    config = c; config.lastActivity = a; config.lastCategory = k
                } else { again = true }
            default: break
            }
        }
        shadow.rev = a.rev
        m.takeFromServer(segments: segments.values.sorted { $0.start < $1.start }, reviews: reviews, config: config)
        persist()
    }

    private func persist() {
        guard let c = connection else { return }
        Store.save(Saved(connection: c, shadow: shadow), as: Self.file)
        // The token opens the timer: readable by this user only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Store.url(Self.file).path)
    }

    private func post(_ c: Connection, _ body: [String: Any]) async throws -> Answer {
        var r = URLRequest(url: c.url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 { return try Store.decode(Answer.self, from: data) }
        let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        throw Failure(message: code == 401 ? "The code no longer works. Make a new one on the web page." : said ?? "The server answered with error \(code).")
    }
}
