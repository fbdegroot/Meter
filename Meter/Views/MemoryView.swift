import Charts
import SwiftUI

struct MemoryView: View {
    let period: Period
    let search: String
    @Environment(Monitor.self) private var monitor

    var body: some View {
        if let snapshot = monitor.snapshot {
            let memory = snapshot.memory
            let status = Assessment.memory(memory)
            Page {
                PageHeader(title: "Geheugen", subtitle: subtitle(memory)) {
                    HStack(spacing: 32) {
                        HeaderStat(label: "In gebruik", value: Fmt.memory(memory.used))
                        HeaderStat(label: "Beschikbaar", value: Fmt.memory(memory.available))
                        HeaderStat(label: "Swap", value: Fmt.memory(memory.swapUsed),
                                   tint: memory.swapUsed > 4 * 1_073_741_824 ? Palette.orangeText : .primary)
                        HeaderStat(label: "Totaal", value: Fmt.memory(memory.total))
                    }
                }

                VStack(alignment: .leading, spacing: 18) {
                    StackedBar(
                        segments: memory.parts.map { Segment(id: $0.id, value: Double($0.bytes), color: $0.color) },
                        height: 28, spacing: 3, radius: 8
                    )
                    Grid(alignment: .topLeading, horizontalSpacing: 24) {
                        GridRow {
                            ForEach(memory.parts) { part in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(part.color)
                                            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.08)) }
                                            .frame(width: 10, height: 10)
                                        Text(part.name).font(.system(size: 13, weight: .semibold))
                                    }
                                    Text(Fmt.memory(part.bytes))
                                        .font(.system(size: 22, weight: .bold))
                                        .monospacedDigit()
                                    Text(part.explanation)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .card(padding: 22)

                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Geheugendruk").font(.system(size: 15, weight: .semibold))
                            Spacer()
                            StatusPill(level: status.level, text: status.label)
                        }
                        Text("Hoe hard macOS moet werken om alles in het geheugen te houden. Hoger is krapper.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        PressureChart(samples: monitor.samples(for: period), color: status.level == .good ? Palette.blue : status.level.color)
                            .frame(height: 230)
                    }
                    .card()
                    .frame(maxWidth: .infinity)

                    TopMemoryList(groups: filtered(snapshot.groups), totalMemory: memory.total)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func subtitle(_ memory: MemorySnapshot) -> AttributedString {
        switch memory.pressure {
        case .normal: AttributedString("Druk normaal. Er hoeft niets dicht.")
        case .warning: AttributedString("Druk verhoogd. macOS moet geheugen samenpersen en naar de schijf schrijven.")
        case .critical: AttributedString(bold: "**Het geheugen is vol.** Sluit een van de grote apps hieronder.")
        }
    }

    private func filtered(_ groups: [AppGroup]) -> [AppGroup] {
        let matching = groups.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return Array(matching.prefix(10))
    }
}

struct PressureChart: View {
    let samples: [Sample]
    let color: Color

    var body: some View {
        Chart(samples) { sample in
            AreaMark(x: .value("Tijd", sample.date), y: .value("Druk", sample.pressure))
                .foregroundStyle(color.opacity(0.12))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Tijd", sample.date), y: .value("Druk", sample.pressure))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: 0...1)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 0.5, 1]) { value in
                AxisGridLine().foregroundStyle(Palette.divider)
                AxisValueLabel {
                    if let fraction = value.as(Double.self) { Text(Fmt.percent(fraction)) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
    }
}

struct TopMemoryList: View {
    let groups: [AppGroup]
    let totalMemory: UInt64

    var body: some View {
        // Vaste schaal: een volle balk is al het geheugen van de Mac.
        let maxMemory = Double(max(totalMemory, 1))
        VStack(spacing: 0) {
            CardTitle(title: "Grootste gebruikers", detail: "Per app")
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)
            ForEach(groups) { group in
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(spacing: 12) {
                    AppIcon(path: group.iconPath, size: 18)
                    Text(group.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .frame(width: 150, alignment: .leading)
                    MeterBar(fraction: Double(group.memory) / maxMemory, color: Palette.blue)
                    Text(Fmt.memory(group.memory))
                        .fontWeight(.medium)
                        .frame(width: 64, alignment: .trailing)
                    Text("\(group.processes.count) proc.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .trailing)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.horizontal, 20)
                .frame(height: 34)
            }
        }
        .padding(.bottom, 6)
        .card(padding: 0)
    }
}
