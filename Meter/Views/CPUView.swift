import Charts
import SwiftUI

struct CPUView: View {
    let period: Period
    let search: String
    @Environment(Monitor.self) private var monitor

    private struct StackPoint: Identifiable {
        let date: Date
        let series: String
        let value: Double
        var id: String { "\(series)-\(date.timeIntervalSince1970)" }
    }

    var body: some View {
        if let snapshot = monitor.snapshot {
            let samples = monitor.samples(for: period)
            let average = samples.isEmpty ? 0 : samples.reduce(0) { $0 + $1.cpu } / Double(samples.count)
            let peak = samples.max { $0.cpu < $1.cpu }
            let top = topApps(samples)
            let status = Assessment.cpu(snapshot.cpu.total)

            Page {
                PageHeader(title: "CPU", subtitle: subtitle(status.level, top: snapshot.groups.max { $0.cpu < $1.cpu })) {
                    HStack(spacing: 32) {
                        HeaderStat(label: "Nu", value: Fmt.percent(snapshot.cpu.total))
                        HeaderStat(label: "Gemiddeld", value: Fmt.percent(average))
                        HeaderStat(label: "Piek", value: Fmt.percent(peak?.cpu ?? 0), detail: peak.map { Fmt.time($0.date) })
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Wie gebruikte de CPU").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        HStack(spacing: 18) {
                            ForEach(Array(zip(seriesNames(top), seriesColors)), id: \.0) { name, color in
                                HStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
                                    Text(name)
                                }
                            }
                        }
                        .font(.system(size: 12))
                    }
                    Chart(points(samples, top: top)) { point in
                        AreaMark(
                            x: .value("Tijd", point.date),
                            y: .value("CPU", point.value),
                            stacking: .standard
                        )
                        .foregroundStyle(by: .value("App", point.series))
                        .interpolationMethod(.monotone)
                    }
                    .chartForegroundStyleScale(domain: seriesNames(top), range: seriesColors)
                    .chartLegend(.hidden)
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
                    .frame(height: 220)
                }
                .card()

                HStack(alignment: .top, spacing: 16) {
                    CoresCard(cpu: snapshot.cpu)
                        .frame(maxWidth: .infinity)
                    CPUAppsTable(snapshot: snapshot, samples: samples, search: search)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private let seriesColors: [Color] = [Palette.orange, Palette.blue, Palette.gray]

    private func seriesNames(_ top: [String]) -> [String] {
        top + ["Al het andere"]
    }

    private func subtitle(_ level: Level, top: AppGroup?) -> AttributedString {
        let topText = top.map { $0.cpu >= 0.8 ? ", vooral door **\($0.name)**" : "" } ?? ""
        switch level {
        case .good: return AttributedString(bold: "Rustig\(topText). Je Mac heeft ruimte genoeg.")
        case .attention: return AttributedString(bold: "Druk bezig\(topText). Je Mac heeft nog ruimte over.")
        case .alarm: return AttributedString(bold: "Vol belast\(topText). Andere apps kunnen trager worden.")
        }
    }

    /// De twee apps die in deze periode het meest deden.
    private func topApps(_ samples: [Sample]) -> [String] {
        var sums: [String: Double] = [:]
        for sample in samples {
            for (name, value) in sample.apps { sums[name, default: 0] += value }
        }
        return sums.sorted { $0.value > $1.value }.prefix(2).filter { $0.value > 0 }.map(\.key)
    }

    private func points(_ samples: [Sample], top: [String]) -> [StackPoint] {
        var points: [StackPoint] = []
        points.reserveCapacity(samples.count * (top.count + 1))
        for sample in samples {
            var rest = sample.cpu
            for name in top {
                let value = min(sample.apps[name] ?? 0, rest)
                points.append(StackPoint(date: sample.date, series: name, value: value))
                rest -= value
            }
            points.append(StackPoint(date: sample.date, series: "Al het andere", value: max(0, rest)))
        }
        return points
    }
}

struct CoresCard: View {
    let cpu: CPUSnapshot

    var body: some View {
        // Op Apple silicon komen de efficiencykernen eerst.
        let efficiency = Array(cpu.cores.prefix(cpu.efficiencyCount))
        let performance = Array(cpu.cores.dropFirst(cpu.efficiencyCount))
        VStack(alignment: .leading, spacing: 14) {
            CardTitle(title: "Kernen", detail: "Nu")
            CoreGroup(values: performance, color: Palette.blue,
                      title: "\(performance.count) performancekernen", detail: "zwaar werk")
                .frame(height: 120)
            if !efficiency.isEmpty {
                CoreGroup(values: efficiency, color: Palette.blueMid,
                          title: "\(efficiency.count) efficiencykernen", detail: "achtergrond")
                    .frame(height: 120)
            }
        }
        .card()
    }
}

private struct CoreGroup: View {
    let values: [Double]
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(values.indices, id: \.self) { index in
                    GeometryReader { geometry in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                                .fill(color)
                                .frame(height: geometry.size.height * min(max(values[index], 0), 1))
                        }
                        .frame(maxWidth: .infinity)
                        .background(Palette.track, in: .rect(cornerRadius: 5))
                        .clipShape(.rect(cornerRadius: 5))
                    }
                    .help(Fmt.percent(values[index]))
                }
            }
            (Text(title).fontWeight(.semibold).foregroundStyle(.primary) + Text(" · \(detail)").foregroundStyle(.secondary))
                .font(.system(size: 12))
                .lineLimit(1)
        }
    }
}

struct CPUAppsTable: View {
    let snapshot: Snapshot
    let samples: [Sample]
    let search: String

    var body: some View {
        let cores = Double(snapshot.cpu.coreCount)
        let sorted = snapshot.groups
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { $0.cpu > $1.cpu }
        let shown = Array(sorted.prefix(7))
        let rest = sorted.dropFirst(7)
        VStack(spacing: 0) {
            CardTitle(title: "Zwaarste apps", detail: "Deel van je hele Mac")
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)
            row(name: "App", now: "Nu", average: "Gemiddeld", cores: "Kernen", header: true)
            ForEach(shown) { group in
                Rectangle().fill(Palette.divider).frame(height: 1)
                row(icon: group.iconPath,
                    name: group.name,
                    now: Fmt.percent(group.cpu / cores, digits: 1),
                    average: Fmt.percent(average(group.name), digits: 1),
                    cores: Fmt.cores(group.cpu))
            }
            if !rest.isEmpty {
                let restCPU = rest.reduce(0) { $0 + $1.cpu }
                let restCount = rest.reduce(0) { $0 + $1.processes.count }
                Rectangle().fill(Palette.divider).frame(height: 1)
                row(name: "\(restCount) andere processen",
                    now: Fmt.percent(restCPU / cores, digits: 1),
                    average: "",
                    cores: Fmt.cores(restCPU),
                    muted: true)
            }
            if snapshot.unattributedCores >= 0.3 {
                Rectangle().fill(Palette.divider).frame(height: 1)
                row(name: "Kort draaiende processen en kernel",
                    now: Fmt.percent(snapshot.unattributedCores / cores, digits: 1),
                    average: "",
                    cores: Fmt.cores(snapshot.unattributedCores),
                    muted: true)
                    .help("Processen die begonnen en stopten tussen twee metingen, en de kernel.")
            }
        }
        .padding(.bottom, 6)
        .card(padding: 0)
    }

    private func average(_ name: String) -> Double {
        guard !samples.isEmpty else { return 0 }
        return samples.reduce(0) { $0 + ($1.apps[name] ?? 0) } / Double(samples.count)
    }

    @ViewBuilder
    private func row(icon: String? = nil, name: String, now: String, average: String, cores: String,
                     header: Bool = false, muted: Bool = false) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                if let icon { AppIcon(path: icon, size: 18) }
                Text(name).fontWeight(header ? .semibold : (muted ? .regular : .semibold)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(now).fontWeight(header ? .semibold : .semibold).frame(width: 64, alignment: .trailing)
            Text(average).frame(width: 84, alignment: .trailing)
            Text(cores).frame(width: 64, alignment: .trailing)
        }
        .font(.system(size: header ? 11 : 13))
        .foregroundStyle(header || muted ? .secondary : .primary)
        .monospacedDigit()
        .padding(.horizontal, 20)
        .frame(height: header ? 22 : 34)
    }
}
