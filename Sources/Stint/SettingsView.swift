import SwiftUI
import AppKit
import ApplicationServices

struct SettingsView: View {
    @EnvironmentObject var model: TimerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isFirstRun { welcome }
            TabView {
                lists.tabItem { Text("Activities") }
                TimerSettings(config: $model.config).tabItem { Text("Timer") }
                ReminderSettings(config: $model.config).tabItem { Text("Reminders") }
                SyncSettings().tabItem { Text("Sync") }
            }
            Text("Changes are saved as you type.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 560, height: model.isFirstRun ? 600 : 490)
        .onChange(of: model.config) { _ in model.configChanged() }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Welcome to Stint").font(.title2.bold())
            Text("Stint lives in the menu bar at the top of the screen: look for ⏱. Click it to start and stop the timer.")
            Text("First, change these lists to fit your job.").foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var lists: some View {
        HStack(alignment: .top, spacing: 16) {
            NameList(title: "Activities", hint: "What you work on: clients, projects, tasks.", names: $model.config.activities)
            NameList(title: "Categories", hint: "How the hours count, such as billable or internal.", names: $model.config.categories)
        }.padding(12)
    }
}

/// An editable list of names. Blank and repeated names stay out of the saved list, and the last
/// one can't be removed: the timer needs something to start on.
struct NameList: View {
    struct Row: Identifiable, Equatable { let id = UUID(); var name: String }
    let title: String
    let hint: String
    @Binding var names: [String]
    @State private var rows: [Row] = []

    static func clean(_ raw: [String]) -> [String] {
        var out: [String] = []
        for n in raw.map({ $0.trimmingCharacters(in: .whitespaces) }) where !n.isEmpty && !out.contains(n) { out.append(n) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($rows) { $r in
                    HStack {
                        TextField("Name", text: $r.name)
                        Button { rows.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(rows.count <= 1).help("Remove")
                    }
                }
                .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)
            Button { rows.append(Row(name: "")) } label: { Label("Add", systemImage: "plus") }
        }
        .onAppear { rows = names.map { Row(name: $0) } }
        .onChange(of: rows) { new in
            let c = Self.clean(new.map(\.name))
            if !c.isEmpty && c != names { names = c }
        }
    }
}

struct TimerSettings: View {
    @Binding var config: Config
    var body: some View {
        Form {
            Picker("Round hours to", selection: $config.roundToHours) {
                Text("15 minutes (0.25 h)").tag(0.25)
                Text("30 minutes (0.5 h)").tag(0.5)
                Text("6 minutes (0.1 h)").tag(0.1)
                Text("1 hour").tag(1.0)
            }
            Picker("A new day starts at", selection: $config.dayBoundaryHour) {
                ForEach([0, 2, 3, 4, 5, 6], id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                if ![0, 2, 3, 4, 5, 6].contains(config.dayBoundaryHour) { Text(String(format: "%02d:00", config.dayBoundaryHour)).tag(config.dayBoundaryHour) }
            }
            Text("Work after midnight counts for the day before, until this time.").font(.caption).foregroundStyle(.secondary)
            Section("Pomodoro") {
                Stepper("Work: \(config.pomodoroWorkMinutes) min", value: $config.pomodoroWorkMinutes, in: 5...120, step: 5)
                Stepper("Break: \(config.pomodoroBreakMinutes) min", value: $config.pomodoroBreakMinutes, in: 1...60)
                Stepper("Long break: \(config.pomodoroLongBreakMinutes) min", value: $config.pomodoroLongBreakMinutes, in: 5...90, step: 5)
                Toggle("Short breaks count as work (up to \(config.shortBreakMaxMinutes) min)", isOn: $config.shortBreaksCountAsWork)
            }
        }.formStyle(.grouped)
    }
}

struct SyncSettings: View {
    @ObservedObject private var sync = Sync.shared
    @State private var code = ""
    @State private var connecting = false

    var body: some View {
        Form {
            Section("Use the timer from other devices") {
                if sync.isOn {
                    LabeledContent("Server", value: sync.host)
                    LabeledContent("Status", value: status)
                    Button("Disconnect") { sync.disconnect() }
                    Text("Your hours stay both here and on the server.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Connect a Stint server to start and stop the same timer from its web page. Your hours, activities and settings are then stored on that server too. Paste the code from the web page.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Code", text: $code, prompt: Text("https://…"))
                    Button("Connect") {
                        guard let c = Sync.Connection(code: code) else { return }
                        connecting = true
                        Task { await sync.connect(c); connecting = false; code = "" }
                    }
                    .disabled(connecting || Sync.Connection(code: code) == nil)
                }
            }
        }.formStyle(.grouped)
    }

    private var status: String {
        switch sync.status {
        case .off: return "Connecting…"
        case .ok(let t): return "In sync at \(Fmt.time.string(from: t))"
        case .offline: return "Offline. Changes are sent later."
        case .problem(let why): return why
        }
    }
}

struct ReminderSettings: View {
    @EnvironmentObject var model: TimerModel
    @Binding var config: Config
    @State private var words = ""

    var body: some View {
        Form {
            Section("Forgot to stop") {
                Stepper("Ask when I've been away for \(config.awayMinutes) min", value: $config.awayMinutes, in: 3...120)
            }
            Section("Forgot to log") {
                Picker("Remind me after", selection: $config.logReminderHour) {
                    ForEach(12..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                    Text("Never").tag(24)
                }
            }
            Section("Forgot to start") {
                Text("Pick the apps you only use for work. Stint reminds you if one has been in front for \(config.startNudgeMinutes) min and the timer isn't running.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(config.workBundleIds, id: \.self) { id in
                    HStack {
                        Text(Self.appName(id))
                        Spacer()
                        Button { config.workBundleIds.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove")
                    }
                }
                Button("Add app…", action: addApp)
                TextField("Words in window titles", text: $words, prompt: Text("e.g. client name, Figma"))
                    .onChange(of: words) { w in
                        let list = NameList.clean(w.components(separatedBy: ","))
                        if list != config.workTitleContains { config.workTitleContains = list }
                    }
                if !config.workTitleContains.isEmpty && !model.accessibilityGranted {
                    Button("Allow Stint to read window titles…") {
                        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        model.accessibilityGranted = AXIsProcessTrustedWithOptions(opts)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { words = config.workTitleContains.joined(separator: ", ") }
    }

    static func appName(_ bundleId: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for id in panel.urls.compactMap({ Bundle(url: $0)?.bundleIdentifier }) where !config.workBundleIds.contains(id) {
            config.workBundleIds.append(id)
        }
    }
}
