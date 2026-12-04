import Charts
import SwiftUI

struct OverviewView: View {
    @Binding var screen: Screen?
    let search: String
    @Environment(Monitor.self) private var monitor
    @Environment(DiskModel.self) private var disk
    /// De apps die bij de vorige meting in de lijst stonden.
    @State private var shown: Set<String> = []
    @AppStorage("costMode") private var costMode: CostMode = .app

    var body: some View {
        if let snapshot = monitor.snapshot {
            let cores = snapshot.cpu.coreCount
            let topCPU = snapshot.groups.max { $0.cpu < $1.cpu }
            Page {
                PageHeader(
                    title: "Overzicht",
                    subtitle: Assessment.verdict(
                        memory: snapshot.memory,
                        cpu: monitor.averageCPU(lastSeconds: 30),
                        topCPU: topCPU,
                        cores: cores,
                        volume: disk.volume
                    )
                ) {
                    Text("Bijgewerkt \(Fmt.time(snapshot.date)) · elke 2 seconden")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Grid(horizontalSpacing: 16) {
                    GridRow {
                        Button { screen = .memory } label: { MemoryCard(memory: snapshot.memory) }
                        Button { screen = .cpu } label: {
                            CPUCard(cpu: snapshot.cpu, samples: monitor.recent.suffix(300))
                        }
                        Button { screen = .disk } label: { DiskCard() }
                    }
                    .buttonStyle(.plain)
                }

                CostTable(groups: costRows(snapshot), totalCores: cores, totalMemory: snapshot.memory.total,
                          unattributedCores: snapshot.unattributedCores, mode: $costMode)
                    .onChange(of: snapshot.date) { shown = Set(costRows(snapshot).prefix(8).map(\.id)) }
            }
        } else {
            ProgressView("Eerste meting…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func costRows(_ snapshot: Snapshot) -> [AppGroup] {
        let total = Double(max(snapshot.memory.total, 1))
        let cores = Double(snapshot.cpu.coreCount)
        let source = costMode == .app ? snapshot.groups : snapshot.sessionGroups
        let filtered = source.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        // CPU gemiddeld over een minuut, en een voorsprong voor wat al in de lijst stond: anders wisselen apps rond
        // de achtste plaats elke twee seconden, en verdwijnt een opengeklapte rij met ze mee.
        func score(_ group: AppGroup) -> Double {
            // Het gemiddelde over een minuut is er per app; per sessie geldt het moment zelf.
            let cpu = costMode == .app ? (monitor.averageShare(of: group.name) ?? group.cpu / cores) : group.cpu / cores
            let base = Double(group.memory) / total + cpu
            return shown.contains(group.id) ? base * 1.3 : base
        }
        // Allemaal, gesorteerd: de tabel toont de eerste acht en telt de rest op in één rij.
        return filtered.sorted { score($0) > score($1) }
    }
}

private struct CardHeader: View {
    let title: String
    let level: Level
    let status: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            StatusPill(level: level, text: status)
        }
    }
}

private struct BigNumber: View {
    let value: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(value)
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.6)
                .monospacedDigit()
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }
}

struct MemoryCard: View {
    let memory: MemorySnapshot

    var body: some View {
        let status = Assessment.memory(memory)
        VStack(alignment: .leading, spacing: 11) {
            CardHeader(title: "Geheugen", level: status.level, status: status.label)
            BigNumber(value: Fmt.memory(memory.used), detail: "van \(Fmt.memory(memory.total)) in gebruik")
            StackedBar(segments: memory.parts.map { Segment(id: $0.id, value: Double($0.bytes), color: $0.color) })
            VStack(spacing: 3) {
                ForEach(memory.parts.filter { $0.id != "free" }) { part in
                    LegendRow(color: part.color, name: part.name, value: Fmt.memory(part.bytes))
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 18)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }
}

struct CPUCard: View {
    let cpu: CPUSnapshot
    let samples: ArraySlice<Sample>

    var body: some View {
        let status = Assessment.cpu(cpu.total)
        VStack(alignment: .leading, spacing: 11) {
            CardHeader(title: "CPU", level: status.level, status: status.label)
            BigNumber(value: Fmt.percent(cpu.total), detail: "van \(cpu.coreCount) kernen")
            VStack(spacing: 4) {
                Chart(Array(samples)) { sample in
                    AreaMark(x: .value("Tijd", sample.date), y: .value("CPU", sample.cpu))
                        .foregroundStyle(Palette.orangeSoft)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Tijd", sample.date), y: .value("CPU", sample.cpu))
                        .foregroundStyle(Palette.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.75, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: 0...1)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 64)
                HStack {
                    Text("10 min geleden")
                    Spacer()
                    Text("nu")
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .card(padding: 18)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }
}

struct DiskCard: View {
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let volume = disk.volume
        let status = Assessment.disk(volume)
        VStack(alignment: .leading, spacing: 11) {
            CardHeader(title: "Schijfruimte", level: status.level, status: status.label)
            BigNumber(value: Fmt.disk(volume.available), detail: "vrij van \(Fmt.disk(volume.total))")
            if disk.scan != nil {
                // De drie grootste soorten; de rest past niet op de kaart.
                let buckets = DiskBucket.allCases.filter { disk.total(of: $0) > 0 }
                StackedBar(segments: buckets.map {
                    Segment(id: $0.rawValue, value: Double(disk.total(of: $0)), color: $0.color)
                } + [Segment(id: "free", value: Double(volume.available), color: Palette.free)])
                VStack(spacing: 3) {
                    ForEach(buckets.sorted { disk.total(of: $0) > disk.total(of: $1) }.prefix(3), id: \.self) { bucket in
                        LegendRow(color: bucket.color, name: bucket.title, value: Fmt.disk(disk.total(of: bucket)))
                    }
                }
            } else {
                StackedBar(segments: [
                    Segment(id: "used", value: Double(volume.used), color: Palette.navy),
                    Segment(id: "free", value: Double(volume.available), color: Palette.free),
                ])
            }
            Spacer(minLength: 0)
        }
        .card(padding: 18)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }
}

struct CostTable: View {
    let groups: [AppGroup]
    let totalCores: Int
    let totalMemory: UInt64
    let unattributedCores: Double
    @Binding var mode: CostMode
    @State private var expanded = Set<String>()

    /// Per app de acht grootste, de rest opgeteld. Per sessie alle sessies: een Codex-gesprek dat een paar
    /// kleine commando's draait zou anders altijd onder "alle andere sessies" verdwijnen.
    private var visibleCount: Int { mode == .app ? 8 : groups.count }

    /// Processen van één app, samengenomen per naam en werkmap.
    struct Part: Identifiable {
        let id: String
        let name: String
        let directory: String?
        let session: AgentSession?
        let count: Int
        let memory: UInt64
        let cpu: Double
    }

    static func parts(of group: AppGroup) -> [Part] {
        let grouped = Dictionary(grouping: group.processes) { process in
            let directory = process.workingDirectory.flatMap { $0 == "/" ? nil : $0 }
            return "\(process.name)|\(directory ?? "")|\(process.session?.id ?? process.session?.title ?? "")"
        }
        return grouped.map { key, processes in
            let directory = processes[0].workingDirectory.flatMap { $0 == "/" ? nil : $0 }
            return Part(
                id: "\(group.id)|\(key)",
                name: processes[0].name,
                directory: directory?.abbreviatingHome,
                session: processes[0].session,
                count: processes.count,
                memory: processes.reduce(0) { $0 + $1.memory },
                cpu: processes.reduce(0) { $0 + $1.cpu }
            )
        }
        // Op geheugen: dat verandert langzaam, dus de rijen springen niet heen en weer.
        .sorted { ($0.memory, $0.id) > ($1.memory, $1.id) }
    }

    var body: some View {
        // Balken op een vaste schaal: vol is al het geheugen of de hele CPU, niet de grootste in de lijst.
        let maxMemory = Double(max(totalMemory, 1)); let maxCPU = Double(max(totalCores, 1))
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text("Wat het meest kost").font(.system(size: 15, weight: .semibold))
                Picker("Groeperen", selection: $mode) {
                    ForEach(CostMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 12)
                Text(mode == .app
                     ? "Alle hulpprocessen opgeteld. Klik op een app om hem uit te splitsen."
                     : "Alles wat een Claude-sessie of Codex-gesprek startte. Klik om de processen te zien.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
            HStack(spacing: 16) {
                Text(mode == .app ? "App" : "Sessie").frame(maxWidth: .infinity, alignment: .leading)
                if mode == .app { Text("Sessie").frame(width: Self.sessionWidth, alignment: .leading) }
                Text("Processen").frame(width: 80, alignment: .trailing)
                Text("Geheugen, deel van \(Fmt.memory(totalMemory))").frame(width: 190, alignment: .leading)
                Text("CPU, deel van je Mac").frame(width: 190, alignment: .leading)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            ForEach(Array(groups.prefix(visibleCount))) { group in
                let parts = Self.parts(of: group)
                let canExpand = parts.count > 1
                let isOpen = canExpand && expanded.contains(group.id)
                Rectangle().fill(Palette.divider).frame(height: 1)
                Button {
                    guard canExpand else { return }
                    withAnimation(.snappy(duration: 0.2)) {
                        if isOpen { expanded.remove(group.id) } else { expanded.insert(group.id) }
                    }
                } label: {
                    HStack(spacing: 16) {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                                .opacity(canExpand ? 1 : 0)
                                .frame(width: 10)
                            AppIcon(path: group.iconPath, size: 18)
                            Text(group.name).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                            if mode == .session, let link = Set(group.processes.compactMap(\.session)).first?.link {
                                // De sessie staat al in de eerste kolom; dit knopje opent hem in de app.
                                Link(destination: link) {
                                    Image(systemName: "arrow.up.forward.square")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Open de sessie \"\(group.name)\" in de app")
                            }
                            if let summary = group.summary {
                                Text(summary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        sessionCell(Set(group.processes.compactMap(\.session)))
                        Text("\(group.processes.count)")
                            .foregroundStyle(.secondary)
                            .frame(width: 80, alignment: .trailing)
                        BarCell(value: Fmt.memory(group.memory), fraction: Double(group.memory) / maxMemory, color: Palette.blue)
                            .frame(width: 190)
                        BarCell(value: Fmt.percent(group.cpu / Double(totalCores), digits: 1), fraction: group.cpu / maxCPU, color: Palette.orange)
                            .frame(width: 190)
                    }
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .padding(.horizontal, 20)
                    .frame(height: 34)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(canExpand ? (isOpen ? "Klap \(group.name) dicht" : "Splits \(group.name) uit") : "")

                if isOpen {
                    ForEach(parts) { part in
                        HStack(spacing: 16) {
                            HStack(spacing: 8) {
                                Text(part.name).lineLimit(1).layoutPriority(1)
                                if let directory = part.directory {
                                    Text(directory)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                        .help(directory)
                                }
                            }
                            .padding(.leading, 54)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            sessionCell(part.session.map { [$0] } ?? [])
                            Text("\(part.count)")
                                .foregroundStyle(.secondary)
                                .frame(width: 80, alignment: .trailing)
                            BarCell(value: Fmt.memory(part.memory), fraction: Double(part.memory) / maxMemory, color: Palette.blueMid)
                                .frame(width: 190)
                            BarCell(value: Fmt.percent(part.cpu / Double(totalCores), digits: 1), fraction: part.cpu / maxCPU, color: Palette.orange.opacity(0.6))
                                .frame(width: 190)
                        }
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .padding(.horizontal, 20)
                        .frame(height: 28)
                        .background(Palette.track.opacity(0.35))
                    }
                }
            }
            let rest = groups.dropFirst(visibleCount)
            if !rest.isEmpty {
                let restMemory = rest.reduce(UInt64(0)) { $0 + $1.memory }
                let restCPU = rest.reduce(0) { $0 + $1.cpu }
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 10)
                        Image(systemName: "square.stack")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(mode == .app ? "Alle andere apps" : "Alle andere sessies").fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                        Text(mode == .app ? "\(rest.count) apps, samen" : "\(rest.count) sessies, samen")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if mode == .app { Color.clear.frame(width: Self.sessionWidth, height: 1) }
                    Text("\(rest.reduce(0) { $0 + $1.processes.count })")
                        .foregroundStyle(.secondary)
                        .frame(width: 80, alignment: .trailing)
                    BarCell(value: Fmt.memory(restMemory), fraction: Double(restMemory) / maxMemory, color: Palette.gray)
                        .frame(width: 190)
                    BarCell(value: Fmt.percent(restCPU / Double(totalCores), digits: 1), fraction: restCPU / maxCPU, color: Palette.gray)
                        .frame(width: 190)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.horizontal, 20)
                .frame(height: 34)
            }
            if mode == .app, unattributedCores >= 0.3 {
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 10)
                        Image(systemName: "bolt.horizontal")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("Kort draaiende processen en kernel").fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                        Text("liepen korter dan 2 seconden, of zijn van macOS zelf")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if mode == .app { Color.clear.frame(width: Self.sessionWidth, height: 1) }
                    Text("").frame(width: 80)
                    Text("").frame(width: 190)
                    BarCell(value: Fmt.percent(unattributedCores / Double(totalCores), digits: 1),
                            fraction: unattributedCores / maxCPU, color: Palette.gray)
                        .frame(width: 190)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.horizontal, 20)
                .frame(height: 34)
                .help("CPU die bij geen zichtbaar proces hoort: processen die begonnen en stopten tussen twee metingen, en de kernel. Zo telt de lijst op tot het totaal.")
            }
        }
        .card(padding: 0)
    }

    static let sessionWidth: CGFloat = 200

    /// Eén sessie als klikbare naam; meerdere als aantal.
    /// Per sessie geen eigen kolom: de sessie staat dan al in de eerste.
    @ViewBuilder
    private func sessionCell(_ sessions: Set<AgentSession>) -> some View {
        if mode == .app {
        Group {
            if sessions.count == 1, let session = sessions.first {
                SessionBadge(session: session)
            } else if sessions.count > 1 {
                Text("\(sessions.count) sessies")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.sessionWidth, alignment: .leading)
        }
    }
}

struct BarCell: View {
    let value: String
    let fraction: Double
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(value).frame(width: 62, alignment: .leading)
            MeterBar(fraction: fraction, color: color)
        }
    }
}

struct MemoryPart: Identifiable {
    let id: String
    let name: String
    let bytes: UInt64
    let color: Color
    let explanation: String
}

extension MemorySnapshot {
    var parts: [MemoryPart] {
        [
            MemoryPart(id: "apps", name: "Apps", bytes: apps, color: Palette.blue,
                       explanation: "Wat je open apps op dit moment echt gebruiken."),
            MemoryPart(id: "compressed", name: "Gecomprimeerd", bytes: compressed, color: Palette.blueMid,
                       explanation: "\(Fmt.memory(compressedOriginal)) aan app-geheugen, samengeperst. Werkt prima, kost wat CPU."),
            MemoryPart(id: "wired", name: "Systeem", bytes: wired, color: Palette.navy,
                       explanation: "Vastgezet door macOS zelf. Komt nooit vrij."),
            MemoryPart(id: "cache", name: "Cache", bytes: cache, color: Palette.blueLight,
                       explanation: "Bestanden die je net gebruikte. Gaat weg zodra een app ruimte vraagt."),
            MemoryPart(id: "free", name: "Vrij", bytes: free, color: Palette.free,
                       explanation: "Helemaal ongebruikt. Weinig vrij is normaal: lege ruimte is verspilde ruimte."),
        ]
    }
}

/// De sessie van Claude of Codex die een proces startte; bij Claude opent een klik hem in de app.
struct SessionBadge: View {
    let session: AgentSession

    var body: some View {
        if let link = session.link {
            Link(destination: link) { label }
                .buttonStyle(.plain)
                .help("Gestart door de \(session.agent.name)-sessie \"\(session.title)\". Klik om hem te openen.")
        } else {
            label.help("Gestart door het \(session.agent.name)-gesprek \"\(session.title)\"")
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            AgentIcon(agent: session.agent, size: 14)
            Text(session.title)
                .lineLimit(1)
        }
        .font(.system(size: 12))
    }
}

/// Het echte icoon van de app achter een sessie: Claude (oranje) of ChatGPT, uit de geïnstalleerde app.
struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 14

    static func appPath(for agent: Agent) -> String {
        let candidates = agent == .claude
            ? ["/Applications/Claude.app"]
            : ["/Applications/ChatGPT.app", "/Applications/Codex.app"]
        return candidates.first { FileManager.default.fileExists(atPath: $0) } ?? candidates[0]
    }

    var body: some View {
        AppIcon(path: Self.appPath(for: agent), size: size)
    }
}
