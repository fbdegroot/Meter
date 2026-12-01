import Darwin
import Foundation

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
    let session: ClaudeSession?
    let memory: UInt64
    /// Aantal kernen: 1,0 is één volle kern.
    let cpu: Double

    var id: Int32 { pid }
}

struct ClaudeSession: Sendable, Hashable {
    /// `local_…` bij een sessie uit de Claude-app; leeg bij Claude Code in een terminal.
    let id: String?
    let title: String

    /// Opent de sessie in de Claude-app.
    var link: URL? { id.flatMap { URL(string: "claude://claude.ai/epitaxy/\($0)") } }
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

struct Snapshot: Sendable {
    let date: Date
    let memory: MemorySnapshot
    let cpu: CPUSnapshot
    let groups: [AppGroup]

    var processCount: Int { groups.reduce(0) { $0 + $1.processes.count } }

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
    private var lastTitleScan = Date.distantPast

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
                session: owningSession(fields.pid, parents: parents, claudes: claudes),
                memory: footprint(fields.pid) ?? fields.rss * 1024,
                cpu: cpu
            )
            groups[identity.name, default: AppGroup(
                id: identity.name,
                name: identity.name,
                iconPath: identity.icon,
                bundlePath: identity.bundle
            )].add(row)
        }

        previousTimes = times
        commandCache = commandCache.filter { times[$0.key] != nil }
        detailsCache = detailsCache.filter { times[$0.key] != nil }
        sessionIDs = sessionIDs.filter { times[$0.key] != nil }
        return groups.values.sorted { $0.memory > $1.memory }
    }

    // MARK: Claude-sessies

    /// Loopt de ouders af tot een `claude`-proces; dat proces weet in zijn omgeving bij welke sessie het hoort.
    private func owningSession(_ pid: Int32, parents: [Int32: Int32], claudes: Set<Int32>) -> ClaudeSession? {
        var current = pid
        for _ in 0..<40 {
            if claudes.contains(current) { return session(ofClaude: current) }
            guard let parent = parents[current], parent > 1 else { return nil }
            current = parent
        }
        return nil
    }

    private func session(ofClaude pid: Int32) -> ClaudeSession {
        if sessionIDs[pid] == nil {
            let environment = Sampler.environment(of: pid, keys: ["CLAUDE_CODE_HOST_SESSION_ID", "CLAUDE_CODE_SESSION_NAME"])
            sessionIDs[pid] = (environment["CLAUDE_CODE_HOST_SESSION_ID"], environment["CLAUDE_CODE_SESSION_NAME"])
        }
        let (id, name) = sessionIDs[pid] ?? (nil, nil)
        guard let id else { return ClaudeSession(id: nil, title: name ?? "Claude Code in Terminal") }
        if sessionTitles[id] == nil, Date().timeIntervalSince(lastTitleScan) > 5 {
            scanSessionTitles()
        }
        return ClaudeSession(id: id, title: sessionTitles[id] ?? name ?? id)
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
