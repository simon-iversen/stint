import SwiftUI
import AppKit

/// The editable form of one segment: a start, an optional end, and a list of events that each
/// begin a new work chunk — a break (pause…resume) or a plain switch of activity/type. Chunks
/// carry their own activity and type, so "the hour after lunch was really emails" is one
/// picker change. Apply turns this back into one or more `Segment`s.
struct Draft: Equatable {
    enum Event: Equatable {
        case pause(start: Date, end: Date?)   // end == nil: paused right now
        case split(at: Date)                  // activity/type changes here, no break
        var time: Date { switch self { case .pause(let s, _): return s; case .split(let t): return t } }
    }
    struct Chunk: Equatable { var activity: String; var category: String }

    var start: Date
    var end: Date?
    var events: [Event]
    /// `chunks[0]` follows `start`; `chunks[i + 1]` follows `events[i]`. Always events.count + 1.
    var chunks: [Chunk]
    var comment: String

    init(_ s: Segment) {
        start = s.start; end = s.end; comment = s.comment
        events = s.pauses.map { .pause(start: $0.start, end: $0.end) }
        chunks = Array(repeating: Chunk(activity: s.activity, category: s.category), count: s.pauses.count + 1)
    }

    /// The segments this timeline describes. Consecutive chunks with the same activity and
    /// type stay one segment with a pause between; a change of either closes the segment.
    func segments(originalId: String, now: Date) -> [Segment] {
        var out: [Segment] = []
        func make(_ from: Date, _ c: Chunk) -> Segment {
            var s = Segment(start: from, activity: c.activity, category: c.category)
            s.comment = chunks[0] == c ? comment : ""   // the note stays with the original work
            return s
        }
        var cur = make(start, chunks[0])
        for (i, ev) in events.enumerated() {
            let next = chunks[i + 1]
            switch ev {
            case .pause(let ps, let pe):
                if next == chunks[i] || pe == nil {
                    cur.pauses.append(Pause(start: ps, end: pe))
                } else {
                    cur.end = ps; out.append(cur); cur = make(pe!, next)
                }
            case .split(let t):
                cur.end = t; out.append(cur); cur = make(t, next)
            }
        }
        cur.end = end
        out.append(cur)
        if !out.isEmpty { out[0].id = originalId }
        return out
    }
}

/// "Adjust times": one segment laid out as a timeline — Started, Paused, Resumed, Switched, …,
/// Ended — with the work chunk or break between each pair and how long it lasted. Every edit
/// is staged in a draft: the chunks recompute live so you see what a change does, a conflict
/// (a resume before its pause, say) is spelled out in red rather than silently fixed, and
/// nothing reaches the record until Apply.
struct AdjustView: View {
    @EnvironmentObject var model: TimerModel
    @Environment(\.dismiss) private var dismiss
    let segmentId: String
    @State private var draft: Draft? = nil
    @State private var original: Draft? = nil
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let d = draft, let o = original { content(d, o) }
            else { Text("This segment no longer exists.").foregroundStyle(.secondary).padding(40) }
        }
        // Width is fixed by design; height follows the timeline but never past the screen — a
        // long day scrolls inside the window instead of pushing Apply off the bottom — and the
        // window can be dragged shorter (see `.windowResizability` on the scene).
        .frame(minWidth: 560, maxWidth: .infinity)
        .onAppear {
            guard draft == nil, let s = model.segments.first(where: { $0.id == segmentId }) else { return }
            draft = Draft(s); original = Draft(s)
        }
    }

    // MARK: timeline model

    /// One editable moment on the timeline.
    private struct Point {
        enum Kind { case started, paused, resumed, switched, ended }
        let kind: Kind
        /// Index into `draft.events`, for everything but Started/Ended.
        let event: Int?
        let get: (Draft) -> Date
        let set: (inout Draft, Date) -> Void

        var label: String {
            switch kind {
            case .started: return "Started"; case .paused: return "Paused"; case .resumed: return "Resumed"
            case .switched: return "Switched"; case .ended: return "Ended"
            }
        }
        var icon: String {
            switch kind {
            case .started, .resumed: return "play.fill"; case .paused: return "pause.fill"
            case .switched: return "arrow.triangle.2.circlepath"; case .ended: return "stop.fill"
            }
        }
        /// The chunk that follows this point (nil after a pause: that's a break).
        var chunkAfter: Int? {
            switch kind { case .started: return 0; case .resumed, .switched: return event! + 1; default: return nil }
        }
    }

    private func points(_ d: Draft) -> [Point] {
        var ps = [Point(kind: .started, event: nil, get: { $0.start }, set: { $0.start = $1 })]
        for i in d.events.indices {
            switch d.events[i] {
            case .pause(_, let end):
                ps.append(Point(kind: .paused, event: i,
                                get: { if case .pause(let s, _) = $0.events[i] { return s }; return $0.start },
                                set: { d, t in if case .pause(_, let e) = d.events[i] { d.events[i] = .pause(start: t, end: e) } }))
                if end != nil {
                    ps.append(Point(kind: .resumed, event: i,
                                    get: { if case .pause(let s, let e) = $0.events[i] { return e ?? s }; return $0.start },
                                    set: { d, t in if case .pause(let s, _) = d.events[i] { d.events[i] = .pause(start: s, end: t) } }))
                }
            case .split:
                ps.append(Point(kind: .switched, event: i,
                                get: { $0.events[i].time },
                                set: { d, t in d.events[i] = .split(at: t) }))
            }
        }
        if d.end != nil {
            ps.append(Point(kind: .ended, event: nil, get: { $0.end ?? $0.start }, set: { $0.end = $1 }))
        }
        return ps
    }

    /// Why point `k` is out of order, or nil if it is fine.
    private func problem(_ d: Draft, _ ps: [Point], _ k: Int) -> String? {
        let t = ps[k].get(d)
        if k > 0 {
            let prev = ps[k - 1]
            if t <= prev.get(d) { return "\(ps[k].label) must be after \(prev.label.lowercased()) at \(Fmt.time.string(from: prev.get(d)))." }
        }
        if t > model.now { return "\(ps[k].label) can't be in the future." }
        return nil
    }
    private func isValid(_ d: Draft) -> Bool {
        let ps = points(d); return ps.indices.allSatisfy { problem(d, ps, $0) == nil }
    }

    /// Worked time per activity × type, in timeline order.
    private func worked(_ d: Draft) -> [(Draft.Chunk, TimeInterval)] {
        var order: [Draft.Chunk] = [], sum: [String: TimeInterval] = [:]
        let ps = points(d)
        for k in ps.indices {
            guard let c = ps[k].chunkAfter else { continue }
            let from = ps[k].get(d), to = k + 1 < ps.count ? ps[k + 1].get(d) : model.now
            let chunk = d.chunks[c], key = chunk.activity + "\u{1F}" + chunk.category
            if sum[key] == nil { order.append(chunk); sum[key] = 0 }
            sum[key]! += max(0, to.timeIntervalSince(from))
        }
        return order.map { ($0, sum[$0.activity + "\u{1F}" + $0.category]!) }
    }

    // MARK: layout

    /// Tallest the timeline may open at: the screen's usable height less what the heading,
    /// the totals, the button row and the title bar take, so the whole window fits on screen.
    private static var timelineHeightCap: CGFloat {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height ?? 800
        return max(300, screen - 300)
    }

    private func content(_ d: Draft, _ o: Draft) -> some View {
        let ps = points(d)
        let valid = isValid(d)
        let byKind = worked(d)
        let total = byKind.reduce(0) { $0 + $1.1 }, was = worked(o).reduce(0) { $0 + $1.1 }
        let isRunning = d.end == nil
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Adjust times").font(.title3.bold())
                    Spacer()
                    Text(Fmt.date.string(from: d.start)).font(.callout).foregroundStyle(.secondary)
                }
                Text("Each work chunk has its own activity and type. Change a time and the chunks update; Split… cuts a chunk in two so part of it can be something else. Nothing is saved until you press Apply.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            // The timeline is the only part that grows with the day, so it alone scrolls; the
            // heading, the totals and the Apply/Cancel row stay put. Without a proposed height
            // a ScrollView hugs its content, so short segments still get a snug window; the cap
            // keeps a long one on screen. Extra height from a manual resize goes to the timeline.
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ps.indices, id: \.self) { k in
                        pointRow(d, ps, k)
                        chunkRow(d, ps, k)
                    }
                }
                .padding(.trailing, 4)   // room for the scroller so it doesn't sit on the buttons
            }
            .frame(minHeight: 140, maxHeight: Self.timelineHeightCap)
            .layoutPriority(1)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Worked").font(.callout)
                    Text(Fmt.hm(total)).font(.title3.bold().monospacedDigit())
                    if abs(total - was) >= 30 {
                        Text("(was \(Fmt.hm(was)), \(total > was ? "+" : "−")\(Fmt.hm(abs(total - was))))")
                            .font(.caption).foregroundStyle(total > was ? .green : .orange)
                    }
                    Spacer()
                }
                if byKind.count > 1 {
                    ForEach(byKind.indices, id: \.self) { i in
                        HStack(spacing: 6) {
                            Text(Fmt.hm(byKind[i].1)).font(.caption.monospacedDigit()).frame(width: 56, alignment: .trailing)
                            Text(byKind[i].0.activity).font(.caption)
                            Text(byKind[i].0.category).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !valid {
                Label("Fix the times marked in red before applying.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete segment…", systemImage: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.red).disabled(isRunning)
                    .help(isRunning ? "Stop the timer first" : "Remove this segment from the day entirely")
                    .confirmationDialog("Delete this segment?", isPresented: $confirmDelete) {
                        Button("Delete \(Fmt.hm(total)) of work", role: .destructive) {
                            model.delete(segmentId: segmentId); dismiss()
                        }
                    } message: { Text("The time is removed from the day. This can't be undone.") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(d); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!valid || d == o)
            }
        }
        .padding(16)
    }

    /// Started / Paused / Resumed / Switched / Ended: picker, "earlier" shortcuts, any conflict.
    private func pointRow(_ d: Draft, _ ps: [Point], _ k: Int) -> some View {
        let p = ps[k], t = p.get(d), issue = problem(d, ps, k)
        let day = Day.start(original?.start ?? d.start)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: p.icon).font(.caption).frame(width: 16)
                    .foregroundStyle(p.kind == .paused ? AnyShapeStyle(.orange) : p.kind == .switched ? AnyShapeStyle(.blue) : AnyShapeStyle(.primary))
                Text(p.label).frame(width: 66, alignment: .leading)
                DatePicker("", selection: Binding(get: { t }, set: { new in draft.map { var x = $0; p.set(&x, new); draft = x } }),
                           in: day...max(day, model.now), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                HStack(spacing: 4) {
                    ForEach([5, 10, 15], id: \.self) { m in
                        Button("−\(m)") { draft.map { var x = $0; p.set(&x, t.addingTimeInterval(-Double(m) * 60)); draft = x } }
                            .buttonStyle(.link).font(.caption)
                    }
                    Text("min").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                if p.kind == .switched, let i = p.event {
                    Button { removeEvent(i) } label: { Label("Undo split", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                        .help("Join this chunk back onto the one before it (keeps the earlier chunk's activity)")
                }
                if issue != nil { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
            }
            if let issue {
                Text(issue).font(.caption).foregroundStyle(.red).padding(.leading, 24)
            }
        }
        .padding(.vertical, 4)
    }

    /// The stretch after point `k`: a work chunk (with its own activity/type and a Split…
    /// action) or a break. The last stretch of a running segment is open-ended.
    @ViewBuilder
    private func chunkRow(_ d: Draft, _ ps: [Point], _ k: Int) -> some View {
        let p = ps[k]
        let isLast = k == ps.count - 1
        let from = p.get(d)
        let to = isLast ? model.now : ps[k + 1].get(d)
        let len = max(0, to.timeIntervalSince(from))
        if let c = p.chunkAfter {
            HStack(spacing: 8) {
                Rectangle().fill(Color.green.opacity(0.7)).frame(width: 3, height: 26).padding(.horizontal, 6.5)
                Text(isLast ? "Working — \(Fmt.hm(len)) so far" : "Worked \(Fmt.hm(len))")
                    .font(.caption.weight(.medium)).foregroundStyle(.green).frame(width: 130, alignment: .leading)
                Picker("", selection: Binding(get: { d.chunks[c].activity }, set: { a in draft?.chunks[c].activity = a })) {
                    ForEach(model.config.activities, id: \.self) { Text($0).tag($0) }
                    if !model.config.activities.contains(d.chunks[c].activity) { Text(d.chunks[c].activity).tag(d.chunks[c].activity) }
                }.labelsHidden().controlSize(.small).frame(width: 150)
                Picker("", selection: Binding(get: { d.chunks[c].category }, set: { t in draft?.chunks[c].category = t })) {
                    ForEach(model.config.categories, id: \.self) { Text($0).tag($0) }
                    if !model.config.categories.contains(d.chunks[c].category) { Text(d.chunks[c].category).tag(d.chunks[c].category) }
                }.labelsHidden().controlSize(.small).frame(width: 120)
                Spacer()
                Button("Split…") { split(chunk: c, from: from, to: to) }
                    .buttonStyle(.borderless).font(.caption).disabled(len < 120)
                    .help("Cut this chunk in two at its midpoint, then move the cut and pick what the second part was")
            }
        } else if p.kind == .paused, let i = p.event {
            HStack(spacing: 8) {
                Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 3, height: 26).padding(.horizontal, 6.5)
                Text(isLast ? "On a break — \(Fmt.hm(len)) so far" : "Break \(Fmt.hm(len))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                // A real button with the effect in its label, so it reads as an action you
                // can take, not as a description of the break.
                Button { removeEvent(i) } label: {
                    Label("Remove break (+\(Fmt.hm(len)) work)", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Delete this break: the \(Fmt.hm(len)) become work time. Takes effect on Apply.")
            }
        }
    }

    // MARK: draft edits

    /// Cut chunk `c` at its midpoint (to the nearest 5 min); the new second half starts out
    /// as the same activity/type, ready to be changed.
    private func split(chunk c: Int, from: Date, to: Date) {
        guard var d = draft else { return }
        let mid = from.addingTimeInterval(to.timeIntervalSince(from) / 2)
        let rounded = Date(timeIntervalSinceReferenceDate: (mid.timeIntervalSinceReferenceDate / 300).rounded() * 300)
        let at = rounded > from && rounded < to ? rounded : mid
        d.events.insert(.split(at: at), at: c)          // event c begins chunk c + 1
        d.chunks.insert(d.chunks[c], at: c + 1)
        draft = d
    }

    /// Remove a break or a split. The chunk after it merges into the one before. If the two
    /// chunks differ and it was a break, the activity change is kept as a switch at the same
    /// time, so removing a break never silently relabels work.
    private func removeEvent(_ i: Int) {
        guard var d = draft, i < d.events.count else { return }
        let before = d.chunks[i], after = d.chunks[i + 1]
        if case .pause(let s, let e) = d.events[i], e != nil, before != after {
            d.events[i] = .split(at: s)
        } else {
            d.events.remove(at: i); d.chunks.remove(at: i + 1)
        }
        draft = d
    }

    // MARK: apply

    private func apply(_ d: Draft) {
        model.replace(segmentId: segmentId, with: d.segments(originalId: segmentId, now: model.now))
    }
}
