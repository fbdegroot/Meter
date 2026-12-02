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
    /// Per app de app zelf plus zijn gegevens, groot naar klein.
    private(set) var apps: [AppUsage] = []
    /// Mappen in ~/Library die bij geen geïnstalleerde app horen.
    private(set) var unmatchedData: [FolderSize] = []

    func start() {
        volume = DiskScanner.volume()
        scan = DiskScanner.loadCache()
        updateApps()
        // Een telling van vóór de mappenlijst (02-12-2026) mist de grootste mappen per categorie.
        if let scan, scan.folders != nil, scan.owners != nil, scan.tree != nil, scan.date > Date().addingTimeInterval(-6 * 3600) { return }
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
            self.updateApps()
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

    func categories(in bucket: DiskBucket) -> [DiskCategory] {
        categories.filter { DiskBucket.of($0) == bucket }
    }

    func total(of bucket: DiskBucket) -> UInt64 {
        categories(in: bucket).reduce(0) { $0 + $1.bytes }
    }

    /// Het grootste in een soort: de grootste mappen, of de categorie zelf als die niet verder is uitgesplitst.
    func biggest(in bucket: DiskBucket, limit: Int = 8) -> [DiskItem] {
        var items: [DiskItem] = []
        for category in categories(in: bucket) {
            let roots = DiskScanner.paths(for: category.key)
            let folders = folders(for: category.key)
            if category.key == "system" || folders.count <= 1 {
                items.append(DiskItem(title: category.key == "system" ? "Systeemdata" : category.name,
                                      location: roots.first.map { ($0 as NSString).deletingLastPathComponent.abbreviatingHome },
                                      bytes: category.bytes, paths: roots))
                continue
            }
            for folder in folders {
                let isRoot = roots.contains(folder.path)
                items.append(DiskItem(
                    title: isRoot ? category.name : (folder.path as NSString).lastPathComponent,
                    location: (folder.path as NSString).deletingLastPathComponent.abbreviatingHome,
                    bytes: folder.bytes, paths: [folder.path]))
            }
        }
        return Array(items.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }

    /// De mappen direct onder een map in de boom van Per pad, groot naar klein. Zonder map: de bovenste laag.
    func children(of parent: String?) -> [FolderSize] {
        guard let tree = scan?.tree else { return [] }
        let h = DiskScanner.home
        let rows = tree.compactMap { path, bytes -> FolderSize? in
            let up = (path as NSString).deletingLastPathComponent
            let isChild: Bool
            if let parent {
                isChild = up == parent
            } else {
                // Bovenaan: wat direct in de thuismap staat, plus /Applications en /opt/homebrew.
                isChild = up == h || path == "/Applications" || path == "/opt/homebrew"
            }
            return isChild ? FolderSize(path: path, bytes: bytes) : nil
        }
        return rows.sorted { $0.bytes > $1.bytes }
    }

    func hasChildren(_ path: String) -> Bool {
        scan?.tree?.keys.contains { $0.hasPrefix(path + "/") } ?? false
    }

    /// De grootste mappen in een categorie, groot naar klein.
    func folders(for key: String) -> [FolderSize] {
        scan?.folders?[key] ?? []
    }

    /// Wat er nu in de prullenmand staat: telt nog mee als gebruikt tot je hem leegt.
    var trashBytes: UInt64 {
        scan?.categories.first { $0.key == "trash" }?.bytes ?? 0
    }

    func copyCommand(_ item: CleanupItem) {
        guard case .command(let command) = item.action else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        message = "De opdracht staat op het klembord. Plak hem in Terminal."
    }

    /// Verplaatst de gekozen onderdelen in één keer naar de prullenmand en werkt de telling bij.
    func trash(_ items: [CleanupItem]) {
        let work = items.compactMap { item -> (item: CleanupItem, paths: [String])? in
            guard case .trash(let paths) = item.action else { return nil }
            return (item, paths)
        }
        guard !work.isEmpty else { return }
        Task { [weak self] in
            let results = await DiskModel.offPool {
                work.map { (item: $0.item, result: DiskScanner.trash($0.paths)) }
            }
            guard let self, var scan = self.scan else { return }
            var moved: UInt64 = 0
            var failed = 0
            for (item, result) in results {
                moved += result.moved
                failed += result.failed
                scan.cleanup.removeAll { $0.id == item.id }
                if let index = scan.categories.firstIndex(where: { $0.key == item.category }) {
                    scan.categories[index].bytes -= min(scan.categories[index].bytes, result.moved)
                }
            }
            if let index = scan.categories.firstIndex(where: { $0.key == "trash" }) {
                scan.categories[index].bytes += moved
            } else {
                scan.categories.append(DiskCategory(key: "trash", name: "Prullenmand", group: .files, bytes: moved))
            }
            self.scan = scan
            DiskScanner.saveCache(scan)
            self.volume = DiskScanner.volume()
            self.message = failed == 0
                ? "\(Fmt.disk(moved)) staat in de prullenmand. Leeg die om de ruimte echt vrij te maken."
                : "\(Fmt.disk(moved)) staat in de prullenmand; \(failed) onderdelen lukten niet (in gebruik of geen toegang)."
        }
    }

    func dismissMessage() { message = nil }

    private func updateApps() {
        guard let owners = scan?.owners else {
            apps = []
            unmatchedData = []
            return
        }
        let usage = DiskApps.usage(owners: owners, apps: DiskApps.installed())
        apps = usage.apps
        unmatchedData = usage.unmatched
    }

    /// Blokkerend schijfwerk hoort niet op Swifts eigen threads: die zijn er maar zo veel als er kernen zijn,
    /// en dan staat de meting van geheugen en CPU stil tot het tellen klaar is.
    nonisolated static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }
}

struct DiskItem: Identifiable {
    let title: String
    /// De map waar het in staat, zoals ~/Library/Developer.
    let location: String?
    let bytes: UInt64
    let paths: [String]

    var id: String { (paths.first ?? "") + title }
}
