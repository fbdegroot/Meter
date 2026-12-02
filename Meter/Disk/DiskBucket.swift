import Foundation

/// De soorten die het schijfscherm laat zien: woorden die iedereen kent, niet de mappen van de scan.
enum DiskBucket: String, CaseIterable, Sendable {
    case apps
    case documents
    case media
    case games
    case development
    case system
    case trash

    var title: String {
        switch self {
        case .apps: "Apps"
        case .documents: "Documenten"
        case .media: "Foto's, films en muziek"
        case .games: "Games"
        case .development: "Ontwikkeltools"
        case .system: "macOS en systeem"
        case .trash: "Prullenmand"
        }
    }

    var explanation: String {
        switch self {
        case .apps: "De programma's die je hebt geïnstalleerd."
        case .documents: "Documenten, bureaublad, Downloads, iCloud Drive en andere mappen in je thuismap."
        case .media: "De mappen Afbeeldingen, Films en Muziek."
        case .games: "De map Games."
        case .development: "Code, Xcode, Docker en wat programmeertools ophalen."
        case .system: "macOS zelf, caches, mail en berichten, en instellingen van apps."
        case .trash: "Weggegooid, maar nog niet geleegd. Leeg de prullenmand om deze ruimte vrij te maken."
        }
    }

    static func of(_ category: DiskCategory) -> DiskBucket {
        if category.key.hasPrefix(DiskScanner.folderKeyPrefix) {
            // Verborgen mappen in de thuismap (~/.npm, ~/.cache) zijn van programmeertools.
            return category.name.hasPrefix(".") ? .development : .documents
        }
        switch category.key {
        case "apps": return .apps
        case "documents", "icloud", "downloads", "home": return .documents
        case "movies", "pictures", "music": return .media
        case "games": return .games
        case "xcode", "docker", "packages", "code": return .development
        case "trash": return .trash
        default: return .system
        }
    }
}
