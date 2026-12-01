#if DEBUG
import AppKit
import SwiftUI

/// `Meter --snapshots <map>` tekent elk scherm naar een PNG en stopt.
/// Zo is het uiterlijk na te kijken zonder schermopname.
@MainActor
enum Snapshots {
    static var directory: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--snapshots"), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    static func run(monitor: Monitor, disk: DiskModel, into directory: URL) async {
        // Genoeg metingen voor de grafieken, en wachten tot de schijf geteld is.
        // Opnieuw tellen, zodat te zien is dat de meting tijdens het tellen doorloopt.
        disk.rescan()
        try? await Task.sleep(for: .seconds(12))
        while disk.isScanning { try? await Task.sleep(for: .seconds(1)) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pages: [(String, AnyView)] = [
            ("overzicht", AnyView(OverviewView(screen: .constant(.overview), search: ""))),
            ("geheugen", AnyView(MemoryView(period: .hour, search: ""))),
            ("cpu", AnyView(CPUView(period: .hour, search: ""))),
            ("schijf", AnyView(DiskView())),
        ]
        for scheme in [ColorScheme.light, .dark] {
            for (name, page) in pages {
                let view = page
                    .environment(monitor)
                    .environment(disk)
                    .environment(\.colorScheme, scheme)
                    .environment(\.rendersWithoutScrolling, true)
                    .frame(width: 1048)
                    .background(Palette.window)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.nsImage,
                      let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                let suffix = scheme == .dark ? "-donker" : ""
                try? png.write(to: directory.appendingPathComponent("\(name)\(suffix).png"))
            }
        }
        NSApp.terminate(nil)
    }
}
#endif
