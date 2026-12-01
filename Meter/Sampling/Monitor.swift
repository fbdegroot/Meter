import Foundation
import Observation

struct Sample: Identifiable, Sendable {
    let date: Date
    /// 0...1 van de hele Mac.
    let cpu: Double
    /// 0...1
    let pressure: Double
    let memoryUsed: UInt64
    /// Deel van de hele Mac per app (0...1), alleen apps die iets doen.
    let apps: [String: Double]

    var id: Date { date }
}

enum Period: String, CaseIterable, Identifiable {
    case minutes = "5 min"
    case hour = "1 uur"
    case day = "24 uur"

    var id: Self { self }
}

@MainActor
@Observable
final class Monitor {
    private(set) var snapshot: Snapshot?
    /// Elke 2 seconden, het laatste uur.
    private(set) var recent: [Sample] = []
    /// Eén per minuut, de laatste 24 uur.
    private(set) var daily: [Sample] = []

    @ObservationIgnored private var minuteBucket: [Sample] = []
    @ObservationIgnored private let sampler = Sampler()
    @ObservationIgnored private var loop: Task<Void, Never>?

    func start() {
        guard loop == nil else { return }
        let sampler = sampler
        loop = Task { [weak self] in
            // De eerste meting is het vergelijkpunt voor het CPU-gebruik.
            _ = await sampler.sample()
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                let snapshot = await sampler.sample()
                self?.record(snapshot)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func samples(for period: Period) -> [Sample] {
        switch period {
        case .minutes:
            let cutoff = Date().addingTimeInterval(-300)
            return recent.filter { $0.date >= cutoff }
        case .hour:
            return recent
        case .day:
            return minuteBucket.isEmpty ? daily : daily + [Self.average(minuteBucket)]
        }
    }

    /// Gemiddeld deel van de Mac dat een app de laatste `seconds` seconden gebruikte. Rustiger dan het moment zelf,
    /// zodat lijsten niet elke twee seconden van volgorde wisselen.
    func averageShare(of app: String, lastSeconds seconds: TimeInterval = 60) -> Double? {
        let cutoff = Date().addingTimeInterval(-seconds)
        let window = recent.filter { $0.date >= cutoff }
        guard !window.isEmpty else { return nil }
        return window.reduce(0) { $0 + ($1.apps[app] ?? 0) } / Double(window.count)
    }

    /// Gemiddeld CPU-gebruik over de laatste `seconds` seconden.
    func averageCPU(lastSeconds seconds: TimeInterval) -> Double {
        let cutoff = Date().addingTimeInterval(-seconds)
        let window = recent.filter { $0.date >= cutoff }
        guard !window.isEmpty else { return snapshot?.cpu.total ?? 0 }
        return window.reduce(0) { $0 + $1.cpu } / Double(window.count)
    }

    private func record(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        let cores = Double(snapshot.cpu.coreCount)
        var apps: [String: Double] = [:]
        for group in snapshot.groups where group.cpu / cores > 0.001 {
            apps[group.name] = group.cpu / cores
        }
        let sample = Sample(
            date: snapshot.date,
            cpu: snapshot.cpu.total,
            pressure: snapshot.memory.pressurePercent,
            memoryUsed: snapshot.memory.used,
            apps: apps
        )

        recent.append(sample)
        let hourAgo = snapshot.date.addingTimeInterval(-3600)
        if let first = recent.firstIndex(where: { $0.date >= hourAgo }), first > 0 {
            recent.removeFirst(first)
        }

        let calendar = Calendar.current
        if let first = minuteBucket.first,
           calendar.component(.minute, from: first.date) != calendar.component(.minute, from: sample.date) {
            daily.append(Self.average(minuteBucket))
            minuteBucket.removeAll()
            let dayAgo = snapshot.date.addingTimeInterval(-86_400)
            if let first = daily.firstIndex(where: { $0.date >= dayAgo }), first > 0 {
                daily.removeFirst(first)
            }
        }
        minuteBucket.append(sample)
    }

    private static func average(_ samples: [Sample]) -> Sample {
        let count = Double(max(samples.count, 1))
        var apps: [String: Double] = [:]
        for sample in samples {
            for (name, value) in sample.apps { apps[name, default: 0] += value / count }
        }
        return Sample(
            date: samples.first?.date ?? Date(),
            cpu: samples.reduce(0) { $0 + $1.cpu } / count,
            pressure: samples.reduce(0) { $0 + $1.pressure } / count,
            memoryUsed: samples.reduce(0) { $0 + $1.memoryUsed } / UInt64(max(samples.count, 1)),
            apps: apps
        )
    }
}
