import SwiftUI
import AppKit

/// Review a day: entries are the grouped, rounded version of the day's segments; every field
/// is editable and rows can be added or removed. Copy them into whatever timesheet you use,
/// then mark the day as logged.
struct ReviewView: View {
    @EnvironmentObject var model: TimerModel
    @State private var day = Day.anchor(Date())
    @State private var review = Review(entries: [])
    @State private var loadedKey = ""
    @State private var lastSaved: [Entry] = []
    @State private var copied = false
    @State private var showSegments = false
    @Environment(\.openWindow) private var openWindow

    private var dayKey: String { Day.key(day) }
    private var isToday: Bool { dayKey == Day.key(Date()) }
    private var dayTitle: String {
        let d = Fmt.date.string(from: day)
        guard isToday else { return d }
        // Past midnight the work day is still yesterday's date — say so rather than "Today".
        return Day.isAfterMidnight(Date()) ? "Still \(d)" : "Today, \(d)"
    }
    private var total: Double { review.entries.reduce(0) { $0 + $1.hours } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            dayBar
            entriesTable
            Divider()
            segmentsSection
            Spacer(minLength: 0)
            actions
        }
        .padding(16)
        .frame(minWidth: 680, minHeight: 480)
        .onAppear { load() }
        .onChange(of: day) { _ in load() }
        .onChange(of: model.segments) { _ in if model.reviews[dayKey] == nil { load(force: true) } }
    }

    private func load(force: Bool = false) {
        guard force || loadedKey != dayKey else { return }
        review = model.review(for: day); loadedKey = dayKey
        lastSaved = review.entries; copied = false
    }
    private func persist() {
        // Filling the table also counts as a change to SwiftUI. Only a real edit is saved:
        // a saved day stops following the timer.
        guard review.entries != lastSaved else { return }
        lastSaved = review.entries; copied = false
        review.editedAt = Date()
        model.saveReview(review, for: day)
    }
    private func shift(_ n: Int) { day = Calendar.current.date(byAdding: .day, value: n, to: day) ?? day }

    // MARK: day bar

    private var dayBar: some View {
        HStack {
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }
            Button { shift(1) } label: { Image(systemName: "chevron.right") }.disabled(isToday)
            Text(dayTitle).font(.title3.bold())
            if let logged = model.reviews[dayKey]?.loggedAt {
                Text("logged \(Fmt.time.string(from: logged))").font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.green.opacity(0.15)).clipShape(Capsule())
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text("tracked \(Fmt.hm(model.tracked(on: day)))").font(.caption).foregroundStyle(.secondary)
                Text("\(Fmt.hours(total)) h to log").font(.caption.bold().monospacedDigit())
            }
        }
    }

    // MARK: entries

    private var entriesTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Activity").frame(width: 190, alignment: .leading)
                Text("Category").frame(width: 150, alignment: .leading)
                Text("Hours").frame(width: 80, alignment: .leading)
                Text("Comment")
                Spacer()
            }.font(.caption).foregroundStyle(.secondary)
            if review.entries.isEmpty {
                Text("No entries for this day. Add a row, or track something first.").font(.callout).foregroundStyle(.tertiary).padding(.vertical, 8)
            }
            ForEach($review.entries) { $e in
                HStack(spacing: 8) {
                    Picker("", selection: $e.activity) {
                        ForEach(model.config.activities, id: \.self) { Text($0).tag($0) }
                        if !model.config.activities.contains(e.activity) { Text(e.activity).tag(e.activity) }
                    }.labelsHidden().frame(width: 190)
                    Picker("", selection: $e.category) {
                        ForEach(model.config.categories, id: \.self) { Text($0).tag($0) }
                        if !model.config.categories.contains(e.category) { Text(e.category).tag(e.category) }
                    }.labelsHidden().frame(width: 150)
                    HStack(spacing: 2) {
                        TextField("h", value: $e.hours, format: .number.precision(.fractionLength(0...2)))
                            .textFieldStyle(.roundedBorder).frame(width: 52).multilineTextAlignment(.trailing)
                        Stepper("", value: $e.hours, in: 0...24, step: model.config.roundToHours).labelsHidden()
                    }.frame(width: 80, alignment: .leading)
                    TextField("optional", text: $e.comment).textFieldStyle(.roundedBorder)
                    Button { review.entries.removeAll { $0.id == e.id }; persist() } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove row")
                }
            }
            .onChange(of: review.entries) { _ in persist() }
            HStack {
                Button {
                    review.entries.append(Entry(activity: model.config.activities.first ?? "", category: model.config.categories.first ?? "", hours: model.config.roundToHours))
                    persist()
                } label: { Label("Add row", systemImage: "plus") }
                Button("Reset from timer") { model.resetReview(for: day); load(force: true) }
                    .disabled(model.reviews[dayKey] == nil)
                if model.rowsDifferFromTracked(on: day) {
                    Label("These rows are edited and no longer match the tracked time.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
            }.font(.callout)
        }
    }

    // MARK: raw segments

    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { showSegments.toggle() } label: {
                Label("Tracked segments (\(model.segments(on: day).count))", systemImage: showSegments ? "chevron.down" : "chevron.right")
            }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            if showSegments {
                let segs = model.segments(on: day)
                if segs.isEmpty { Text("None.").font(.caption).foregroundStyle(.tertiary) }
                ForEach(segs) { s in
                    HStack(spacing: 8) {
                        Text("\(Fmt.time.string(from: s.start))–\(s.end.map { Fmt.time.string(from: $0) } ?? "now")")
                            .font(.caption.monospacedDigit()).frame(width: 90, alignment: .leading)
                        Text(s.activity).font(.caption)
                        Text(s.category).font(.caption2).foregroundStyle(.secondary)
                        if !s.comment.isEmpty { Text("— \(s.comment)").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Text(Fmt.hm(s.duration(now: model.now))).font(.caption.monospacedDigit())
                        Button { openWindow(id: "adjust", value: s.id) } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Adjust times, activity or type")
                        Button { model.delete(segmentId: s.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(s.isRunning).help("Delete segment")
                    }
                }
                Text("Segments are the raw record. Entries above are what gets logged — edit them freely." +
                     (model.reviews[dayKey] == nil ? "" : " Edited segments don't change the entries until you Reset from timer."))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: actions

    private var actions: some View {
        HStack {
            if model.isRunning && isToday {
                Label("Timer still running — its current segment is included as of now.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { Exporter.copy(rows); copied = true } label: {
                Label(copied ? "Copied" : "Copy rows", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .disabled(rows.isEmpty)
            .help("Copies the rows as a table: paste into Excel, Google Sheets, Numbers or an email")
            if model.isLogged(day) {
                Button("Not logged after all") { model.unmarkLogged(day); load(force: true) }
            } else {
                Button { model.markLogged(entries: rows.map(\.entry), day: day); load(force: true) } label: {
                    Label("Mark as logged", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(rows.isEmpty)
                .help("Turns off today's reminder and marks the day as done. Nothing is sent anywhere.")
            }
        }
    }

    private var rows: [HoursRow] {
        review.entries.filter { $0.hours > 0 && !$0.activity.isEmpty }.map { HoursRow(day: day, entry: $0) }
    }
}
