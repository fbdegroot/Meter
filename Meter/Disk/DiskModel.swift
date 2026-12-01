import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class DiskModel {
    private(set) var volume = VolumeInfo()
    private(set) var scan: DiskScan?
    private(set) var isScanning = false
    private(set) var scannedBytes: UInt64 = 0
    private(set) var message: String?

    func start() {
        volume = DiskScanner.volume()
        scan = DiskScanner.loadCache()
        if let scan, scan.date > Date().addingTimeInterval(-6 * 3600) { return }
        rescan()
    }

    func refreshVolume() {
        volume = DiskScanner.volume()
    }

    func rescan() {
        guard !isScanning else { return }
        isScanning = true
        scannedBytes = 0
        let counter = ScanCounter()
        let progress = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                self?.scannedBytes = counter.value
            }
        }
        Task { [weak self] in
            let result = await DiskModel.offPool { DiskScanner.scan(counter: counter) }
            progress.cancel()
            DiskScanner.saveCache(result)
            guard let self else { return }
            self.scan = result
            self.volume = DiskScanner.volume()
            self.isScanning = false
        }
    }

    /// Alles wat de scan niet aan een map kan koppelen: macOS zelf, snapshots, swap, en mappen waar Meter niet in mag.
    var systemData: UInt64 {
        let counted = scan?.categories.reduce(0) { $0 + $1.bytes } ?? 0
        return volume.used > counted ? volume.used - counted : 0
    }

    var categories: [DiskCategory] {
        guard let scan else { return [] }
        return scan.categories + [DiskCategory(key: "system", name: "Systeemdata", group: .system, bytes: systemData)]
    }

    func total(of group: DiskGroup) -> UInt64 {
        categories.filter { $0.group == group }.reduce(0) { $0 + $1.bytes }
    }

    var cleanable: UInt64 { scan?.cleanup.reduce(0) { $0 + $1.bytes } ?? 0 }

    func cleanable(for category: String) -> UInt64 {
        scan?.cleanup.filter { $0.category == category }.reduce(0) { $0 + $1.bytes } ?? 0
    }

    func perform(_ item: CleanupItem) {
        switch item.action {
        case .command(let command):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            message = "De opdracht staat op het klembord. Plak hem in Terminal."
        case .trash(let paths):
            Task { [weak self] in
                let result = await DiskModel.offPool { DiskScanner.trash(paths) }
                guard let self, var scan = self.scan else { return }
                scan.cleanup.removeAll { $0.id == item.id }
                if let index = scan.categories.firstIndex(where: { $0.key == item.category }) {
                    scan.categories[index].bytes -= min(scan.categories[index].bytes, result.moved)
                }
                if let index = scan.categories.firstIndex(where: { $0.key == "trash" }) {
                    scan.categories[index].bytes += result.moved
                } else {
                    scan.categories.append(DiskCategory(key: "trash", name: "Prullenmand", group: .files, bytes: result.moved))
                }
                self.scan = scan
                DiskScanner.saveCache(scan)
                self.volume = DiskScanner.volume()
                let moved = Fmt.disk(result.moved)
                self.message = result.failed == 0
                    ? "\(moved) staat in de prullenmand. Leeg die om de ruimte echt vrij te maken."
                    : "\(moved) staat in de prullenmand; \(result.failed) onderdelen lukten niet."
            }
        }
    }

    func dismissMessage() { message = nil }

    /// Blokkerend schijfwerk hoort niet op Swifts eigen threads: die zijn er maar zo veel als er kernen zijn,
    /// en dan staat de meting van geheugen en CPU stil tot het tellen klaar is.
    nonisolated static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }
}
