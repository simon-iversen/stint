import SwiftUI

/// Hours over a week or a month, ready to copy into a timesheet or save for a spreadsheet.
struct ReportView: View {
    @EnvironmentObject var model: TimerModel
    @State private var range = ReportRange.thisWeek
    @State private var from = Calendar.current.date(byAdding: .day, value: -13, to: Day.anchor(Date())) ?? Date()
    @State private var to = Day.anchor(Date())
    @State private var copied = false

    private var bounds: (Date, Date) { range.days(now: model.now) ?? (min(from, to), max(from, to)) }

    var body: some View {
        let rows = model.hours(from: bounds.0, to: bounds.1)
        let total = rows.reduce(0) { $0 + $1.entry.hours }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Period", selection: $range) { ForEach(ReportRange.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
                if range == .custom {
                    DatePicker("From", selection: $from, displayedComponents: .date)
                    DatePicker("to", selection: $to, displayedComponents: .date)
                } else {
                    Text("\(Fmt.date.string(from: bounds.0)) – \(Fmt.date.string(from: bounds.1))").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(Fmt.hours(total)) h").font(.title2.bold().monospacedDigit())
            }
            if rows.isEmpty {
                Spacer()
                Text("No hours in this period.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        GroupBox { totals(rows).padding(4) } label: { Text("Total per activity") }
                        GroupBox { days(rows).padding(4) } label: { Text("Day by day") }
                    }
                }
            }
            HStack {
                Text("To change a day, use Review & log.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { Exporter.copy(rows); copied = true } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.help("Copies a table: paste into Excel, Google Sheets, Numbers or an email")
                Button {
                    Exporter.saveCSV(rows, name: "Hours \(Day.formatter.string(from: bounds.0)) to \(Day.formatter.string(from: bounds.1)).csv")
                } label: { Label("Save as CSV…", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(rows.isEmpty)
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
        .onChange(of: rows) { _ in copied = false }
    }

    private func totals(_ rows: [HoursRow]) -> some View {
        var order: [String] = [], sum: [String: (Entry, Double)] = [:]
        for r in rows {
            let k = r.entry.activity + "\u{1F}" + r.entry.category
            if sum[k] == nil { order.append(k); sum[k] = (r.entry, 0) }
            sum[k]!.1 += r.entry.hours
        }
        let lines = order.map { sum[$0]! }.sorted { $0.1 > $1.1 }
        return VStack(spacing: 4) {
            ForEach(lines.indices, id: \.self) { i in
                HStack {
                    Text(lines[i].0.activity)
                    Text(lines[i].0.category).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Fmt.hours(lines[i].1)) h").monospacedDigit()
                }
            }
        }
    }

    private func days(_ rows: [HoursRow]) -> some View {
        var keys: [Date] = []
        for r in rows where keys.last != r.day { keys.append(r.day) }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(keys, id: \.self) { day in
                let mine = rows.filter { $0.day == day }
                VStack(spacing: 3) {
                    HStack {
                        Text(Fmt.date.string(from: day)).bold()
                        if model.isLogged(day) { Text("logged ✓").font(.caption).foregroundStyle(.green) }
                        if model.rowsDifferFromTracked(on: day) {
                            Text("edited, tracked \(Fmt.hm(model.tracked(on: day)))").font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        Text("\(Fmt.hours(mine.reduce(0) { $0 + $1.entry.hours })) h").bold().monospacedDigit()
                    }
                    ForEach(mine) { r in
                        HStack {
                            Text(r.entry.activity)
                            Text(r.entry.category).font(.caption).foregroundStyle(.secondary)
                            Text(r.entry.comment).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text("\(Fmt.hours(r.entry.hours)) h").monospacedDigit().foregroundStyle(.secondary)
                        }.font(.callout)
                    }
                }
            }
        }
    }
}
