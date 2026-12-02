import Foundation
import SystemConfiguration

/// `meter <opdracht>`: dezelfde metingen als de app, als tekst of JSON. Start geen venster.
enum CLI {
    static let usage = """
    meter: geheugen, CPU, processen en schijfruimte van deze Mac

    Gebruik: meter <opdracht> [opties]

    Opdrachten:
      overview               Oordeel, geheugen, CPU, schijf en de apps die het meest kosten (standaard)
      memory                 Verdeling van het geheugen met uitleg, druk, swap en de grootste apps
      cpu                    CPU in totaal en per kern, en de zwaarste apps
      processes [zoekterm]   Processen per app, met werkmap, opdracht, starttijd en pid
                             (de zoekterm zoekt in app, proces, werkmap en opdracht)
      disk                   Waar de schijfruimte heen gaat en wat er weg kan
      sessions [zoekterm]    Wat elke Claude-sessie en elk Codex-gesprek kost, met zijn processen

    Opties:
      --json         Uitvoer als JSON (getallen in bytes, CPU als kernen en als deel van de Mac)
      --seconds N    Hoe lang de CPU gemeten wordt (standaard 2)
      --limit N      Hoeveel apps (standaard 10; bij processes met zoekterm: alle treffers)
      --rescan       disk: eerst opnieuw tellen, dat duurt een paar minuten

    De telling van de schijf komt uit de laatste telling van de app of van `meter disk --rescan`.
    """

    struct Options {
        var command = "overview"
        var search: String?
        var json = false
        var seconds = 2.0
        var limit: Int?
        var rescan = false
    }

    static func run(_ arguments: [String]) async -> Int32 {
        var options = Options()
        var positional: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": options.json = true
            case "--rescan": options.rescan = true
            case "--seconds", "--limit":
                guard index + 1 < arguments.count, let value = Double(arguments[index + 1]) else {
                    fail("\(argument) verwacht een getal")
                    return 2
                }
                if argument == "--seconds" { options.seconds = max(0.5, value) } else { options.limit = Int(value) }
                index += 1
            case "-h", "--help", "help":
                print(usage)
                return 0
            default:
                if argument.hasPrefix("--") {
                    fail("Onbekende optie: \(argument)")
                    return 2
                }
                positional.append(argument)
            }
            index += 1
        }
        if let first = positional.first { options.command = first }
        if positional.count > 1 { options.search = positional.dropFirst().joined(separator: " ") }

        switch options.command {
        case "overview": await overview(options)
        case "memory": await memory(options)
        case "cpu": await cpu(options)
        case "processes": await processes(options)
        case "sessions": await sessions(options)
        case "disk": disk(options)
        default:
            fail("Onbekende opdracht: \(options.command)")
            return 2
        }
        return 0
    }

    // MARK: Metingen

    /// Twee metingen met `seconds` ertussen; het CPU-gebruik gaat over die tijd.
    static func measure(_ seconds: Double) async -> Snapshot {
        let sampler = Sampler()
        _ = await sampler.sample()
        try? await Task.sleep(for: .seconds(seconds))
        return await sampler.sample()
    }

    struct Part {
        let name: String
        let directory: String?
        let session: AgentSession?
        let processes: [ProcessRow]
        var memory: UInt64 { processes.reduce(0) { $0 + $1.memory } }
        var cpu: Double { processes.reduce(0) { $0 + $1.cpu } }
    }

    /// De processen van een app, samengenomen per naam, werkmap en Claude-sessie, zoals in de app.
    static func parts(_ group: AppGroup) -> [Part] {
        Dictionary(grouping: group.processes) { "\($0.name)|\(directory($0) ?? "")|\($0.session?.id ?? $0.session?.title ?? "")" }
            .values
            .map { Part(name: $0[0].name, directory: directory($0[0]), session: $0[0].session, processes: $0.sorted { $0.memory > $1.memory }) }
            .sorted { $0.memory > $1.memory }
    }

    /// Werkmap en sessie in één kolom: "~/Code/CAS · sessie Labrapport".
    static func place(_ directory: String?, _ session: AgentSession?) -> String {
        [directory.map(home), session.map { "\($0.agent.name): \($0.title)" }].compactMap { $0 }.joined(separator: " · ")
    }

    static func directory(_ process: ProcessRow) -> String? {
        guard let directory = process.workingDirectory, directory != "/" else { return nil }
        return directory
    }

    static func costOrder(_ snapshot: Snapshot) -> [AppGroup] {
        let total = Double(max(snapshot.memory.total, 1))
        let cores = Double(snapshot.cpu.coreCount)
        return snapshot.groups.sorted {
            Double($0.memory) / total + $0.cpu / cores > Double($1.memory) / total + $1.cpu / cores
        }
    }

    /// Alleen de processen die bij de zoekterm passen; past de naam van de app zelf, dan alle.
    static func narrow(_ group: AppGroup, to search: String) -> AppGroup? {
        if group.name.localizedCaseInsensitiveContains(search) { return group }
        let hits = group.processes.filter { process in
            [process.name, process.workingDirectory ?? "", process.command ?? process.path]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
        guard !hits.isEmpty else { return nil }
        var narrowed = AppGroup(id: group.id, name: group.name, iconPath: group.iconPath, bundlePath: group.bundlePath)
        for process in hits { narrowed.add(process) }
        return narrowed
    }

    // MARK: Opdrachten

    static func overview(_ options: Options) async {
        let snapshot = await measure(options.seconds)
        let volume = DiskScanner.volume()
        let scan = DiskScanner.loadCache()
        let cores = snapshot.cpu.coreCount
        let verdict = Assessment.verdict(memory: snapshot.memory, cpu: snapshot.cpu.total,
                                         topCPU: snapshot.groups.max { $0.cpu < $1.cpu }, cores: cores, volume: volume)
        let apps = Array(costOrder(snapshot).prefix(options.limit ?? 10))

        if options.json {
            output(OverviewJSON(
                date: snapshot.date,
                verdict: String(verdict.characters),
                memory: MemoryJSON(snapshot.memory),
                cpu: CPUJSON(snapshot),
                disk: DiskJSON(volume: volume, scan: scan),
                apps: apps.map { AppJSON($0, cores: cores, withProcesses: false) }
            ))
            return
        }

        print("\(header(snapshot.date))\n")
        print(String(verdict.characters) + "\n")
        let memory = Assessment.memory(snapshot.memory)
        let cpu = Assessment.cpu(snapshot.cpu.total)
        let disk = Assessment.disk(volume)
        print(row([("Geheugen", 10), ("\(Fmt.memory(snapshot.memory.used)) van \(Fmt.memory(snapshot.memory.total)) in gebruik", 34), (memory.label, 16)])
              + (snapshot.memory.swapUsed > 0 ? "swap \(Fmt.memory(snapshot.memory.swapUsed))" : ""))
        print(row([("CPU", 10), ("\(Fmt.percent(snapshot.cpu.total)) van \(cores) kernen", 34), (cpu.label, 16)]))
        var diskNote = ""
        if let scan {
            let cleanable = scan.cleanup.reduce(0) { $0 + $1.bytes }
            diskNote = "geteld \(when(scan.date)), \(Fmt.disk(cleanable)) op te ruimen"
        }
        print(row([("Schijf", 10), ("\(Fmt.disk(volume.available)) vrij van \(Fmt.disk(volume.total))", 34), (disk.label, 16)]) + diskNote)
        print("\nWat het meest kost (per app, CPU als deel van de hele Mac)\n")
        printApps(apps, snapshot: snapshot, partsPerApp: 4, processDetails: false)
        printRest(Array(costOrder(snapshot).dropFirst(apps.count)), snapshot: snapshot)
        printUnattributed(snapshot)
    }

    static func memory(_ options: Options) async {
        let snapshot = await measure(options.seconds)
        let memory = snapshot.memory
        let apps = Array(snapshot.groups.sorted { $0.memory > $1.memory }.prefix(options.limit ?? 10))
        if options.json {
            output(MemoryReportJSON(date: snapshot.date, memory: MemoryJSON(memory),
                                    apps: apps.map { AppJSON($0, cores: snapshot.cpu.coreCount, withProcesses: false) }))
            return
        }
        print("\(header(snapshot.date))\n")
        print("Geheugen: \(Fmt.memory(memory.used)) van \(Fmt.memory(memory.total)) in gebruik, \(Fmt.memory(memory.available)) beschikbaar")
        print("Geheugendruk: \(Assessment.memory(memory).short.lowercased()) (\(Fmt.percent(memory.pressurePercent))) · swap \(Fmt.memory(memory.swapUsed))\n")
        for part in memory.parts {
            print(row([(part.name, 15, false), (Fmt.memory(part.bytes), 10, true), ("", 2, false), (part.explanation, 0, false)]))
        }
        print("\nGrootste gebruikers (per app)\n")
        printApps(apps, snapshot: snapshot, partsPerApp: 3, processDetails: false)
    }

    static func cpu(_ options: Options) async {
        let snapshot = await measure(options.seconds)
        let cpu = snapshot.cpu
        let apps = Array(snapshot.groups.sorted { $0.cpu > $1.cpu }.prefix(options.limit ?? 10))
        if options.json {
            output(CPUReportJSON(date: snapshot.date, seconds: options.seconds, cpu: CPUJSON(snapshot),
                                 apps: apps.map { AppJSON($0, cores: cpu.coreCount, withProcesses: false) }))
            return
        }
        print("\(header(snapshot.date)) · gemeten over \(Fmt.number(options.seconds, digits: 1)) s\n")
        print("CPU: \(Fmt.percent(cpu.total)) van \(cpu.coreCount) kernen (\(Assessment.cpu(cpu.total).label))")
        let efficiency = cpu.cores.prefix(cpu.efficiencyCount).map { Fmt.percent($0) }
        let performance = cpu.cores.dropFirst(cpu.efficiencyCount).map { Fmt.percent($0) }
        print("Performancekernen: \(performance.joined(separator: " "))")
        if !efficiency.isEmpty { print("Efficiencykernen:  \(efficiency.joined(separator: " "))") }
        print("\nZwaarste apps (CPU als deel van de hele Mac)\n")
        printApps(apps, snapshot: snapshot, partsPerApp: 3, processDetails: false)
        printRest(Array(snapshot.groups.sorted { $0.cpu > $1.cpu }.dropFirst(apps.count)), snapshot: snapshot)
        printUnattributed(snapshot)
    }

    static func processes(_ options: Options) async {
        let snapshot = await measure(options.seconds)
        var apps = costOrder(snapshot)
        if let search = options.search {
            apps = apps.compactMap { narrow($0, to: search) }
            if let limit = options.limit { apps = Array(apps.prefix(limit)) }
        } else {
            apps = Array(apps.prefix(options.limit ?? 10))
        }
        if options.json {
            output(ProcessesJSON(date: snapshot.date, apps: apps.map { AppJSON($0, cores: snapshot.cpu.coreCount, withProcesses: true) }))
            return
        }
        print("\(header(snapshot.date))\n")
        if apps.isEmpty {
            print("Geen processen gevonden\(options.search.map { " voor \"\($0)\"" } ?? "").")
            return
        }
        printApps(apps, snapshot: snapshot, partsPerApp: nil, processDetails: true)
    }

    static func sessions(_ options: Options) async {
        let snapshot = await measure(options.seconds)
        var groups = snapshot.sessionGroups.sorted { ($0.memory, $0.cpu) > ($1.memory, $1.cpu) }
        if let search = options.search { groups = groups.compactMap { narrow($0, to: search) } }
        if let limit = options.limit { groups = Array(groups.prefix(limit)) }
        if options.json {
            output(ProcessesJSON(date: snapshot.date, apps: groups.map { AppJSON($0, cores: snapshot.cpu.coreCount, withProcesses: true) }))
            return
        }
        print("\(header(snapshot.date))\n")
        if groups.isEmpty {
            print("Geen processen van Claude-sessies of Codex-gesprekken gevonden.")
            return
        }
        print("Per sessie: alles wat een Claude-sessie of Codex-gesprek gestart heeft\n")
        printApps(groups, snapshot: snapshot, partsPerApp: nil, processDetails: false)
    }

    static func disk(_ options: Options) {
        var scan = DiskScanner.loadCache()
        if options.rescan || scan == nil {
            FileHandle.standardError.write(Data("Schijf tellen, dat duurt een paar minuten…\n".utf8))
            let result = DiskScanner.scan(counter: ScanCounter())
            DiskScanner.saveCache(result)
            scan = result
        }
        let volume = DiskScanner.volume()
        guard let scan else { return }
        if options.json {
            output(DiskJSON(volume: volume, scan: scan))
            return
        }
        let categories = DiskJSON.categories(volume: volume, scan: scan)
        print("Schijf \(volume.name): \(Fmt.disk(volume.used)) gebruikt, \(Fmt.disk(volume.available)) vrij van \(Fmt.disk(volume.total)) (\(Assessment.disk(volume).label))")
        print("Geteld: \(when(scan.date))\n")
        for group in DiskGroup.allCases {
            let items = categories.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
            guard !items.isEmpty else { continue }
            print("\(group.title): \(Fmt.disk(items.reduce(0) { $0 + $1.bytes }))")
            for item in items where item.bytes >= 1_000_000_000 {
                let cleanable = scan.cleanup.filter { $0.category == item.key }.reduce(0) { $0 + $1.bytes }
                print("  " + row([(item.name, 32, false), (Fmt.disk(item.bytes), 9, true)])
                      + (cleanable > 0 ? "  waarvan \(Fmt.disk(cleanable)) op te ruimen" : ""))
                for folder in (scan.folders?[item.key] ?? []).prefix(3) {
                    print("      " + row([(home(folder.path), 44, false), (Fmt.disk(folder.bytes), 9, true)]))
                }
            }
        }
        let total = scan.cleanup.reduce(0) { $0 + $1.bytes }
        print("\nOp te ruimen: \(Fmt.disk(total)), daarna \(Fmt.disk(volume.available + total)) vrij\n")
        for item in scan.cleanup {
            print("  " + row([(item.name, 48, false), (Fmt.disk(item.bytes), 9, true)]))
            print("      \(item.why)")
            switch item.action {
            case .trash(let paths):
                if let first = paths.first { print("      \(paths.count) onderdelen, bijvoorbeeld \(home(first))") }
            case .command(let command):
                print("      opdracht: \(command)")
            }
        }
    }

    // MARK: Tekst

    static func printApps(_ apps: [AppGroup], snapshot: Snapshot, partsPerApp: Int?, processDetails: Bool) {
        let cores = Double(snapshot.cpu.coreCount)
        print(row([("App", 34, false), ("Proc", 5, true), ("Geheugen", 10, true), ("CPU", 8, true), ("Kernen", 8, true), ("", 2, false), ("Werkmap", 0, false)]))
        for group in apps {
            let parts = parts(group)
            let directories = Set(group.processes.compactMap(directory))
            let sharedDirectory = directories.count == 1 ? home(directories.first!) : (directories.count > 1 ? "\(directories.count) verschillende" : "")
            print(row([(group.name, 34, false), ("\(group.processes.count)", 5, true), (Fmt.memory(group.memory), 10, true),
                       (Fmt.percent(group.cpu / cores, digits: 1), 8, true), (Fmt.cores(group.cpu), 8, true), ("", 2, false), (sharedDirectory, 0, false)]))
            guard parts.count > 1 || processDetails else { continue }
            let shown = partsPerApp.map { Array(parts.prefix($0)) } ?? parts
            for part in shown {
                if parts.count > 1 {
                    print(row([("  " + part.name, 34, false), ("\(part.processes.count)", 5, true), (Fmt.memory(part.memory), 10, true),
                               (Fmt.percent(part.cpu / cores, digits: 1), 8, true), (Fmt.cores(part.cpu), 8, true), ("", 2, false),
                               (place(part.directory, part.session), 0, false)]))
                }
                if processDetails {
                    for process in part.processes {
                        let started = process.started.map { "gestart \(when($0))" } ?? ""
                        print("      pid \(process.pid)  \(Fmt.memory(process.memory))  \(Fmt.cores(process.cpu)) kernen  \(started)")
                        if let directory = directory(process) { print("        werkmap:  \(home(directory))") }
                        if let session = process.session { print("        sessie:   \(session.agent.name) · \(session.title)\(session.id.map { " (\($0))" } ?? "")") }
                        print("        opdracht: \(home(process.command ?? process.path))")
                    }
                }
            }
            if shown.count < parts.count {
                print("    en \(parts.count - shown.count) meer")
            }
        }
    }

    static func printRest(_ rest: [AppGroup], snapshot: Snapshot) {
        guard !rest.isEmpty else { return }
        let cpu = rest.reduce(0) { $0 + $1.cpu }
        print(row([("Alle andere apps (\(rest.count))", 34, false), ("\(rest.reduce(0) { $0 + $1.processes.count })", 5, true),
                   (Fmt.memory(rest.reduce(UInt64(0)) { $0 + $1.memory }), 10, true),
                   (Fmt.percent(cpu / Double(snapshot.cpu.coreCount), digits: 1), 8, true), (Fmt.cores(cpu), 8, true)]))
    }

    static func printUnattributed(_ snapshot: Snapshot) {
        let cores = snapshot.unattributedCores
        guard cores >= 0.3 else { return }
        print(row([("Kort draaiende processen en kernel", 34, false), ("", 5, true), ("", 10, true),
                   (Fmt.percent(cores / Double(snapshot.cpu.coreCount), digits: 1), 8, true), (Fmt.cores(cores), 8, true)]))
    }

    static func header(_ date: Date) -> String {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        let chip = Sampler.sysctlString("machdep.cpu.brand_string") ?? "Mac"
        return "Meter · \(when(date)) · \(name) (\(chip), \(Fmt.memory(ProcessInfo.processInfo.physicalMemory)))"
    }

    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "vandaag \(Fmt.time(date))"
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Fmt.locale))
    }

    static func home(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// Kolommen met een vaste breedte; breedte 0 is de rest van de regel.
    static func row(_ columns: [(String, Int, Bool)]) -> String {
        columns.map { text, width, right in
            guard width > 0 else { return text }
            let clipped = text.count > width ? String(text.prefix(width - 1)) + "…" : text
            let padding = String(repeating: " ", count: max(0, width - clipped.count))
            return right ? padding + clipped + " " : clipped + padding + " "
        }.joined()
    }

    static func row(_ columns: [(String, Int)]) -> String {
        row(columns.map { ($0.0, $0.1, false) })
    }

    static func fail(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n\n\(usage)\n".utf8))
    }

    static func output<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }
}

// MARK: JSON

struct MemoryJSON: Encodable {
    let totalBytes, usedBytes, availableBytes, appsBytes, compressedBytes, compressedOriginalBytes: UInt64
    let wiredBytes, cacheBytes, freeBytes, swapUsedBytes: UInt64
    let pressure: String
    let pressurePercent: Double

    init(_ memory: MemorySnapshot) {
        totalBytes = memory.total
        usedBytes = memory.used
        availableBytes = memory.available
        appsBytes = memory.apps
        compressedBytes = memory.compressed
        compressedOriginalBytes = memory.compressedOriginal
        wiredBytes = memory.wired
        cacheBytes = memory.cache
        freeBytes = memory.free
        swapUsedBytes = memory.swapUsed
        pressure = switch memory.pressure {
        case .normal: "normal"
        case .warning: "warning"
        case .critical: "critical"
        }
        pressurePercent = memory.pressurePercent
    }
}

struct CPUJSON: Encodable {
    /// 0...1 van de hele Mac.
    let total: Double
    let performanceCores: [Double]
    let efficiencyCores: [Double]
    /// Kernen die bij geen zichtbaar proces horen: kort draaiende processen en de kernel.
    let unattributedCores: Double

    init(_ snapshot: Snapshot) {
        let cpu = snapshot.cpu
        unattributedCores = snapshot.unattributedCores
        total = cpu.total
        efficiencyCores = Array(cpu.cores.prefix(cpu.efficiencyCount))
        performanceCores = Array(cpu.cores.dropFirst(cpu.efficiencyCount))
    }
}

struct ProcessJSON: Encodable {
    let pid, parent: Int32
    let name, path: String
    let command, workingDirectory: String?
    let started: Date?
    let session: SessionJSON?
    let memoryBytes: UInt64
    let cpuCores: Double

    init(_ process: ProcessRow) {
        pid = process.pid
        parent = process.parent
        name = process.name
        path = process.path
        command = process.command
        workingDirectory = CLI.directory(process)
        started = process.started
        session = process.session.map(SessionJSON.init)
        memoryBytes = process.memory
        cpuCores = process.cpu
    }
}

struct PartJSON: Encodable {
    let name: String
    let workingDirectory: String?
    let session: SessionJSON?
    let processCount: Int
    let memoryBytes: UInt64
    let cpuCores: Double
    let pids: [Int32]
    let processes: [ProcessJSON]?
}

struct AppJSON: Encodable {
    let name: String
    let bundlePath: String?
    let processCount: Int
    let memoryBytes: UInt64
    let cpuCores: Double
    /// Deel van de hele Mac, 0...1.
    let cpuShare: Double
    let parts: [PartJSON]

    init(_ group: AppGroup, cores: Int, withProcesses: Bool) {
        name = group.name
        bundlePath = group.bundlePath
        processCount = group.processes.count
        memoryBytes = group.memory
        cpuCores = group.cpu
        cpuShare = group.cpu / Double(max(cores, 1))
        parts = CLI.parts(group).map { part in
            PartJSON(name: part.name, workingDirectory: part.directory, session: part.session.map(SessionJSON.init), processCount: part.processes.count,
                     memoryBytes: part.memory, cpuCores: part.cpu, pids: part.processes.map(\.pid),
                     processes: withProcesses ? part.processes.map(ProcessJSON.init) : nil)
        }
    }
}

struct DiskJSON: Encodable {
    struct Category: Encodable {
        let key, name: String
        let group: DiskGroup
        let bytes: UInt64
        let cleanableBytes: UInt64
        /// De grootste mappen in deze categorie.
        let folders: [FolderSize]
    }

    struct Cleanup: Encodable {
        let id, name, why, category: String
        let bytes: UInt64
        let trashPaths: [String]?
        let command: String?
    }

    let name: String
    let totalBytes, usedBytes, availableBytes: UInt64
    let scannedAt: Date?
    let categories: [Category]
    let cleanup: [Cleanup]

    init(volume: VolumeInfo, scan: DiskScan?) {
        name = volume.name
        totalBytes = volume.total
        usedBytes = volume.used
        availableBytes = volume.available
        scannedAt = scan?.date
        categories = scan.map { DiskJSON.categories(volume: volume, scan: $0) } ?? []
        cleanup = scan?.cleanup.map { item in
            switch item.action {
            case .trash(let paths):
                Cleanup(id: item.id, name: item.name, why: item.why, category: item.category, bytes: item.bytes, trashPaths: paths, command: nil)
            case .command(let command):
                Cleanup(id: item.id, name: item.name, why: item.why, category: item.category, bytes: item.bytes, trashPaths: nil, command: command)
            }
        } ?? []
    }

    /// De getelde mappen plus Systeemdata: wat gebruikt is maar nergens bij een map hoort.
    static func categories(volume: VolumeInfo, scan: DiskScan) -> [Category] {
        let counted = scan.categories.reduce(0) { $0 + $1.bytes }
        let system = volume.used > counted ? volume.used - counted : 0
        let all = scan.categories + [DiskCategory(key: "system", name: "Systeemdata", group: .system, bytes: system)]
        return all.map { category in
            Category(key: category.key, name: category.name, group: category.group, bytes: category.bytes,
                     cleanableBytes: scan.cleanup.filter { $0.category == category.key }.reduce(0) { $0 + $1.bytes },
                     folders: scan.folders?[category.key] ?? [])
        }
    }
}

struct OverviewJSON: Encodable {
    let date: Date
    let verdict: String
    let memory: MemoryJSON
    let cpu: CPUJSON
    let disk: DiskJSON
    let apps: [AppJSON]
}

struct MemoryReportJSON: Encodable {
    let date: Date
    let memory: MemoryJSON
    let apps: [AppJSON]
}

struct CPUReportJSON: Encodable {
    let date: Date
    let seconds: Double
    let cpu: CPUJSON
    let apps: [AppJSON]
}

struct ProcessesJSON: Encodable {
    let date: Date
    let apps: [AppJSON]
}

struct SessionJSON: Encodable {
    let agent: Agent
    let id: String?
    let title: String

    init(_ session: AgentSession) {
        agent = session.agent
        id = session.id
        title = session.title
    }
}
