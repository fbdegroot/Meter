import Charts
import SwiftUI

struct OverviewView: View {
    @Binding var screen: Screen?
    let search: String
    @Environment(Monitor.self) private var monitor
    @Environment(DiskModel.self) private var disk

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
                        Button { screen = .memory } label: { MemoryCard(memory: snapshot.memory, top: snapshot.groups.first) }
                        Button { screen = .cpu } label: {
                            CPUCard(cpu: snapshot.cpu, top: topCPU, samples: monitor.recent.suffix(300))
                        }
                        Button { screen = .disk } label: { DiskCard() }
                    }
                    .buttonStyle(.plain)
                }

                CostTable(groups: costRows(snapshot), totalCores: cores)
            }
        } else {
            ProgressView("Eerste meting…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func costRows(_ snapshot: Snapshot) -> [AppGroup] {
        let total = Double(max(snapshot.memory.total, 1))
        let cores = Double(snapshot.cpu.coreCount)
        let filtered = snapshot.groups.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return Array(filtered.sorted {
            Double($0.memory) / total + $0.cpu / cores > Double($1.memory) / total + $1.cpu / cores
        }.prefix(8))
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
    let top: AppGroup?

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
            Footnote(text: Assessment.memoryNote(memory, top: top))
        }
        .card(padding: 18)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }
}

struct CPUCard: View {
    let cpu: CPUSnapshot
    let top: AppGroup?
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
            Footnote(text: Assessment.cpuNote(top: top, cores: cpu.coreCount, total: cpu.total))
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
                StackedBar(segments: DiskGroup.allCases.map {
                    Segment(id: $0.rawValue, value: Double(disk.total(of: $0)), color: $0.color)
                } + [Segment(id: "free", value: Double(volume.available), color: Palette.free)])
                VStack(spacing: 3) {
                    ForEach(DiskGroup.allCases, id: \.self) { group in
                        LegendRow(color: group.color, name: group.title, value: Fmt.disk(disk.total(of: group)))
                    }
                }
            } else {
                StackedBar(segments: [
                    Segment(id: "used", value: Double(volume.used), color: Palette.navy),
                    Segment(id: "free", value: Double(volume.available), color: Palette.free),
                ])
            }
            Spacer(minLength: 0)
            Footnote(text: note)
        }
        .card(padding: 18)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }

    private var note: AttributedString {
        if disk.scan == nil {
            return AttributedString("Bezig met tellen: \(Fmt.disk(disk.scannedBytes)) tot nu toe.")
        }
        if disk.cleanable > 1_000_000_000 {
            return AttributedString(bold: "Ongeveer **\(Fmt.disk(disk.cleanable))** kun je waarschijnlijk zonder gevolgen opruimen.")
        }
        return AttributedString("Er is weinig dat zonder meer weg kan.")
    }
}

struct CostTable: View {
    let groups: [AppGroup]
    let totalCores: Int

    var body: some View {
        let maxMemory = Double(groups.map(\.memory).max() ?? 1)
        let maxCPU = max(groups.map(\.cpu).max() ?? 0, 0.01)
        VStack(spacing: 0) {
            CardTitle(title: "Wat het meest kost", detail: "Per app, alle hulpprocessen opgeteld")
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
            HStack(spacing: 16) {
                Text("App").frame(maxWidth: .infinity, alignment: .leading)
                Text("Processen").frame(width: 80, alignment: .trailing)
                Text("Geheugen").frame(width: 230, alignment: .leading)
                Text("CPU, deel van je Mac").frame(width: 230, alignment: .leading)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            ForEach(groups) { group in
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(spacing: 16) {
                    HStack(spacing: 10) {
                        AppIcon(path: group.iconPath, size: 18)
                        Text(group.name).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                        if let summary = group.summary {
                            Text(summary)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(summary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(group.processes.count)")
                        .foregroundStyle(.secondary)
                        .frame(width: 80, alignment: .trailing)
                    BarCell(value: Fmt.memory(group.memory), fraction: Double(group.memory) / maxMemory, color: Palette.blue)
                        .frame(width: 230)
                    BarCell(value: Fmt.percent(group.cpu / Double(totalCores), digits: 1), fraction: group.cpu / maxCPU, color: Palette.orange)
                        .frame(width: 230)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.horizontal, 20)
                .frame(height: 34)
            }
        }
        .card(padding: 0)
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

extension DiskGroup {
    var color: Color {
        switch self {
        case .development: Palette.navy
        case .files: Color.adaptive(0x5E6880, 0x7E89A3)
        case .system: Color.adaptive(0xA4ABBA, 0x4E5465)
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
