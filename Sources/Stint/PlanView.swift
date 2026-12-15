import SwiftUI

/// Plan the day: an ordered list of work and break blocks, each on the clock, with the day's
/// end time and totals updating as you edit. Start it and the runner takes it from there.
struct PlanView: View {
    @EnvironmentObject var model: TimerModel
    @ObservedObject private var plan = PlanRunner.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            list
            addRow
            Divider()
            summary
            bottomRow
        }
        .padding(14)
        .frame(minWidth: 720, minHeight: 460)
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(plan.isRunning ? "Plan in progress" : "Plan the day").font(.title3.bold())
            Spacer()
            if plan.isRunning, let b = plan.current {
                Text("\(b.isBreak ? "Break" : "Work") · \(Fmt.mmss(plan.remaining)) left")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text("Times assume you start now (\(Fmt.time.string(from: model.now)))")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: rows

    private var list: some View {
        let scheduled = plan.schedule(now: model.now)
        return List {
            if scheduled.isEmpty {
                Text("No blocks yet. Add a few below, or pick one of the presets.")
                    .foregroundStyle(.tertiary).padding(.vertical, 8)
            }
            ForEach(Array(scheduled.enumerated()), id: \.element.id) { n, s in
                row(n: n, s)
            }
            .onMove { plan.move(from: $0, to: $1) }
            .onDelete { plan.remove(at: $0) }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .frame(minHeight: 200)
    }

    @ViewBuilder private func row(n: Int, _ s: Scheduled) -> some View {
        if let b = plan.binding(for: s.block.id) {
            HStack(spacing: 8) {
                Text("\(n + 1)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 18, alignment: .trailing)
                Picker("", selection: b.isBreak) {
                    Text("Work").tag(false)
                    Text("Break").tag(true)
                }
                .labelsHidden().frame(width: 84).disabled(s.isCurrent)
                TextField("", value: b.minutes, format: .number)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 46)
                Stepper("", value: b.minutes, in: 1...480, step: 5).labelsHidden()
                Text("min").foregroundStyle(.secondary)
                if s.block.isBreak {
                    Text(plan.pausesTimer(s.block) ? "timer pauses" : "stays on the clock")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Short breaks can stay on the clock: Settings → Timer")
                } else {
                    Picker("", selection: b.activity) {
                        Text("keep current").tag(String?.none)
                        ForEach(model.config.activities, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden().frame(width: 160)
                    Picker("", selection: b.category) {
                        Text("keep current").tag(String?.none)
                        ForEach(model.config.categories, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden().frame(width: 140)
                }
                Spacer()
                Group {
                    if s.done { Text("done") }
                    else { Text("\(Fmt.time.string(from: s.start))–\(Fmt.time.string(from: s.end))") }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(s.isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 96, alignment: .trailing)
                Button { plan.remove(id: s.block.id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                    .disabled(s.done || s.isCurrent)
            }
            .padding(.vertical, 2)
            .disabled(s.done)
            .opacity(s.done ? 0.45 : 1)
            .listRowBackground(s.isCurrent ? Color.accentColor.opacity(0.12) : nil)
        }
    }

    // MARK: add

    private var addRow: some View {
        HStack(spacing: 8) {
            Button("+ Work 30") { plan.blocks.append(.work(30, defaultActivity, defaultType)) }
            Button("+ Break 5") { plan.blocks.append(.rest(5)) }
            Button("+ Lunch 30") { plan.blocks.append(.rest(30)) }
            Menu("+ Pomodoros…") {
                ForEach([(25, 5), (30, 5), (50, 10)], id: \.0) { w, r in
                    Button("\(w) / \(r) × \(model.config.pomodoroLongBreakEvery), long break \(max(model.config.pomodoroLongBreakMinutes, r))") {
                        plan.blocks += Block.pomodoro(work: w, rest: r, longRest: max(model.config.pomodoroLongBreakMinutes, r),
                                                      every: model.config.pomodoroLongBreakEvery)
                    }
                }
            }
            .fixedSize()
            Spacer()
            Text("Drag rows to reorder").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private var defaultActivity: String? {
        let a = model.running?.activity ?? model.config.lastActivity
        return model.config.activities.contains(a) ? a : model.config.activities.first
    }
    private var defaultType: String? {
        let p = model.running?.category ?? model.config.lastCategory
        return model.config.categories.contains(p) ? p : model.config.categories.first
    }

    // MARK: summary

    private var summary: some View {
        let s = plan.summary(now: model.now)
        return VStack(alignment: .leading, spacing: 4) {
            if let end = s.endsAt {
                HStack(spacing: 0) {
                    Text("Ends ").foregroundStyle(.secondary)
                    Text(Fmt.time.string(from: end)).bold()
                    Text(" · \(Fmt.hm(s.work)) work · \(Fmt.hm(s.breaks)) breaks").foregroundStyle(.secondary)
                    Text(" · today would total ").foregroundStyle(.secondary)
                    Text(Fmt.hm(model.trackedToday + s.onClock)).bold()
                    if plan.loop { Text(" · then repeats").foregroundStyle(.secondary) }
                }
                .font(.callout.monospacedDigit())
                if !s.perKey.isEmpty {
                    Text(s.perKey.map { "\($0.0) \(Fmt.hm($0.1))" }.joined(separator: "  ·  "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } else {
                Text("Nothing planned.").font(.callout).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: bottom

    private var bottomRow: some View {
        HStack {
            Toggle("Repeat when done", isOn: $plan.loop)
                .help("Start over from block 1 instead of stopping the timer — pomodoro style")
            Spacer()
            if plan.isRunning {
                Button("Skip block") { plan.skip() }
                Button("End plan", role: .destructive) { plan.end() }
            } else {
                Button("Clear") { plan.clear() }.disabled(plan.blocks.isEmpty)
                Button("Start plan") {
                    plan.start(activity: defaultActivity, category: defaultType)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!plan.blocks.contains { !$0.isBreak })
                .help(model.isRunning ? "Takes over the running timer" : "Starts the timer on the first work block")
            }
        }
    }
}
