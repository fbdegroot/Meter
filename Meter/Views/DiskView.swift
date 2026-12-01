import AppKit
import SwiftUI

struct DiskView: View {
    @Environment(DiskModel.self) private var disk
    @State private var pending: CleanupItem?

    var body: some View {
        let volume = disk.volume
        Page {
            PageHeader(title: "Schijfruimte", subtitle: AttributedString(Assessment.diskSentence(volume))) {
                HStack(spacing: 32) {
                    HeaderStat(label: "Gebruikt", value: Fmt.disk(volume.used))
                    HeaderStat(label: "Vrij", value: Fmt.disk(volume.available),
                               tint: volume.freeFraction < 0.15 ? Palette.orangeText : .primary)
                    HeaderStat(label: "Totaal", value: Fmt.disk(volume.total))
                }
            }

            if let message = disk.message {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(Palette.blue)
                    Text(message).font(.system(size: 13))
                    Spacer()
                    Button("Sluit") { disk.dismissMessage() }.buttonStyle(.borderless)
                }
                .card(padding: 14)
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(title: "Waar de ruimte heen gaat", detail: "Klik op een vlak om het in Finder te zien")
                    if disk.scan != nil {
                        Treemap(categories: disk.categories, cleanable: disk.cleanable(for:))
                            .frame(height: 430)
                    } else {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Bezig met tellen: \(Fmt.disk(disk.scannedBytes)) tot nu toe")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 430)
                    }
                    HStack(spacing: 10) {
                        Text("weg te halen")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.orange, in: Capsule())
                        Text("ruimte die je waarschijnlijk zonder gevolgen kwijt kunt")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if disk.isScanning {
                            ProgressView().controlSize(.small)
                            Text("Tellen… \(Fmt.disk(disk.scannedBytes))").foregroundStyle(.secondary).monospacedDigit()
                        } else if let scan = disk.scan {
                            Text("Geteld om \(Fmt.time(scan.date))").foregroundStyle(.secondary)
                            Button("Opnieuw tellen") { disk.rescan() }
                        }
                    }
                    .font(.system(size: 12))
                }
                .card()
                .frame(maxWidth: .infinity)
                .layoutPriority(1)

                CleanupCard(pending: $pending)
                    .frame(width: 400)
            }

            Text("Meter telt alleen mappen waar het in mag. Geef het Volledige schijftoegang in Systeeminstellingen › Privacy en beveiliging, dan valt er minder onder Systeemdata.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            pending.map { "\($0.name) naar de prullenmand?" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { item in
            Button("Verplaats \(Fmt.disk(item.bytes)) naar de prullenmand") { disk.perform(item) }
            Button("Annuleer", role: .cancel) {}
        } message: { item in
            Text("\(item.why) Je kunt alles terugzetten vanuit de prullenmand. De ruimte komt pas vrij als je die leegt.")
        }
    }
}

private struct CleanupCard: View {
    @Binding var pending: CleanupItem?
    @Environment(DiskModel.self) private var disk

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Op te ruimen").font(.system(size: 15, weight: .semibold))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Fmt.disk(disk.cleanable))
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.5)
                        .monospacedDigit()
                    Text("daarna \(Fmt.disk(disk.volume.available + disk.cleanable)) vrij")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            if let items = disk.scan?.cleanup, !items.isEmpty {
                ForEach(items) { item in
                    Rectangle().fill(Palette.divider).frame(height: 1)
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.system(size: 13, weight: .semibold))
                            Text(item.why)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Text(Fmt.disk(item.bytes))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                        Menu {
                            if let path = item.revealPath {
                                Button("Toon in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                            switch item.action {
                            case .trash:
                                Button("Naar de prullenmand…") { pending = item }
                            case .command(let command):
                                Button("Kopieer opdracht: \(command)") { disk.perform(item) }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Acties voor \(item.name)")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                }
            } else if disk.scan != nil {
                Text("Niets gevonden dat zonder meer weg kan.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(20)
            }
        }
        .padding(.bottom, 6)
        .card(padding: 0)
    }
}

struct Treemap: View {
    let categories: [DiskCategory]
    let cleanable: (String) -> UInt64

    private struct Tile: Identifiable {
        let id: String
        let name: String
        let bytes: UInt64
        let key: String?
        let cleanable: UInt64
    }

    var body: some View {
        GeometryReader { geometry in
            let columns = DiskGroup.allCases
                .map { group in (group, categories.filter { $0.group == group && $0.bytes > 0 }) }
                .filter { !$0.1.isEmpty }
            let total = Double(categories.reduce(0) { $0 + $1.bytes })
            let gap: CGFloat = 4
            let width = geometry.size.width - gap * CGFloat(max(columns.count - 1, 0))
            HStack(spacing: gap) {
                ForEach(columns, id: \.0) { group, items in
                    let columnTotal = Double(items.reduce(0) { $0 + $1.bytes })
                    column(group: group, tiles: tiles(items, height: geometry.size.height))
                        .frame(width: total > 0 ? width * columnTotal / total : 0)
                }
            }
        }
    }

    /// Te kleine vlakken gaan samen in één vlak "Klein", zodat elke naam leesbaar blijft.
    private func tiles(_ items: [DiskCategory], height: CGFloat) -> [Tile] {
        var sorted = items.sorted { $0.bytes > $1.bytes }.map {
            Tile(id: $0.key, name: $0.name, bytes: $0.bytes, key: $0.key, cleanable: cleanable($0.key))
        }
        let total = Double(sorted.reduce(0) { $0 + $1.bytes })
        let minimum: CGFloat = 40
        while sorted.count > 1,
              let last = sorted.last,
              height * Double(last.bytes) / total < minimum {
            let a = sorted.removeLast()
            let b = sorted.removeLast()
            sorted.append(Tile(id: "small-\(a.id)-\(b.id)", name: "Klein", bytes: a.bytes + b.bytes, key: nil,
                               cleanable: a.cleanable + b.cleanable))
        }
        return sorted
    }

    private func column(group: DiskGroup, tiles: [Tile]) -> some View {
        GeometryReader { geometry in
            let total = Double(tiles.reduce(0) { $0 + $1.bytes })
            let gap: CGFloat = 4
            let height = geometry.size.height - gap * CGFloat(max(tiles.count - 1, 0))
            VStack(spacing: gap) {
                ForEach(Array(tiles.enumerated()), id: \.1.id) { index, tile in
                    tileView(tile, color: group.shade(index), dark: group != .system)
                        .frame(height: total > 0 ? height * Double(tile.bytes) / total : 0)
                }
            }
        }
    }

    private func tileView(_ tile: Tile, color: Color, dark: Bool) -> some View {
        let paths = tile.key.map(DiskScanner.paths(for:)) ?? []
        return Button {
            if !paths.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(tile.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Text(Fmt.disk(tile.bytes))
                        .font(.system(size: 12))
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    if tile.cleanable > 1_000_000_000 {
                        Text(Fmt.disk(tile.cleanable))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.orange, in: Capsule())
                            .lineLimit(1)
                    }
                }
            }
            .foregroundStyle(dark ? Color.white : Color(hex: 0x1D1D1F))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(color, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(tile.name): \(Fmt.disk(tile.bytes))")
    }
}

extension DiskGroup {
    func shade(_ index: Int) -> Color {
        let shades: [UInt32] = switch self {
        case .development: [0x2B3448, 0x374159, 0x444E67, 0x515B74, 0x5E6880]
        case .files: [0x5E6880, 0x66708A, 0x6E7891, 0x78829A, 0x828CA3, 0x8C96AC, 0x96A0B5]
        case .system: [0xA4ABBA, 0xB3B9C6, 0xC3C8D2, 0xCDD1DA, 0xD8DBE2]
        }
        return Color(hex: shades[min(index, shades.count - 1)])
    }
}
