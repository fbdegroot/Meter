import Foundation

/// Hoeveel ruimte een app inneemt: de app zelf plus de mappen in ~/Library die bij hem horen.
struct AppUsage: Identifiable, Sendable {
    let name: String
    /// De app in /Applications, voor "Toon".
    let path: String
    /// Waar het icoon vandaan komt: de app zelf, of bij een map als World of Warcraft de app erin.
    let iconPath: String
    var appBytes: UInt64
    var dataBytes: UInt64
    var parts: [FolderSize]

    var id: String { path }
    var bytes: UInt64 { appBytes + dataBytes }
}

struct InstalledApp: Sendable {
    let path: String
    let name: String
    let bundleID: String?
    var innerApp: String?
    var iconPath: String { innerApp ?? path }
}

enum DiskApps {
    /// De apps in /Applications, /Applications/Utilities en ~/Applications. Een map als
    /// /Applications/World of Warcraft telt als één app, met het bundle-id van de eerste app erin.
    static func installed(home: String = NSHomeDirectory()) -> [InstalledApp] {
        let fileManager = FileManager.default
        var apps: [InstalledApp] = []
        for base in ["/Applications", "/Applications/Utilities", home + "/Applications"] {
            for child in (try? fileManager.contentsOfDirectory(atPath: base)) ?? [] where !child.hasPrefix(".") {
                let path = base + "/" + child
                if child.hasSuffix(".app") {
                    apps.append(InstalledApp(path: path, name: String(child.dropLast(4)), bundleID: bundleID(path)))
                } else if child != "Utilities", isDirectory(path) {
                    let inner = ((try? fileManager.contentsOfDirectory(atPath: path)) ?? []).sorted().first { $0.hasSuffix(".app") }
                    guard let inner else { continue }
                    apps.append(InstalledApp(path: path, name: child, bundleID: bundleID(path + "/" + inner),
                                             innerApp: path + "/" + inner))
                }
            }
        }
        return apps
    }

    /// Koppelt de mappen uit de telling aan apps. Wat bij geen app past, komt in `unmatched`.
    static func usage(owners: [String: UInt64], apps: [InstalledApp], home: String = NSHomeDirectory())
        -> (apps: [AppUsage], unmatched: [FolderSize]) {
        var byApp: [String: AppUsage] = [:]
        var unmatched: [FolderSize] = []
        let byPath = Dictionary(apps.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for (folder, bytes) in owners {
            if let app = byPath[folder] {
                byApp[app.path, default: AppUsage(name: app.name, path: app.path, iconPath: app.iconPath, appBytes: 0, dataBytes: 0, parts: [])]
                    .appBytes += bytes
                continue
            }
            guard folder.hasPrefix(home + "/Library/"), let app = owner(of: folder, apps: apps, home: home) else {
                if !folder.hasPrefix(home + "/Library/") { continue }
                unmatched.append(FolderSize(path: folder, bytes: bytes))
                continue
            }
            var usage = byApp[app.path] ?? AppUsage(name: app.name, path: app.path, iconPath: app.iconPath, appBytes: 0, dataBytes: 0, parts: [])
            usage.dataBytes += bytes
            usage.parts.append(FolderSize(path: folder, bytes: bytes))
            byApp[app.path] = usage
        }
        let result = byApp.values.map { usage in
            var usage = usage
            usage.parts.sort { $0.bytes > $1.bytes }
            return usage
        }
        return (result.sorted { $0.bytes > $1.bytes }, unmatched.sorted { $0.bytes > $1.bytes })
    }

    /// De app waar een map in ~/Library bij hoort: op bundle-id (com.docker.docker, group.com.docker,
    /// UBF8T346G9.com.microsoft.teams), en anders op naam (Application Support/Claude).
    static func owner(of folder: String, apps: [InstalledApp], home: String) -> InstalledApp? {
        if folder == home + "/Library/Developer" {
            return apps.first { $0.bundleID == "com.apple.dt.Xcode" }
        }
        var name = (folder as NSString).lastPathComponent
        // Containers met een UUID als naam zeggen in hun metadata van welke app ze zijn.
        if folder.hasPrefix(home + "/Library/Containers/"), UUID(uuidString: name) != nil,
           let metadata = NSDictionary(contentsOfFile: folder + "/.com.apple.containermanagerd.metadata.plist"),
           let identifier = metadata["MCMMetadataIdentifier"] as? String {
            name = identifier
        }
        let candidate = identifierCandidate(name)
        let withID = apps.compactMap { app in app.bundleID.map { (app: app, id: $0.lowercased()) } }
        if let exact = withID.first(where: { $0.id == candidate }) { return exact.app }
        // De langste overeenkomst wint: com.microsoft.teams2 eerder dan com.microsoft.
        let related = withID
            .filter { $0.id.hasPrefix(candidate + ".") || candidate.hasPrefix($0.id + ".") }
            .max { $0.id.count < $1.id.count }
        if let related { return related.app }
        let plain = name.lowercased().replacingOccurrences(of: " ", with: "")
        return apps.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == plain }
    }

    /// group.com.docker → com.docker, UBF8T346G9.com.microsoft.teams → com.microsoft.teams.
    static func identifierCandidate(_ name: String) -> String {
        var parts = name.split(separator: ".").map(String.init)
        if let first = parts.first, first.count == 10, parts.count > 1,
           first.allSatisfy({ $0.isUppercase || $0.isNumber }) {
            parts.removeFirst()
        }
        if parts.first?.lowercased() == "group", parts.count > 1 { parts.removeFirst() }
        return parts.joined(separator: ".").lowercased()
    }

    private static func bundleID(_ app: String) -> String? {
        NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
