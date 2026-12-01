import AppKit
import SwiftUI

/// Eén rij in de tabel. Vier niveaus: app › processen met dezelfde naam › proces › details van dat proces.
struct ProcessNode: Identifiable {
    enum Kind { case app, subgroup, process, info }

    let id: String
    let kind: Kind
    let name: String
    var iconPath: String?
    var path: String?
    var memory: UInt64 = 0
    var cpu: Double = 0
    var count: Int = 0
    var pid: Int32?
    var bundlePath: String?
    var workingDirectory = ""
    var session = ""
    var sessionLink: URL?
    var agent: Agent?
    var detail = ""
    var children: [ProcessNode]?
}

extension String {
    /// Je thuismap als ~, dan past er meer in beeld.
    var abbreviatingHome: String {
        replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

struct ProcessesView: View {
    let search: String
    @Environment(Monitor.self) private var monitor
    @State private var selection = Set<ProcessNode.ID>()
    @State private var sortOrder = [KeyPathComparator(\ProcessNode.memory, order: .reverse)]
    @State private var stopping: ProcessNode?

    var body: some View {
        if let snapshot = monitor.snapshot {
            let cores = Double(snapshot.cpu.coreCount)
            let nodes = nodes(snapshot)
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(
                    title: "Alle processen",
                    subtitle: AttributedString("\(snapshot.processCount) processen in \(snapshot.groups.count) apps. Klap een app open voor zijn processen, en een proces voor zijn werkmap, opdracht en starttijd.")
                ) { EmptyView() }

                Table(nodes, children: \.children, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Naam", value: \.name) { node in
                        if node.kind == .info {
                            Text(node.name).foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                if let icon = node.iconPath { AppIcon(path: icon, size: 16) }
                                Text(node.name).lineLimit(1)
                            }
                        }
                    }
                    .width(min: 180, ideal: 240)
                    TableColumn("Processen", value: \.count) { node in
                        switch node.kind {
                        case .app, .subgroup: Text("\(node.count)").monospacedDigit()
                        case .process: Text(node.pid.map { "pid \($0)" } ?? "").monospacedDigit().foregroundStyle(.secondary)
                        case .info: Text("")
                        }
                    }
                    .width(80)
                    TableColumn("Geheugen", value: \.memory) { node in
                        Text(node.kind == .info ? "" : Fmt.memory(node.memory)).monospacedDigit()
                    }
                    .width(90)
                    TableColumn("CPU", value: \.cpu) { node in
                        Text(node.kind == .info ? "" : Fmt.percent(node.cpu / cores, digits: 1)).monospacedDigit()
                    }
                    .width(70)
                    TableColumn("Werkmap", value: \.workingDirectory) { node in
                        Text(node.workingDirectory)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(node.workingDirectory)
                    }
                    .width(min: 120, ideal: 220)
                    TableColumn("Sessie", value: \.session) { node in
                        HStack(spacing: 5) {
                            if let agent = node.agent { AgentIcon(agent: agent, size: 13) }
                            Text(node.session)
                                .foregroundStyle(node.sessionLink == nil ? .secondary : Palette.blue)
                                .lineLimit(1)
                        }
                        .help(node.session)
                    }
                    .width(min: 100, ideal: 180)
                    TableColumn("Wat draait er", value: \.detail) { node in
                        Text(node.detail)
                            .foregroundStyle(node.kind == .info ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(node.detail)
                    }
                    .width(min: 160, ideal: 340)
                }
                .contextMenu(forSelectionType: ProcessNode.ID.self) { ids in
                    if let id = ids.first, let node = find(id, in: nodes) {
                        menu(for: node)
                    }
                }
                // Zonder vaste ideale hoogte meldt de tabel de hoogte van alle rijen,
                // en schuift het hele venster omhoog onder de werkbalk.
                .frame(minHeight: 240, idealHeight: 480, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.cardBorder) }
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.window)
            .confirmationDialog(
                stopping.map { "\($0.name) stoppen?" } ?? "",
                isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
                presenting: stopping
            ) { node in
                Button("Stop", role: .destructive) { stop(node) }
                Button("Annuleer", role: .cancel) {}
            } message: { node in
                Text(node.kind == .app
                     ? "Meter vraagt de app netjes te stoppen, net als ⌘Q. Niet bewaard werk kan verloren gaan."
                     : "Meter vraagt het proces te stoppen. Niet bewaard werk kan verloren gaan.")
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func menu(for node: ProcessNode) -> some View {
        switch node.kind {
        case .info:
            Button("Kopieer") { copy(node.detail) }
            if node.name == "Werkmap" {
                Button("Open in Finder") { reveal(node.detail) }
            }
        case .process, .subgroup, .app:
            if let link = node.sessionLink {
                Button("Open sessie in Claude") { NSWorkspace.shared.open(link) }
            }
            if !node.workingDirectory.isEmpty, node.kind == .process {
                Button("Open werkmap in Finder") { reveal(node.workingDirectory) }
                Button("Kopieer werkmap") { copy(node.workingDirectory) }
            }
            if node.kind == .process, !node.detail.isEmpty {
                Button("Kopieer opdracht") { copy(node.detail) }
            }
            if let path = node.bundlePath ?? node.path {
                Button("Toon programma in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            if node.kind == .process || (node.kind == .app && node.bundlePath != nil) {
                Divider()
                Button(node.kind == .app ? "Stop \(node.name)…" : "Stop proces…") { stopping = node }
            }
        }
    }

    // MARK: Rijen opbouwen

    private func nodes(_ snapshot: Snapshot) -> [ProcessNode] {
        let all = snapshot.groups.flatMap(\.processes)
        let byPid = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let matching = snapshot.groups.filter { group in
            search.isEmpty
                || group.name.localizedCaseInsensitiveContains(search)
                || group.processes.contains {
                    $0.name.localizedCaseInsensitiveContains(search)
                        || ($0.workingDirectory?.localizedCaseInsensitiveContains(search) ?? false)
                        || ($0.session?.title.localizedCaseInsensitiveContains(search) ?? false)
                }
        }

        return matching.map { group in
            let byName = Dictionary(grouping: group.processes, by: \.name)
            var children: [ProcessNode] = byName.map { name, processes in
                processes.count == 1
                    ? processNode(processes[0], byPid: byPid)
                    : subgroupNode(app: group.id, name: name, processes: processes, byPid: byPid)
            }
            // Een app met één proces klapt direct open naar de details.
            if group.processes.count == 1, let only = children.first {
                children = only.children ?? []
            }
            return ProcessNode(
                id: "app-\(group.id)",
                kind: .app,
                name: group.name,
                iconPath: group.iconPath,
                path: group.processes.first?.path,
                memory: group.memory,
                cpu: group.cpu,
                count: group.processes.count,
                pid: group.processes.count == 1 ? group.processes[0].pid : nil,
                bundlePath: group.bundlePath,
                workingDirectory: sharedDirectory(group.processes),
                session: sharedSession(group.processes).title,
                sessionLink: sharedSession(group.processes).link,
                agent: sharedSession(group.processes).agent,
                detail: group.summary ?? (group.processes.count == 1 ? (group.processes[0].command ?? group.processes[0].path).abbreviatingHome : ""),
                children: group.processes.count == 1 ? children : children.sorted(using: sortOrder)
            )
        }
        .sorted(using: sortOrder)
    }

    private func subgroupNode(app: String, name: String, processes: [ProcessRow], byPid: [Int32: ProcessRow]) -> ProcessNode {
        ProcessNode(
            id: "sub-\(app)-\(name)",
            kind: .subgroup,
            name: name,
            iconPath: processes[0].path,
            path: processes[0].path,
            memory: processes.reduce(0) { $0 + $1.memory },
            cpu: processes.reduce(0) { $0 + $1.cpu },
            count: processes.count,
            workingDirectory: sharedDirectory(processes),
            session: sharedSession(processes).title,
            sessionLink: sharedSession(processes).link,
            agent: sharedSession(processes).agent,
            detail: "\(processes.count) processen",
            children: processes.map { processNode($0, byPid: byPid) }.sorted(using: sortOrder)
        )
    }

    private func processNode(_ process: ProcessRow, byPid: [Int32: ProcessRow]) -> ProcessNode {
        let directory = meaningful(process.workingDirectory)
        var info: [(String, String)] = []
        if let directory { info.append(("Werkmap", directory.abbreviatingHome)) }
        if let session = process.session { info.append(("Sessie", session.title)) }
        info.append(("Opdracht", (process.command ?? process.path).abbreviatingHome))
        if let started = process.started { info.append(("Gestart", Self.describe(started))) }
        if let parent = byPid[process.parent] {
            info.append(("Gestart door", "\(parent.name) (pid \(parent.pid))"))
        } else if process.parent > 1 {
            info.append(("Gestart door", "pid \(process.parent)"))
        }
        info.append(("Programma", process.path.abbreviatingHome))

        return ProcessNode(
            id: "pid-\(process.pid)",
            kind: .process,
            name: process.name,
            iconPath: process.path,
            path: process.path,
            memory: process.memory,
            cpu: process.cpu,
            count: 1,
            pid: process.pid,
            workingDirectory: directory?.abbreviatingHome ?? "",
            session: process.session?.title ?? "",
            sessionLink: process.session?.link,
            agent: process.session?.agent,
            detail: (process.command ?? process.path).abbreviatingHome,
            children: info.map { key, value in
                ProcessNode(id: "info-\(process.pid)-\(key)", kind: .info, name: key, sessionLink: key == "Sessie" ? process.session?.link : nil, detail: value)
            }
        )
    }

    /// De Claude-sessie die alle processen delen.
    private func sharedSession(_ processes: [ProcessRow]) -> (title: String, link: URL?, agent: Agent?) {
        let sessions = Set(processes.compactMap(\.session))
        switch sessions.count {
        case 0: return ("", nil, nil)
        case 1: return (sessions.first!.title, sessions.first!.link, sessions.first!.agent)
        default: return ("\(sessions.count) verschillende", nil, nil)
        }
    }

    /// De werkmap die alle processen delen; "/" zegt niets en telt niet mee.
    private func sharedDirectory(_ processes: [ProcessRow]) -> String {
        let directories = Set(processes.compactMap { meaningful($0.workingDirectory) })
        switch directories.count {
        case 0: return ""
        case 1: return directories.first!.abbreviatingHome
        default: return "\(directories.count) verschillende"
        }
    }

    private func meaningful(_ directory: String?) -> String? {
        guard let directory, directory != "/" else { return nil }
        return directory
    }

    private static func describe(_ date: Date) -> String {
        let locale = Fmt.locale
        let relative = RelativeDateTimeFormatter()
        relative.locale = locale
        let absolute = date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(locale))
        return "\(absolute) (\(relative.localizedString(for: date, relativeTo: Date())))"
    }

    private func find(_ id: ProcessNode.ID, in nodes: [ProcessNode]) -> ProcessNode? {
        for node in nodes {
            if node.id == id { return node }
            if let match = find(id, in: node.children ?? []) { return match }
        }
        return nil
    }

    // MARK: Acties

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func reveal(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
    }

    private func stop(_ node: ProcessNode) {
        if node.kind == .process, let pid = node.pid {
            kill(pid, SIGTERM)
        } else if let bundle = node.bundlePath {
            for app in NSWorkspace.shared.runningApplications where app.bundleURL?.path == bundle {
                app.terminate()
            }
        }
    }
}
