import Foundation
import Synchronization

enum DiskGroup: String, Codable, Sendable, CaseIterable {
    case development
    case files
    case system

    var title: String {
        switch self {
        case .development: "Ontwikkeling"
        case .files: "Bestanden"
        case .system: "Systeem en apps"
        }
    }
}

struct DiskCategory: Codable, Sendable, Identifiable, Hashable {
    let key: String
    let name: String
    let group: DiskGroup
    var bytes: UInt64

    var id: String { key }
}

enum CleanupAction: Codable, Sendable, Hashable {
    /// Deze bestanden en mappen gaan naar de prullenmand.
    case trash([String])
    /// Een opdracht voor de terminal; Meter kopieert hem alleen.
    case command(String)
}

struct CleanupItem: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let why: String
    let category: String
    var bytes: UInt64
    let action: CleanupAction
    let revealPath: String?
}

struct FolderSize: Codable, Sendable, Hashable, Identifiable {
    let path: String
    var bytes: UInt64

    var id: String { path }
}

struct DiskScan: Codable, Sendable {
    let date: Date
    var categories: [DiskCategory]
    var cleanup: [CleanupItem]
    /// Per categorie de grootste mappen daarbinnen. Ontbreekt in een telling van vóór 02-12-2026.
    var folders: [String: [FolderSize]]?
    /// Per map die bij één app hoort (de app zelf, Application Support/<app>, Containers/<id> …) de grootte.
    /// Ontbreekt in een telling van vóór 0.4.0.
    var owners: [String: UInt64]?
    /// De grootte van elke map tot vier niveaus onder de thuismap en drie onder /Applications en /opt/homebrew,
    /// alleen mappen van 50 MB of meer. Ontbreekt in een telling van vóór 0.5.0.
    var tree: [String: UInt64]?
    /// Elke kloon is één keer geteld. Ontbreekt in een telling van vóór 0.5.1; die is te hoog en telt niet meer.
    var clonesCountedOnce: Bool?
}

struct VolumeInfo: Sendable {
    var name = "Macintosh HD"
    var total: UInt64 = 0
    var available: UInt64 = 0

    var used: UInt64 { total > available ? total - available : 0 }
    var freeFraction: Double { total > 0 ? Double(available) / Double(total) : 1 }
}

final class ScanCounter: Sendable {
    private let bytes = Mutex<UInt64>(0)

    func add(_ amount: UInt64) { bytes.withLock { $0 += amount } }
    var value: UInt64 { bytes.withLock { $0 } }
}

private final class Totals: Sendable {
    let values = Mutex<[String: UInt64]>([:])
    let folders = Mutex<[String: [String: UInt64]]>([:])
    let owners = Mutex<[String: UInt64]>([:])
    let tree = Mutex<[String: UInt64]>([:])

    func merge(_ other: (totals: [String: UInt64], folders: [String: [String: UInt64]], owners: [String: UInt64], tree: [String: UInt64])) {
        tree.withLock { tree in
            for (key, value) in other.tree { tree[key, default: 0] += value }
        }
        owners.withLock { owners in
            for (key, value) in other.owners { owners[key, default: 0] += value }
        }
        values.withLock { totals in
            for (key, value) in other.totals { totals[key, default: 0] += value }
        }
        folders.withLock { folders in
            for (key, sizes) in other.folders {
                for (path, value) in sizes { folders[key, default: [:]][path, default: 0] += value }
            }
        }
    }
}

enum DiskScanner {
    struct Definition: Sendable {
        let key: String
        let name: String
        let group: DiskGroup
        let paths: [String]
    }

    static var home: String { NSHomeDirectory() }

    /// Elk bestand hoort bij de categorie met het langste pad dat erop past.
    /// `library` en `home` vangen wat nergens anders onder valt.
    static func definitions() -> [Definition] {
        let h = home
        return [
            Definition(key: "xcode", name: "Xcode en simulators", group: .development, paths: [h + "/Library/Developer"]),
            Definition(key: "docker", name: "Docker", group: .development, paths: [
                h + "/Library/Containers/com.docker.docker", h + "/Library/Group Containers/group.com.docker",
            ]),
            Definition(key: "packages", name: "Pakketten", group: .development, paths: [
                h + "/.npm", h + "/.nuget", h + "/.cargo", h + "/.gradle", h + "/.m2", h + "/.bun",
                h + "/.pnpm-store", h + "/Library/pnpm", "/opt/homebrew",
            ]),
            Definition(key: "code", name: "Code", group: .development, paths: [h + "/Code", h + "/Developer", h + "/Projects"]),
            Definition(key: "games", name: "Games", group: .files, paths: [h + "/Games"]),
            Definition(key: "documents", name: "Documenten", group: .files, paths: [h + "/Documents", h + "/Desktop"]),
            Definition(key: "icloud", name: "iCloud Drive", group: .files, paths: [h + "/Library/Mobile Documents"]),
            Definition(key: "downloads", name: "Downloads", group: .files, paths: [h + "/Downloads"]),
            Definition(key: "movies", name: "Films", group: .files, paths: [h + "/Movies"]),
            Definition(key: "pictures", name: "Afbeeldingen", group: .files, paths: [h + "/Pictures"]),
            Definition(key: "music", name: "Muziek", group: .files, paths: [h + "/Music"]),
            Definition(key: "trash", name: "Prullenmand", group: .files, paths: [h + "/.Trash"]),
            Definition(key: "home", name: "Losse bestanden in je thuismap", group: .files, paths: [h]),
            Definition(key: "apps", name: "Apps", group: .system, paths: ["/Applications", h + "/Applications"]),
            Definition(key: "caches", name: "Caches", group: .system, paths: [h + "/Library/Caches"]),
            Definition(key: "mail", name: "Mail en Berichten", group: .system, paths: [h + "/Library/Mail", h + "/Library/Messages"]),
            Definition(key: "library", name: "Overige bibliotheek", group: .system, paths: [h + "/Library"]),
        ]
    }

    static let folderKeyPrefix = "folder:"

    static func paths(for key: String) -> [String] {
        if key.hasPrefix(folderKeyPrefix) {
            return [home + "/" + key.dropFirst(folderKeyPrefix.count)]
        }
        return definitions().first { $0.key == key }?.paths.filter { FileManager.default.fileExists(atPath: $0) } ?? []
    }

    static func volume() -> VolumeInfo {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey,
        ]
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys)
        return VolumeInfo(
            name: values?.volumeLocalizedName ?? "Macintosh HD",
            total: UInt64(values?.volumeTotalCapacity ?? 0),
            available: UInt64(max(values?.volumeAvailableCapacityForImportantUsage ?? 0, 0))
        )
    }

    // MARK: Scannen

    static func scan(counter: ScanCounter) -> DiskScan {
        let definitions = definitions()
        let prefixes = definitions
            .flatMap { definition in definition.paths.map { (path: $0, key: definition.key) } }
            .sorted { $0.path.count > $1.path.count }
        let roots = scanRoots()
        let totals = Totals()
        let clones = CloneLedger()

        // Niet alle kernen tegelijk, zodat de rest van de Mac blijft lopen. Op lage prioriteit duurde het
        // tellen meer dan twintig minuten; op deze prioriteit een paar minuten.
        let queue = DispatchQueue(label: "Meter.scan", qos: .userInitiated, attributes: .concurrent)
        let slots = DispatchSemaphore(value: max(4, ProcessInfo.processInfo.activeProcessorCount - 6))
        let group = DispatchGroup()
        for root in roots {
            slots.wait()
            queue.async(group: group) {
                totals.merge(sizes(of: root, prefixes: prefixes, counter: counter, clones: clones))
                slots.signal()
            }
        }
        group.wait()

        let result = totals.values.withLock { $0 }
        var categories = definitions
            .map { DiskCategory(key: $0.key, name: $0.name, group: $0.group, bytes: result[$0.key] ?? 0) }
        for (key, bytes) in result where key.hasPrefix(folderKeyPrefix) {
            let name = String(key.dropFirst(folderKeyPrefix.count))
            // Verborgen mappen in de thuismap zijn bijna altijd van ontwikkelgereedschap.
            categories.append(DiskCategory(key: key, name: name, group: name.hasPrefix(".") ? .development : .files, bytes: bytes))
        }
        categories = categories.filter { $0.bytes > 0 }
        // Per categorie de twaalf grootste mappen; meer leest niemand.
        let folders = totals.folders.withLock { $0 }.mapValues { sizes in
            sizes.map { FolderSize(path: $0.key, bytes: $0.value) }
                .sorted { $0.bytes > $1.bytes }
                .prefix(12)
                .filter { $0.bytes >= 100_000_000 }
        }.mapValues(Array.init)
        return DiskScan(date: Date(), categories: categories, cleanup: cleanupItems(), folders: folders,
                        owners: totals.owners.withLock { $0 }.filter { $0.value >= 10_000_000 },
                        tree: totals.tree.withLock { $0 }.filter { $0.value >= 50_000_000 },
                        clonesCountedOnce: true)
    }

    /// Losse startpunten zodat het scannen over alle kernen verdeeld kan worden.
    private static func scanRoots() -> [String] {
        let fileManager = FileManager.default
        let h = home
        var roots = ["/Applications", "/opt/homebrew"].filter { fileManager.fileExists(atPath: $0) }
        let split: Set<String> = [h, h + "/Library", h + "/Library/Containers", h + "/Library/Group Containers"]
        func expand(_ directory: String) {
            for child in (try? fileManager.contentsOfDirectory(atPath: directory)) ?? [] {
                let path = directory + "/" + child
                if split.contains(path) { expand(path) } else { roots.append(path) }
            }
        }
        expand(h)
        return roots
    }

    /// Bij deze categorieën zegt het tweede niveau meer dan het eerste: Xcode/DerivedData, Application Support/<app>.
    private static let deepCategories: Set<String> = ["xcode", "library", "docker"]

    /// De map waarin een bestand meetelt: één of twee niveaus onder de map van zijn categorie.
    private static func folder(of path: String, base: String, key: String) -> String {
        guard path.count > base.count + 1 else { return base }
        let parts = path.dropFirst(base.count + 1).split(separator: "/", omittingEmptySubsequences: true)
        let depth = deepCategories.contains(key) ? 2 : 1
        // Het bestand zelf telt niet als map: een los bestand direct in de map hoort bij de map.
        let usable = min(depth, parts.count - 1)
        guard usable > 0 else { return base }
        return base + "/" + parts.prefix(usable).joined(separator: "/")
    }

    private static func sizes(
        of root: String,
        prefixes: [(path: String, key: String)],
        counter: ScanCounter,
        clones: CloneLedger
    ) -> (totals: [String: UInt64], folders: [String: [String: UInt64]], owners: [String: UInt64], tree: [String: UInt64]) {
        func match(_ path: String) -> (path: String, key: String)? {
            prefixes.first { path == $0.path || path.hasPrefix($0.path + "/") }
        }

        var result: [String: UInt64] = [:]
        var folders: [String: [String: UInt64]] = [:]
        var owners: [String: UInt64] = [:]
        var tree: [String: UInt64] = [:]
        var lastDirectory = ""
        var lastKeys: [String] = []
        let h = home
        let keys = CloneLedger.keys
        let rootURL = URL(fileURLWithPath: root)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) else { return (result, folders, owners, tree) }

        guard isDirectory.boolValue else {
            if let values = try? rootURL.resourceValues(forKeys: Set(keys)), let key = match(root)?.key,
               let size = clones.bytes(of: rootURL, values: values) {
                result[key, default: 0] += size
            }
            return (result, folders, owners, tree)
        }

        // Ligt er geen andere categorie binnen deze map, dan hoort alles erin bij dezelfde.
        var fixed: (path: String, key: String)? = prefixes.contains { $0.path.hasPrefix(root + "/") } ? nil : match(root)
        // Een map in de thuismap die nergens onder valt, krijgt een eigen vlak met zijn naam.
        if fixed?.key == "home", (root as NSString).deletingLastPathComponent == home {
            fixed = (root, folderKeyPrefix + (root as NSString).lastPathComponent)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return (result, folders, owners, tree) }

        var pending: UInt64 = 0
        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let size = clones.bytes(of: url, values: values) else { continue }
            let path = url.path
            guard let category = fixed ?? match(path) else { continue }
            result[category.key, default: 0] += size
            folders[category.key, default: [:]][folder(of: path, base: category.path, key: category.key), default: 0] += size
            if let owner = ownerFolder(of: path, home: h) { owners[owner, default: 0] += size }
            // Bestanden in dezelfde map volgen elkaar op; de mappen erboven hoeven maar één keer bepaald.
            if let slash = path.lastIndex(of: "/") {
                let directory = String(path[..<slash])
                if directory != lastDirectory {
                    lastDirectory = directory
                    lastKeys = treeKeys(ofDirectory: directory, home: h)
                }
                for key in lastKeys { tree[key, default: 0] += size }
            }
            pending += size
            if pending > 250_000_000 {
                counter.add(pending)
                pending = 0
            }
        }
        counter.add(pending)
        return (result, folders, owners, tree)
    }

    /// De mappen waarin een map meetelt in de boom van Per pad: zijzelf en haar bovenliggende mappen,
    /// tot vier niveaus onder de thuismap en drie onder /.
    static func treeKeys(ofDirectory directory: String, home h: String) -> [String] {
        let base: String
        let depth: Int
        if directory == h || directory.hasPrefix(h + "/") {
            base = h
            depth = 4
        } else if directory.hasPrefix("/Applications") || directory.hasPrefix("/opt/homebrew") {
            base = ""
            depth = 3
        } else {
            return []
        }
        var keys: [String] = []
        var current = base
        for part in directory.dropFirst(base.count).split(separator: "/").prefix(depth) {
            current += "/" + part
            keys.append(current)
        }
        return keys
    }

    /// Mappen in ~/Library waarvan elke submap bij één app hoort.
    private static let ownerBases = [
        "Application Support", "Containers", "Group Containers", "Caches", "Logs", "HTTPStorages", "WebKit",
    ]

    /// De map die bij één app hoort en waarin dit bestand staat, of nil als het bij geen app hoort.
    static func ownerFolder(of path: String, home h: String) -> String? {
        func child(_ base: String) -> String? {
            guard path.hasPrefix(base + "/") else { return nil }
            let rest = path.dropFirst(base.count + 1)
            // Een los bestand direct in de map hoort bij geen app.
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            return base + "/" + rest[..<slash]
        }
        if path.hasPrefix(h + "/Library/") {
            if path.hasPrefix(h + "/Library/Developer/") { return h + "/Library/Developer" }
            for base in ownerBases {
                if let folder = child(h + "/Library/" + base) { return folder }
            }
            return nil
        }
        return child("/Applications/Utilities") ?? child("/Applications") ?? child(h + "/Applications")
    }

    static func allocatedSize(_ path: String, clones: CloneLedger) -> UInt64 {
        let url = URL(fileURLWithPath: path)
        let keys = CloneLedger.keys
        if let values = try? url.resourceValues(forKeys: Set(keys)), let size = clones.bytes(of: url, values: values) {
            return size
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return 0 }
        var total: UInt64 = 0
        while let child = enumerator.nextObject() as? URL {
            if let values = try? child.resourceValues(forKeys: Set(keys)) {
                total += clones.bytes(of: child, values: values) ?? 0
            }
        }
        return total
    }

    // MARK: Op te ruimen

    static func cleanupItems() -> [CleanupItem] {
        let fileManager = FileManager.default
        let h = home
        var items: [CleanupItem] = []

        func folderContents(_ id: String, _ name: String, _ why: String, _ category: String, _ folders: [String]) {
            let existing = folders.filter { fileManager.fileExists(atPath: $0) }
            let children = existing.flatMap { folder in
                ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
            }
            let clones = CloneLedger()
            let size = children.reduce(UInt64(0)) { $0 + allocatedSize($1, clones: clones) }
            guard size > 50_000_000 else { return }
            items.append(CleanupItem(
                id: id, name: name, why: why, category: category, bytes: size,
                action: .trash(children), revealPath: existing.first
            ))
        }

        folderContents("derived", "Xcode DerivedData", "Bouwresultaten. Xcode maakt ze zelf opnieuw.", "xcode",
                       [h + "/Library/Developer/Xcode/DerivedData"])
        folderContents("devicesupport", "Symbolen van oude toestellen", "Xcode haalt ze opnieuw op als je dat toestel weer aansluit.", "xcode",
                       [h + "/Library/Developer/Xcode/iOS DeviceSupport", h + "/Library/Developer/Xcode/watchOS DeviceSupport"])
        folderContents("simcaches", "Caches van de simulators", "Tijdelijke bestanden; de simulators maken ze opnieuw.", "xcode",
                       [h + "/Library/Developer/CoreSimulator/Caches"])
        folderContents("npm", "npm-cache", "npm haalt pakketten opnieuw op als het ze nodig heeft.", "packages",
                       [h + "/.npm/_cacache"])
        folderContents("caches", "Caches van apps", "Tijdelijke bestanden; apps vullen ze vanzelf weer.", "caches",
                       [h + "/Library/Caches"])

        if let downloads = oldDownloads() { items.append(downloads) }
        if let docker = dockerReclaimable() { items.append(docker) }
        return items.sorted { $0.bytes > $1.bytes }
    }

    private static func oldDownloads() -> CleanupItem? {
        let folder = URL(fileURLWithPath: home + "/Downloads")
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return nil }
        let cutoff = Date().addingTimeInterval(-90 * 86_400)
        let old = contents.filter { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let date = values?.addedToDirectoryDate ?? values?.contentModificationDate ?? Date()
            return date < cutoff
        }
        let clones = CloneLedger()
        let size = old.reduce(UInt64(0)) { $0 + allocatedSize($1.path, clones: clones) }
        guard size > 50_000_000 else { return nil }
        return CleanupItem(
            id: "downloads", name: "Downloads ouder dan 90 dagen",
            why: "\(old.count) onderdelen. Kijk ze even na voor je ze weggooit.",
            category: "downloads", bytes: size, action: .trash(old.map(\.path)), revealPath: folder.path
        )
    }

    private static func dockerReclaimable() -> CleanupItem? {
        let candidates = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
        guard let docker = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let output = Sampler.run(docker, ["system", "df", "--format", "{{json .}}"], timeout: 8)
        var total: UInt64 = 0
        for line in output.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = row["Type"] as? String, type == "Images" || type == "Build Cache",
                  let reclaimable = row["Reclaimable"] as? String else { continue }
            total += parseDockerSize(reclaimable)
        }
        guard total > 50_000_000 else { return nil }
        return CleanupItem(
            id: "docker", name: "Docker: ongebruikte images en build cache",
            why: "Docker haalt ze opnieuw op of bouwt ze opnieuw als het nodig is.",
            category: "docker", bytes: total,
            action: .command("docker image prune -a && docker builder prune -a"), revealPath: nil
        )
    }

    /// Docker schrijft "6.317GB (4%)" in decimale eenheden.
    static func parseDockerSize(_ text: String) -> UInt64 {
        let value = text.split(separator: " ").first.map(String.init) ?? ""
        let number = Double(value.prefix(while: { $0.isNumber || $0 == "." })) ?? 0
        let unit = value.drop(while: { $0.isNumber || $0 == "." }).uppercased()
        let factor: Double = switch unit {
        case "KB": 1e3
        case "MB": 1e6
        case "GB": 1e9
        case "TB": 1e12
        default: 1
        }
        return UInt64(number * factor)
    }

    /// Verplaatst naar de prullenmand en geeft terug hoeveel er weg is en wat niet lukte.
    static func trash(_ paths: [String]) -> (moved: UInt64, failed: Int) {
        var moved: UInt64 = 0
        var failed = 0
        let clones = CloneLedger()
        for path in paths {
            let size = allocatedSize(path, clones: clones)
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                moved += size
            } catch {
                failed += 1
            }
        }
        return (moved, failed)
    }

    // MARK: Bewaren

    private static var cacheURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Meter/disk-scan.json")
    }

    static func loadCache() -> DiskScan? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        guard let scan = try? JSONDecoder().decode(DiskScan.self, from: data), scan.clonesCountedOnce == true else { return nil }
        return scan
    }

    static func saveCache(_ scan: DiskScan) {
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(scan) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }
}
