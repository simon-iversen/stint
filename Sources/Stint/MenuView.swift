import SwiftUI
import AppKit
import ServiceManagement
import ApplicationServices

/// The menu bar popover: what's running, switch activity/type, start/stop, today's segments.
struct MenuView: View {
    @EnvironmentObject var model: TimerModel
    @ObservedObject private var plan = PlanRunner.shared
    @ObservedObject private var sync = Sync.shared
    @Environment(\.openWindow) private var openWindow
    @State private var activity = ""
    @State private var category = ""
    @State private var comment = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            syncProblem
            pickers
            startStop
            forgotRow
            planRow
            Divider()
            today
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { syncFromModel(); Sync.shared.now() }
        .onChange(of: model.running?.id) { _ in syncFromModel() }
        .onChange(of: model.config.activities) { _ in syncFromModel() }
        .onChange(of: model.config.categories) { _ in syncFromModel() }
    }

    // MARK: header

    @ViewBuilder private var header: some View {
        if let r = model.running {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.isPaused ? "Paused" : "Working on").font(.caption)
                    .foregroundStyle(r.isPaused ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                HStack(alignment: .firstTextBaseline) {
                    Text(r.activity).font(.headline)
                    Text(r.category).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15)).clipShape(Capsule())
                    Spacer()
                    Text(Fmt.clock(r.duration(now: model.now))).font(.system(.title2, design: .rounded).monospacedDigit())
                        .foregroundStyle(r.isPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                }
                HStack(spacing: 4) {
                    if let p = r.pauses.last, r.isPaused {
                        Text("since \(Fmt.time.string(from: r.start)) · paused at \(Fmt.time.string(from: p.start))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("since \(Fmt.time.string(from: r.start))").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("adjust…") { adjust(r) }.buttonStyle(.link).font(.caption)
                        .help("Fix the start, pause and resume times in a window — nothing changes until you Apply")
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                if let nudge = model.startNudge {
                    Label("Working in \(nudge)?", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                }
                Text("Not tracking").font(.headline)
                Text("\(Fmt.hm(model.trackedToday)) tracked today").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Only when something is wrong: a menu that says "in sync" all day is noise.
    @ViewBuilder private var syncProblem: some View {
        switch sync.status {
        case .off, .ok: EmptyView()
        case .offline:
            Label("Can't reach \(sync.host). Changes are sent when you're back online.", systemImage: "wifi.slash")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .problem(let why):
            Label("Not syncing: \(why)", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: pickers

    private var pickers: some View {
        VStack(spacing: 6) {
            Picker("Activity", selection: $activity) {
                ForEach(model.config.activities, id: \.self) { Text($0).tag($0) }
                if !activity.isEmpty && !model.config.activities.contains(activity) { Text(activity).tag(activity) }
            }
            .onChange(of: activity) { new in if model.isRunning { model.switchTo(activity: new) } }
            Picker("Category", selection: $category) {
                ForEach(model.config.categories, id: \.self) { Text($0).tag($0) }
                if !category.isEmpty && !model.config.categories.contains(category) { Text(category).tag(category) }
            }
            .onChange(of: category) { new in if model.isRunning { model.switchTo(category: new) } }
            TextField(model.isRunning ? "What are you doing? (goes into the comment)" : "Comment (optional)", text: $comment)
                .textFieldStyle(.roundedBorder)
                .onChange(of: comment) { new in if model.isRunning { model.updateRunning { $0.comment = new } } }
        }
    }

    private var startStop: some View {
        HStack(spacing: 8) {
            if model.isRunning {
                Button {
                    if model.isPaused { model.resume() } else { model.pause() }
                } label: {
                    Label(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(model.isPaused ? .accentColor : .orange)
                Button {
                    model.stop(); comment = ""
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    model.start(activity: activity, category: category, comment: comment)
                } label: {
                    Label("Start", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(activity.isEmpty || category.isEmpty)
            }
        }
    }

    /// The one-line fix for the mistake a manual timer invites: you notice a few minutes late.
    /// Starts, pauses or resumes as of N minutes ago; the header's "adjust" handles the rest.
    private var forgotRow: some View {
        HStack(spacing: 6) {
            let (label, verb): (String, (Int) -> Void) = {
                if !model.isRunning {
                    return ("Forgot to start?", { m in model.start(activity: activity, category: category, comment: comment, at: Date().addingTimeInterval(-Double(m) * 60)) })
                } else if model.isPaused {
                    return ("Forgot to resume?", { m in model.resume(at: Date().addingTimeInterval(-Double(m) * 60)) })
                } else {
                    return ("Forgot to pause?", { m in model.pause(at: Date().addingTimeInterval(-Double(m) * 60)) })
                }
            }()
            Text(label).font(.caption).foregroundStyle(.secondary)
            ForEach([5, 10, 15], id: \.self) { m in
                Button("\(m)") { verb(m) }.buttonStyle(.link).font(.caption)
            }
            Text("min ago").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .disabled(!model.isRunning && (activity.isEmpty || category.isEmpty))
    }

    // MARK: plan / pomodoro

    /// Idle: start a pomodoro loop on the picked activity, or open the day planner.
    /// Running a plan: the current block, what's left of it, what comes next, and the escape
    /// hatches — skip, add five minutes, end the plan.
    @ViewBuilder private var planRow: some View {
        if plan.isRunning, let b = plan.current {
            planCard(b)
        } else {
            HStack(spacing: 8) {
                Menu {
                    ForEach([(25, 5), (30, 5), (50, 10)], id: \.0) { w, r in
                        Button("\(w) min work / \(r) min break") { plan.startPomodoro(work: w, rest: r, activity: activity, category: category) }
                    }
                } label: {
                    Label("Pomodoro \(model.config.pomodoroWorkMinutes)/\(model.config.pomodoroBreakMinutes)", systemImage: "timer")
                } primaryAction: {
                    plan.startPomodoro(activity: activity, category: category)
                }
                .fixedSize()
                .disabled(activity.isEmpty || category.isEmpty)
                .help("Work \(model.config.pomodoroWorkMinutes) min, break \(model.config.pomodoroBreakMinutes) min, repeat; every \(model.config.pomodoroLongBreakEvery)th break is \(model.config.pomodoroLongBreakMinutes) min. Sound at each switch. Stop ends it.")
                Button {
                    openWindow(id: "plan"); NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label(plan.blocks.isEmpty ? "Plan the day…" : "Plan the day (\(plan.blocks.count) blocks)…", systemImage: "list.bullet.rectangle")
                }
                .fixedSize()
                .help("Lay out work and break blocks, see when the day ends, start it and let the timer follow the plan")
                Spacer(minLength: 0)
            }
            .controlSize(.small)
        }
    }

    private func planCard(_ b: Block) -> some View {
        let n = (plan.index ?? 0) + 1, total = plan.blocks.count
        let progress = 1 - min(max(plan.remaining / b.duration, 0), 1)
        let tint: Color = b.isBreak ? .green : .accentColor
        let s = plan.summary(now: model.now)
        let next = plan.blocks.indices.contains(n) ? plan.blocks[n] : (plan.loop ? plan.blocks.first : nil)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: b.isBreak ? "cup.and.saucer.fill" : "timer").foregroundStyle(tint)
                if b.isBreak {
                    Text(plan.timerPausedByPlan ? "Break · timer paused" : "Break · still on the clock").font(.callout.bold())
                } else {
                    Text("Focus · block \(n) of \(total)").font(.callout.bold())
                }
                Spacer()
                Text(Fmt.mmss(plan.remaining)).font(.system(.callout, design: .rounded).monospacedDigit().bold()).foregroundStyle(tint)
            }
            ProgressView(value: progress).tint(tint)
            HStack(spacing: 4) {
                if let nx = next {
                    let who = nx.isBreak ? "break \(nx.minutes)m" : "\(nx.activity ?? model.running?.activity ?? "work") \(nx.minutes)m"
                    Text("Next: \(who)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("Last block").font(.caption).foregroundStyle(.secondary)
                }
                if let end = s.endsAt {
                    Text("· \(plan.loop ? "cycle" : "plan") ends \(Fmt.time.string(from: end))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Button("Skip") { plan.skip() }.help("Jump to the next block now")
                Button("+5 min") { plan.extend(minutes: 5) }
                Button("Plan…") { openWindow(id: "plan"); NSApp.activate(ignoringOtherApps: true) }
                Spacer()
                Button("End plan") { plan.end() }.help("Stop following the plan; the timer keeps its current state")
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.10)))
    }

    // MARK: today

    private var today: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(Day.isAfterMidnight(model.now) ? "Still \(Fmt.date.string(from: Day.anchor(model.now)))" : "Today")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(Fmt.hm(model.trackedToday)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if model.isLogged(model.now) { Text("· logged ✓").font(.caption).foregroundStyle(.green) }
            }
            let segs = model.segments(on: model.now)
            if segs.isEmpty {
                Text("Nothing tracked yet.").font(.caption).foregroundStyle(.tertiary)
            } else {
                ForEach(segs.suffix(6)) { s in
                    Button { adjust(s) } label: {
                        HStack(spacing: 6) {
                            Text("\(Fmt.time.string(from: s.start))–\(s.end.map { Fmt.time.string(from: $0) } ?? "now")")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                            Text(s.activity).font(.caption).lineLimit(1)
                            Text(s.category).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text(Fmt.hm(s.duration(now: model.now))).font(.caption.monospacedDigit())
                            Image(systemName: "pencil").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Adjust this segment's times, activity or type")
                }
                if segs.count > 6 { Text("… and \(segs.count - 6) more — all of them under Review & log").font(.caption2).foregroundStyle(.tertiary) }
            }
        }
    }

    // MARK: footer

    private var footer: some View {
        HStack {
            Button("Review & log…") {
                openWindow(id: "review")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Hours report…") {
                openWindow(id: "report")
                NSApp.activate(ignoringOtherApps: true)
            }
            Spacer()
            Menu {
                Button("Settings…") { openWindow(id: "settings"); NSApp.activate(ignoringOtherApps: true) }
                Button("Show data folder") { NSWorkspace.shared.activateFileViewerSelecting([Store.url("segments.json")]) }
                Divider()
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { NSLog("Stint: launch at login: \(error)"); launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
                Divider()
                Button("Quit Stint") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private func adjust(_ s: Segment) {
        openWindow(id: "adjust", value: s.id)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncFromModel() {
        if let r = model.running {
            activity = r.activity; category = r.category; comment = r.comment
        } else {
            let acts = model.config.activities, types = model.config.categories
            activity = acts.contains(model.config.lastActivity) ? model.config.lastActivity : (acts.first ?? "")
            category = types.contains(model.config.lastCategory) ? model.config.lastCategory : (types.first ?? "")
        }
    }
}
