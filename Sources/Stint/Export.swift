import Foundation
import AppKit
import UniformTypeIdentifiers

struct HoursRow: Identifiable, Equatable {
    var day: Date
    var entry: Entry
    var id: String { Day.key(day) + entry.id }
}

/// The periods the report offers. Weeks start on the day the Mac's calendar says they do.
enum ReportRange: String, CaseIterable, Identifiable {
    case thisWeek = "This week", lastWeek = "Last week", thisMonth = "This month", lastMonth = "Last month", custom = "Custom"
    var id: String { rawValue }

    /// First and last work day, both included. nil for `.custom`.
    func days(now: Date, calendar: Calendar = .current) -> (Date, Date)? {
        let unit: Calendar.Component, back: Int
        switch self {
        case .thisWeek: (unit, back) = (.weekOfYear, 0)
        case .lastWeek: (unit, back) = (.weekOfYear, -1)
        case .thisMonth: (unit, back) = (.month, 0)
        case .lastMonth: (unit, back) = (.month, -1)
        case .custom: return nil
        }
        guard let ref = calendar.date(byAdding: unit, value: back, to: Day.anchor(now)),
              let span = calendar.dateInterval(of: unit, for: ref),
              let last = calendar.date(byAdding: .day, value: -1, to: span.end) else { return nil }
        return (span.start, last)
    }
}

extension TimerModel {
    /// Every day's rows between two dates, both included: your edited rows where you have
    /// edited the day, otherwise the tracked time, grouped and rounded.
    func hours(from: Date, to: Date) -> [HoursRow] {
        let cal = Calendar.current
        guard var d = cal.date(bySettingHour: 12, minute: 0, second: 0, of: from),
              let last = cal.date(bySettingHour: 12, minute: 0, second: 0, of: to) else { return [] }
        var out: [HoursRow] = []
        while d <= last {
            out += review(for: d).entries.filter { $0.hours > 0 }.map { HoursRow(day: d, entry: $0) }
            guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
            d = next
        }
        return out
    }
}

enum Exporter {
    static let header = ["Date", "Activity", "Category", "Hours", "Comment"]

    /// Excel reads a CSV by the Mac's region: where the decimal sign is a comma (Norway, most of
    /// Europe) it expects semicolons between columns, otherwise everything lands in column A.
    static func csv(_ rows: [HoursRow], locale: Locale = .current) -> String {
        let comma = locale.decimalSeparator == ","
        return table(rows, separator: comma ? ";" : ",", decimal: comma ? "," : ".", newline: "\r\n")
    }
    static func tsv(_ rows: [HoursRow], locale: Locale = .current) -> String {
        table(rows, separator: "\t", decimal: locale.decimalSeparator ?? ".", newline: "\n")
    }

    private static func table(_ rows: [HoursRow], separator: String, decimal: String, newline: String) -> String {
        func cell(_ s: String) -> String {
            guard s.contains(separator) || s.contains("\"") || s.contains("\n") || s.contains("\r") else { return s }
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let lines = [header] + rows.map {
            [Day.formatter.string(from: $0.day), $0.entry.activity, $0.entry.category,
             Fmt.hours($0.entry.hours).replacingOccurrences(of: ".", with: decimal), $0.entry.comment]
        }
        return lines.map { $0.map(cell).joined(separator: separator) }.joined(separator: newline) + newline
    }

    static func copy(_ rows: [HoursRow]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tsv(rows), forType: .string)
    }

    @MainActor static func saveCSV(_ rows: [HoursRow], name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The byte-order mark tells Excel the file is UTF-8, so æøå survive.
        do { try Data(("\u{FEFF}" + csv(rows)).utf8).write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }
}
