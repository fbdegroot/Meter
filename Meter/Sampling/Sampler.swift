import Darwin
import Foundation
import SQLite3

private let taskSelf = mach_task_self_

enum MemoryPressure: Int, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4
}

struct MemorySnapshot: Sendable {
    var total: UInt64 = 0
    var apps: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var compressedOriginal: UInt64 = 0
    var cache: UInt64 = 0
    var free: UInt64 = 0
    var swapUsed: UInt64 = 0
    var pressure: MemoryPressure = .normal
    /// 0...1, hoe hard macOS moet werken om alles in het geheugen te houden.
    var pressurePercent: Double = 0

    var used: UInt64 { apps + wired + compressed }
    var available: UInt64 { total > used ? total - used : 0 }
}

struct CPUSnapshot: Sendable {
    /// 0...1 van de hele Mac.
    var total: Double = 0
    /// 0...1 per kern, in de volgorde van het systeem.
    var cores: [Double] = []
    var efficiencyCount = 0
    var performanceCount = 0

    var coreCount: Int { max(cores.count, efficiencyCount + performanceCount, 1) }
}

struct ProcessRow: Sendable, Identifiable, Hashable {
    let pid: Int32
    let name: String
    let path: String
    let parent: Int32
    /// De volledige opdrachtregel, alleen bij programma's als dotnet en node.
    let command: String?
    /// Alleen bekend bij je eigen processen.
    let workingDirectory: String?
    let started: Date?
    /// De Claude-sessie die dit proces (via zijn ouders) gestart heeft.
    let session: AgentSession?
    let memory: UInt64
    /// Aantal kernen: 1,0 is één volle kern.
    let cpu: Double

    var id: Int32 { pid }
}

enum Agent: String, Sendable, Hashable, Codable {
    case claude, codex

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

/// Het gesprek met een AI-agent (Claude of Codex) dat een proces gestart heeft.
struct AgentSession: Sendable, Hashable {
    let agent: Agent
    /// Claude: `local_…` bij een sessie uit de Claude-app, leeg in een terminal. Codex: het id van het gesprek.
    let id: String?
    let title: String

    /// Opent de sessie in de Claude-app. Voor Codex is geen adres bekend.
    var link: URL? {
        guard agent == .claude, let id, id.hasPrefix("local_") else { return nil }
        return URL(string: "claude://claude.ai/epitaxy/\(id)")
    }
}

struct AppGroup: Sendable, Identifiable {
    let id: String
    let name: String
    let iconPath: String
    let bundlePath: String?
    var memory: UInt64 = 0
    /// Aantal kernen, opgeteld over alle processen.
    var cpu: Double = 0
    var processes: [ProcessRow] = []

    /// De grootste onderdelen bij naam, bijvoorbeeld "CAS.Tool ocr, CAS.Admin".
    var summary: String? {
        var seen = Set<String>()
        let names = processes
            .filter { $0.command != nil }
            .sorted { $0.memory > $1.memory }
            .map(\.name)
            .filter { seen.insert($0).inserted }
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? shown + " en \(names.count - 3) meer" : shown
    }

    mutating func add(_ row: ProcessRow) {
        memory += row.memory
        cpu += row.cpu
        processes.append(row)
    }
}

/// Hoe de lijst "wat het meest kost" groepeert.
enum CostMode: String, CaseIterable, Sendable {
    case app = "Per app"
    case session = "Per sessie"
}

struct Snapshot: Sendable {
    let date: Date
    let memory: MemorySnapshot
    let cpu: CPUSnapshot
    let groups: [AppGroup]

    var processCount: Int { groups.reduce(0) { $0 + $1.processes.count } }

    /// Alles wat een Claude-sessie of Codex-gesprek gestart heeft, per sessie opgeteld.
    var sessionGroups: [AppGroup] {
        var result: [String: AppGroup] = [:]
        for process in groups.flatMap(\.processes) {
            guard let session = process.session else { continue }
            let key = "session-\(session.agent.rawValue)-\(session.id ?? session.title)"
            let icon = session.agent == .claude ? "/Applications/Claude.app" : "/Applications/ChatGPT.app"
            result[key, default: AppGroup(id: key, name: session.title, iconPath: icon, bundlePath: nil)].add(process)
        }
        return Array(result.values)
    }

    /// CPU in kernen die bij geen zichtbaar proces hoort: de kernel, en processen die begonnen en
    /// stopten tussen twee metingen. Zo telt de lijst op tot het totaal.
    var unattributedCores: Double {
        max(0, cpu.total * Double(cpu.coreCount) - groups.reduce(0) { $0 + $1.cpu })
    }
}

/// Leest geheugen, CPU en processen. Elke aanroep van `sample()` vergelijkt met de vorige,
/// dus het CPU-gebruik gaat over de tijd sinds de vorige meting.
actor Sampler {
    private let host = mach_host_self()
    private let pageSize = UInt64(getpagesize())
    private let efficiencyCount = Sampler.sysctlInt("hw.perflevel1.logicalcpu") ?? 0
    private let performanceCount = Sampler.sysctlInt("hw.perflevel0.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount
    private var previousTicks: [[UInt32]] = []
    private var previousTimes: [Int32: Double] = [:]
    private var previousDate: Date?
    private var bundleNames: [String: String] = [:]
    private var commandCache: [Int32: String] = [:]
    private var detailsCache: [Int32: Details] = [:]
    /// Per `claude`-proces: sessie-id en naam uit zijn omgeving.
    private var sessionIDs: [Int32: (String?, String?)] = [:]
    private var sessionTitles: [String: String] = [:]
    private var terminalSessions: [Int32: AgentSession] = [:]
    private var lastTitleScan = Date.distantPast
    private var codexThreads: [String: CodexThread] = [:]
    private var codexOpenThreads: [Int32: (at: Date, threads: [(id: String, path: String)])] = [:]
    /// Per proces dat `codex` startte: het gesprek (leeg als het niet te vinden was). Eén keer bepalen is genoeg.
    private var codexCommandThreads: [Int32: String] = [:]
    private var lastCodexScan = Date.distantPast

    func sample() -> Snapshot {
        let now = Date()
        let memory = readMemory()
        let cpu = readCPU()
        let groups = readProcesses(now: now)
        previousDate = now
        return Snapshot(date: now, memory: memory, cpu: cpu, groups: groups)
    }

    // MARK: Geheugen

    private func readMemory() -> MemorySnapshot {
        var memory = MemorySnapshot()
        memory.total = ProcessInfo.processInfo.physicalMemory

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let anonymous = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            memory.apps = (anonymous > purgeable ? anonymous - purgeable : 0) * pageSize
            memory.wired = UInt64(stats.wire_count) * pageSize
            memory.compressed = UInt64(stats.compressor_page_count) * pageSize
            memory.compressedOriginal = UInt64(stats.total_uncompressed_pages_in_compressor) * pageSize
            memory.cache = (UInt64(stats.external_page_count) + purgeable) * pageSize
            let counted = memory.apps + memory.wired + memory.compressed + memory.cache
            memory.free = memory.total > counted ? memory.total - counted : 0
        }

        if let level = Sampler.sysctlInt("kern.memorystatus_vm_pressure_level") {
            memory.pressure = MemoryPressure(rawValue: level) ?? .normal
        }
        if let freeLevel = Sampler.sysctlInt("kern.memorystatus_level") {
            memory.pressurePercent = Double(100 - freeLevel) / 100
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            memory.swapUsed = swap.xsu_used
        }
        return memory
    }

    // MARK: CPU

    private func readCPU() -> CPUSnapshot {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else {
            return CPUSnapshot(efficiencyCount: efficiencyCount, performanceCount: performanceCount)
        }
        defer {
            vm_deallocate(taskSelf, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let states = Int(CPU_STATE_MAX)
        var ticks: [[UInt32]] = []
        for cpu in 0..<Int(cpuCount) {
            ticks.append((0..<states).map { UInt32(bitPattern: info[cpu * states + $0]) })
        }

        var cores: [Double] = []
        var busyAll = 0.0
        var totalAll = 0.0
        if previousTicks.count == ticks.count {
            for (now, before) in zip(ticks, previousTicks) {
                let user = Double(now[Int(CPU_STATE_USER)] &- before[Int(CPU_STATE_USER)])
                let system = Double(now[Int(CPU_STATE_SYSTEM)] &- before[Int(CPU_STATE_SYSTEM)])
                let nice = Double(now[Int(CPU_STATE_NICE)] &- before[Int(CPU_STATE_NICE)])
                let idle = Double(now[Int(CPU_STATE_IDLE)] &- before[Int(CPU_STATE_IDLE)])
                let busy = user + system + nice
                let total = busy + idle
                cores.append(total > 0 ? busy / total : 0)
                busyAll += busy
                totalAll += total
            }
        } else {
            cores = Array(repeating: 0, count: ticks.count)
        }
        previousTicks = ticks

        return CPUSnapshot(
            total: totalAll > 0 ? busyAll / totalAll : 0,
            cores: cores,
            efficiencyCount: efficiencyCount,
            performanceCount: performanceCount
        )
    }

    // MARK: Processen

    private func readProcesses(now: Date) -> [AppGroup] {
        // ps is setuid root, dus het ziet ook de processen van andere gebruikers.
        let output = Sampler.run("/bin/ps", ["-axo", "pid=,ppid=,rss=,time=,comm="])
        let interval = previousDate.map { now.timeIntervalSince($0) } ?? 0
        var times: [Int32: Double] = [:]
        var groups: [String: AppGroup] = [:]
        let rows = output.split(separator: "\n").compactMap(Sampler.parsePS)
        let commands = commandLines(for: rows.filter {
            Sampler.interpreters.contains(($0.path as NSString).lastPathComponent)
        }.map(\.pid))
        let parents = Dictionary(rows.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
        let claudes = Set(rows.filter { ($0.path as NSString).lastPathComponent == "claude" }.map(\.pid))
        let codexes = Set(rows.filter { ($0.path as NSString).lastPathComponent == "codex" }.map(\.pid))
        let paths = Dictionary(rows.map { ($0.pid, $0.path) }, uniquingKeysWith: { first, _ in first })
        refreshSessionTitles(now: now)

        for fields in rows {
            times[fields.pid] = fields.cpuTime

            var cpu = 0.0
            if interval > 0 {
                if let before = previousTimes[fields.pid] {
                    cpu = max(0, (fields.cpuTime - before) / interval)
                } else if !previousTimes.isEmpty {
                    // Nieuw sinds de vorige meting: al zijn CPU-tijd viel in deze periode.
                    // Zonder dit telden processen die steeds kort draaien (CAS.Tool ocr) als 0.
                    cpu = fields.cpuTime / interval
                }
            }
            let identity = identify(fields.path)
            let executable = (fields.path as NSString).lastPathComponent
            let command = commands[fields.pid]
            let details = details(for: fields.pid)
            let row = ProcessRow(
                pid: fields.pid,
                name: command.flatMap { Sampler.label(executable: executable, command: $0) } ?? executable,
                path: fields.path,
                parent: fields.parent,
                command: command,
                workingDirectory: details.workingDirectory,
                started: details.started,
                session: owningSession(fields.pid, parents: parents, paths: paths, claudes: claudes, codexes: codexes),
                memory: footprint(fields.pid) ?? fields.rss * 1024,
                cpu: cpu
            )
            // Wat een Claude-sessie of Codex-gesprek startte, hoort bij die agent en niet bij het programma zelf:
            // een dotnet uit een Claude-sessie staat onder Claude Code, een sleep uit Codex onder ChatGPT.
            // Verplaatsen, niet dubbel tellen, zodat de totalen blijven kloppen.
            let owner: (name: String, icon: String, bundle: String?) = switch row.session?.agent {
            case .claude: ("Claude Code", "/Applications/Claude.app", nil)
            case .codex: ("ChatGPT", Sampler.codexAppPath, nil)
            case nil: identity
            }
            groups[owner.name, default: AppGroup(
                id: owner.name,
                name: owner.name,
                iconPath: owner.icon,
                bundlePath: owner.bundle ?? identity.bundle
            )].add(row)
        }

        previousTimes = times
        commandCache = commandCache.filter { times[$0.key] != nil }
        detailsCache = detailsCache.filter { times[$0.key] != nil }
        sessionIDs = sessionIDs.filter { times[$0.key] != nil }
        terminalSessions = terminalSessions.filter { times[$0.key] != nil }
        codexOpenThreads = codexOpenThreads.filter { times[$0.key] != nil }
        codexCommandThreads = codexCommandThreads.filter { times[$0.key] != nil }
        return groups.values.sorted { $0.memory > $1.memory }
    }

    // MARK: Claude-sessies

    /// Loopt de ouders af tot een `claude`- of `codex`-proces. Een `claude`-proces weet in zijn omgeving bij welke
    /// sessie het hoort; bij Codex bepaalt de werkmap welk van de open gesprekken het is.
    private func owningSession(_ pid: Int32, parents: [Int32: Int32], paths: [Int32: String],
                               claudes: Set<Int32>, codexes: Set<Int32>) -> AgentSession? {
        var current = pid
        var child = pid
        var directory: String?
        for _ in 0..<40 {
            if claudes.contains(current) { return session(ofClaude: current) }
            if codexes.contains(current) {
                // `codex app-server` zelf bedient alle gesprekken tegelijk en hoort bij geen enkel.
                if current == pid { return nil }
                // Hulpprogramma's uit de eigen app (node_repl, codex-code-mode-host in ChatGPT.app) zijn geen
                // opdracht van een gesprek.
                if let codexPath = paths[current], let range = codexPath.range(of: ".app/"),
                   paths[child]?.hasPrefix(String(codexPath[..<range.upperBound])) == true { return nil }
                return session(ofCodex: current, command: child, directory: directory)
            }
            if directory == nil, let known = details(for: current).workingDirectory, known != "/" { directory = known }
            guard let parent = parents[current], parent > 1 else { return nil }
            child = current
            current = parent
        }
        return nil
    }

    private func session(ofClaude pid: Int32) -> AgentSession {
        if sessionIDs[pid] == nil {
            let environment = Sampler.environment(of: pid, keys: ["CLAUDE_CODE_HOST_SESSION_ID", "CLAUDE_CODE_SESSION_NAME"])
            sessionIDs[pid] = (environment["CLAUDE_CODE_HOST_SESSION_ID"], environment["CLAUDE_CODE_SESSION_NAME"])
        }
        let (id, name) = sessionIDs[pid] ?? (nil, nil)
        guard let id else { return terminalSession(ofClaude: pid, name: name) }
        if sessionTitles[id] == nil, Date().timeIntervalSince(lastTitleScan) > 5 {
            scanSessionTitles()
        }
        return AgentSession(agent: .claude, id: id, title: sessionTitles[id] ?? name ?? id)
    }

    // MARK: Codex-gesprekken

    struct CodexThread: Sendable {
        let id: String
        let cwd: String
        let title: String
        let updated: Int64
    }

    /// Codex start opdrachten met een lege omgeving, dus het proces zelf noemt zijn gesprek niet. Wel schrijft
    /// Codex elke opdracht in het log van het gesprek vóórdat hij hem start, en heeft `codex` die logs open.
    /// Het gesprek is daarom het open gesprek met een aanroep van precies dit commando, vlak voor de starttijd
    /// van het proces dat `codex` startte. Lukt dat niet (het log is te oud), dan beslist de werkmap.
    private func session(ofCodex pid: Int32, command child: Int32, directory: String?) -> AgentSession? {
        let open = openCodexThreads(of: pid)
        let stale = Date().timeIntervalSince(lastCodexScan)
        if (open.contains(where: { codexThreads[$0.id] == nil }) && stale > 5) || stale > 60 {
            codexThreads = Sampler.readCodexThreads()
            lastCodexScan = Date()
        }
        if codexCommandThreads[child] == nil {
            codexCommandThreads[child] = Sampler.threadStarting(child, among: open) ?? ""
        }
        if let id = codexCommandThreads[child], !id.isEmpty, let thread = codexThreads[id] {
            return AgentSession(agent: .codex, id: id, title: thread.title.isEmpty ? "Codex-gesprek" : thread.title)
        }

        let candidates = open.compactMap { codexThreads[$0.id] }
        let fitting = directory.map { directory in
            candidates.filter { directory == $0.cwd || directory.hasPrefix($0.cwd + "/") }
        } ?? []
        let best = fitting.max { ($0.cwd.count, $0.updated) < ($1.cwd.count, $1.updated) }
            ?? (candidates.count == 1 ? candidates[0] : nil)
        // Geen gesprek dat past: liever niets dan een gok.
        guard let best else { return nil }
        return AgentSession(agent: .codex, id: best.id, title: best.title.isEmpty ? "Codex-gesprek" : best.title)
    }

    /// De gesprekken waarvan dit `codex`-proces het log open heeft, met het pad van dat log; tien seconden geldig.
    private func openCodexThreads(of pid: Int32) -> [(id: String, path: String)] {
        if let cached = codexOpenThreads[pid], Date().timeIntervalSince(cached.at) < 10 { return cached.threads }
        let output = Sampler.run("/usr/sbin/lsof", ["-p", String(pid), "-Fn"], timeout: 5)
        let threads = output.split(separator: "\n").compactMap { line -> (id: String, path: String)? in
            guard line.hasPrefix("n"), line.contains("/.codex/sessions/"), line.hasSuffix(".jsonl") else { return nil }
            // rollout-<tijd>-<gesprek-id>.jsonl; het id is een uuid van 36 tekens.
            let path = String(line.dropFirst())
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return stem.count > 36 ? (String(stem.suffix(36)), path) : nil
        }
        codexOpenThreads[pid] = (Date(), threads)
        return threads
    }

    /// Het gesprek dat dit proces startte. Eerst op commando: de laatste aanroep met deze tekst, hooguit een
    /// kwartier vóór de start. Past de tekst nergens (een sandbox om het commando, een andere schrijfwijze), dan op
    /// tijd alleen: Codex schrijft de aanroep in het log en start het proces binnen een seconde.
    static func threadStarting(_ pid: Int32, among open: [(id: String, path: String)]) -> String? {
        guard let started = startTime(pid) else { return nil }
        var arguments = run("/bin/ps", ["-o", "args=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Het commando staat na de shell, ook als er een sandbox-exec voor staat.
        for shell in ["/bin/zsh -lc ", "/bin/zsh -c ", "/bin/bash -lc ", "/bin/bash -c ", "/bin/sh -c "] {
            if let range = arguments.range(of: shell, options: .backwards) {
                arguments = String(arguments[range.upperBound...])
                break
            }
        }
        let needle = String(squash(arguments).prefix(60))

        var byText: (id: String, gap: TimeInterval)?
        var byTime: (id: String, gap: TimeInterval)?
        for thread in open {
            for call in toolCalls(in: thread.path) {
                let gap = started.timeIntervalSince(call.date)
                guard gap > -2, gap < 900 else { continue }
                if !needle.isEmpty, call.text.contains(needle) {
                    if byText == nil || gap < byText!.gap { byText = (thread.id, gap) }
                } else if abs(gap) < 3 {
                    if byTime == nil || abs(gap) < byTime!.gap { byTime = (thread.id, abs(gap)) }
                }
            }
        }
        return byText?.id ?? byTime?.id
    }

    /// De aanroepen van gereedschap in het laatste stuk van een gesprekslog, met tijd en tekst.
    static func toolCalls(in path: String) -> [(date: Date, text: String)] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 1_000_000 ? size - 1_000_000 : 0)
        guard let data = try? handle.readToEnd() else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var calls: [(Date, String)] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "response_item",
                  let payload = object["payload"] as? [String: Any],
                  let kind = payload["type"] as? String,
                  ["custom_tool_call", "function_call", "local_shell_call"].contains(kind),
                  let stamp = object["timestamp"] as? String,
                  let date = formatter.date(from: stamp) else { continue }
            let body = payload["input"] ?? payload["arguments"] ?? payload["action"] ?? ""
            calls.append((date, squash(String(describing: body))))
        }
        return calls
    }

    /// Zonder aanhalingstekens, backslashes en dubbele spaties, zodat een commando en zijn JSON-vorm gelijk zijn.
    static func squash(_ text: String) -> String {
        // In het log staat een regeleinde als \\n; in het proces is het een echt regeleinde. Beide worden een spatie.
        text.replacingOccurrences(of: "\\n", with: " ").replacingOccurrences(of: "\\t", with: " ")
            .filter { $0 != "\"" && $0 != "\\" && $0 != "'" }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Starttijd tot op de microseconde; alleen voor je eigen processen.
    static func startTime(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Alle niet-gearchiveerde gesprekken uit de database van Codex (`~/.codex/state_<n>.sqlite`).
    static func readCodexThreads() -> [String: CodexThread] {
        let folder = NSHomeDirectory() + "/.codex"
        guard let file = (try? FileManager.default.contentsOfDirectory(atPath: folder))?
            .filter({ $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") })
            .sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending })
            .last else { return [:] }
        var database: OpaquePointer?
        guard sqlite3_open_v2(folder + "/" + file, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            return [:]
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "select id, cwd, title, updated_at from threads where archived = 0",
                                 -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result: [String: CodexThread] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            func text(_ column: Int32) -> String {
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            }
            let id = text(0)
            result[id] = CodexThread(id: id, cwd: text(1), title: text(2), updated: sqlite3_column_int64(statement, 3))
        }

        // `title` in de database is het eerste bericht. De naam die de app toont ("Clarify the request") staat in
        // session_index.jsonl; een nieuwe naam komt er als nieuwe regel bij, dus de laatste regel per gesprek telt.
        if let index = try? String(contentsOfFile: folder + "/session_index.jsonl", encoding: .utf8) {
            for line in index.split(separator: "\n") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = object["id"] as? String,
                      let name = object["thread_name"] as? String, !name.isEmpty,
                      let thread = result[id] else { continue }
                result[id] = CodexThread(id: id, cwd: thread.cwd, title: name, updated: thread.updated)
            }
        }
        return result
    }

    /// Claude buiten de app: de opdrachtregel zegt wat het is. `claude -p --name "Prod-fout: …"` heet zo,
    /// `claude remote-control` is de server voor nieuwe sessies vanaf de telefoon, en de rest heet naar zijn map.
    private func terminalSession(ofClaude pid: Int32, name: String?) -> AgentSession {
        if let cached = terminalSessions[pid] { return cached }
        let arguments = Sampler.run("/bin/ps", ["-o", "args=", "-p", String(pid)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = details(for: pid).workingDirectory
            .map { ($0 as NSString).lastPathComponent } ?? ""
        func value(after flag: String) -> String? {
            guard let range = arguments.range(of: flag + " ") else { return nil }
            let rest = arguments[range.upperBound...]
            // Een naam loopt tot de volgende optie.
            let end = rest.range(of: " --")?.lowerBound ?? rest.endIndex
            let text = rest[..<end].trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        let title: String
        if let explicit = name ?? value(after: "--name") {
            title = explicit
        } else if arguments.contains(" remote-control") {
            title = "Remote Control · \(folder)"
        } else {
            title = "Claude Code in Terminal · \(folder)"
        }
        let session = AgentSession(agent: .claude, id: value(after: "--session-id") ?? "terminal-\(pid)", title: title)
        terminalSessions[pid] = session
        return session
    }

    /// Titels veranderen (de app geeft een sessie later een naam); eens per minuut opnieuw lezen is genoeg.
    private func refreshSessionTitles(now: Date) {
        if now.timeIntervalSince(lastTitleScan) > 60 { scanSessionTitles() }
    }

    /// De Claude-app bewaart elke sessie als `claude-code-sessions/<account>/<org>/local_….json` met een titel.
    private func scanSessionTitles() {
        lastTitleScan = Date()
        let root = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Claude/claude-code-sessions")
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return }
        while let url = enumerator.nextObject() as? URL {
            guard url.lastPathComponent.hasPrefix("local_"), url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = object["sessionId"] as? String,
                  let title = object["title"] as? String else { continue }
            sessionTitles[id] = title
        }
    }

    /// Leest alleen de gevraagde variabelen uit de omgeving van een eigen proces; de rest (ook sleutels) blijft liggen.
    static func environment(of pid: Int32, keys: Set<String>) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [:] }

        // Opbouw: aantal argumenten, het pad, nullen, de argumenten, dan de omgeving.
        let argumentCount = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var skipped: Int32 = 0
        while index < size, skipped < argumentCount {
            while index < size, buffer[index] != 0 { index += 1 }
            index += 1
            skipped += 1
        }

        var result: [String: String] = [:]
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            if index == start { break }
            let entry = buffer[start..<index]
            if let equals = entry.firstIndex(of: UInt8(ascii: "=")) {
                let key = String(decoding: entry[start..<equals], as: UTF8.self)
                if keys.contains(key) {
                    result[key] = String(decoding: entry[(equals + 1)...], as: UTF8.self)
                }
            }
            index += 1
        }
        return result
    }

    private struct Details: Sendable {
        var workingDirectory: String?
        var started: Date?
    }

    /// Werkmap en starttijd. macOS geeft die alleen voor je eigen processen; ze veranderen zelden, dus één keer ophalen.
    private func details(for pid: Int32) -> Details {
        if let cached = detailsCache[pid] { return cached }
        var details = Details()

        var bsd = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize {
            details.started = Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec))
        }

        var vnode = proc_vnodepathinfo()
        let vnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSize) == vnodeSize {
            let path = withUnsafePointer(to: vnode.pvi_cdir.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            details.workingDirectory = path.isEmpty ? nil : path
        }

        detailsCache[pid] = details
        return details
    }

    /// Bij deze programma's zegt de naam niets; pas de opdrachtregel vertelt wat er draait.
    static let interpreters: Set<String> = ["dotnet", "node", "python", "python3", "Python", "java", "ruby", "bun", "deno"]

    /// De opdrachtregel per proces. Die verandert niet zolang het proces leeft, dus één keer ophalen is genoeg.
    private func commandLines(for pids: [Int32]) -> [Int32: String] {
        let missing = pids.filter { commandCache[$0] == nil }
        if !missing.isEmpty {
            let list = missing.map(String.init).joined(separator: ",")
            for line in Sampler.run("/bin/ps", ["-o", "pid=,args=", "-p", list]).split(separator: "\n") {
                let trimmed = line.drop(while: { $0 == " " })
                guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { continue }
                commandCache[pid] = String(trimmed[trimmed.index(after: space)...].drop(while: { $0 == " " }))
            }
        }
        return pids.reduce(into: [:]) { result, pid in result[pid] = commandCache[pid] }
    }

    /// Een korte naam uit de opdrachtregel: "CAS.Tool ocr", "dotnet build", "server.js".
    static func label(executable: String, command: String) -> String? {
        let arguments = command.split(separator: " ").dropFirst().map(String.init)
        let isOption: (String) -> Bool = { $0.hasPrefix("-") }
        let isPath: (String) -> Bool = { $0.contains("/") }

        switch executable {
        case "dotnet":
            if let index = arguments.firstIndex(where: { $0.hasSuffix(".dll") }) {
                let name = ((arguments[index] as NSString).lastPathComponent as NSString).deletingPathExtension
                if let next = arguments.dropFirst(index + 1).first, !isOption(next), !isPath(next) {
                    return "\(name) \(next)"
                }
                return name
            }
            let words = arguments.prefix { !isOption($0) && !isPath($0) }.prefix(2)
            return words.isEmpty ? nil : "dotnet " + words.joined(separator: " ")
        default:
            guard let script = arguments.first(where: { !isOption($0) }) else { return nil }
            let file = (script as NSString).lastPathComponent
            // "index.js" of "cli.js" zegt weinig; de map erboven is meestal de naam van het pakket.
            if ["index.js", "cli.js", "main.js", "index.mjs", "cli.mjs", "__main__.py"].contains(file) {
                let folder = ((script as NSString).deletingLastPathComponent as NSString).lastPathComponent
                if !folder.isEmpty, !["dist", "bin", "build", "lib", "src"].contains(folder) { return folder }
                let package = (((script as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent as NSString).lastPathComponent
                return package.isEmpty ? file : package
            }
            return file
        }
    }

    /// Het geheugen zoals Activiteitenweergave het telt. Lukt alleen voor je eigen processen;
    /// voor de rest valt het terug op wat ps meldt.
    private func footprint(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// Hulpprocessen horen bij hun app: alles binnen dezelfde buitenste .app telt als één app.
    private func identify(_ path: String) -> (name: String, icon: String, bundle: String?) {
        // Python of Node binnen een app-bundel (Xcode levert zijn eigen Python) hoort niet bij die app.
        let executable = (path as NSString).lastPathComponent
        if Sampler.interpreters.contains(executable) {
            return (Sampler.friendlyName(executable), path, nil)
        }
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            if let cached = bundleNames[bundle] {
                return (cached, bundle, bundle)
            }
            let info = Bundle(path: bundle)?.infoDictionary
            let raw = (info?["CFBundleDisplayName"] as? String)
                ?? (info?["CFBundleName"] as? String)
                ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            let name = Sampler.friendlyName(raw)
            bundleNames[bundle] = name
            return (name, bundle, bundle)
        }
        return (Sampler.friendlyName((path as NSString).lastPathComponent), path, nil)
    }

    static let codexAppPath = ["/Applications/ChatGPT.app", "/Applications/Codex.app"]
        .first { FileManager.default.fileExists(atPath: $0) } ?? "/Applications/ChatGPT.app"

    static func friendlyName(_ name: String) -> String {
        switch name {
        case "claude": "Claude Code"
        case "dotnet": ".NET"
        case "node": "Node.js"
        case "python", "python3", "Python": "Python"
        case "com.apple.Virtualization.VirtualMachine": "Virtualization"
        default: name
        }
    }

    // MARK: Hulpjes

    static func parsePS(_ line: Substring) -> (pid: Int32, parent: Int32, rss: UInt64, cpuTime: Double, path: String)? {
        var rest = line[...]
        func next() -> Substring? {
            rest = rest.drop(while: { $0 == " " })
            guard !rest.isEmpty else { return nil }
            let token = rest.prefix(while: { $0 != " " })
            rest = rest.dropFirst(token.count)
            return token
        }
        guard let pidText = next(), let pid = Int32(pidText),
              let parentText = next(), let parent = Int32(parentText),
              let rssText = next(), let rss = UInt64(rssText),
              let time = next() else { return nil }
        let path = rest.drop(while: { $0 == " " })
        guard !path.isEmpty else { return nil }
        return (pid, parent, rss, parseTime(time), String(path))
    }

    /// ps schrijft CPU-tijd als `[dd-][hh:]mm:ss.ss`.
    static func parseTime(_ text: Substring) -> Double {
        var days = 0.0
        var clock = text
        if let dash = text.firstIndex(of: "-") {
            days = Double(text[..<dash]) ?? 0
            clock = text[text.index(after: dash)...]
        }
        var seconds = 0.0
        for part in clock.split(separator: ":") {
            seconds = seconds * 60 + (Double(part) ?? 0)
        }
        return days * 86_400 + seconds
    }

    static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 10) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let running = process
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if running.isRunning { running.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
