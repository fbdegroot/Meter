import AppKit
import SwiftUI

struct DiskView: View {
    @Environment(DiskModel.self) private var disk
    @State private var selected = Set<String>()
    @State private var confirming = false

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

            DiskBar()

            HStack(alignment: .top, spacing: 16) {
                CategoryList()
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                CleanupList(selected: $selected, confirming: $confirming)
                    .frame(width: 360)
            }

            Text("Meter telt alleen mappen waar het in mag. Geef het Volledige schijftoegang in Systeeminstellingen › Privacy en beveiliging, dan valt er minder onder Systeemdata.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "\(Fmt.disk(selectedBytes)) naar de prullenmand?",
            isPresented: $confirming
        ) {
            Button("Verplaats naar de prullenmand") {
                disk.trash(selectedItems)
                selected.removeAll()
            }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text(selectedItems.map(\.name).joined(separator: ", ")
                 + ".\n\nJe kunt alles terugzetten vanuit de prullenmand. De ruimte komt pas vrij als je die leegt.")
        }
    }

    private var selectedItems: [CleanupItem] {
        (disk.scan?.cleanup ?? []).filter { selected.contains($0.id) }
    }

    private var selectedBytes: UInt64 {
        selectedItems.reduce(0) { $0 + $1.bytes }
    }
}

/// De hele schijf in één balk: ontwikkeling, bestanden, systeem en apps, vrij.
private struct DiskBar: View {
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let volume = disk.volume
        VStack(alignment: .leading, spacing: 12) {
            StackedBar(
                segments: DiskGroup.allCases.map {
                    Segment(id: $0.rawValue, value: Double(disk.scan == nil ? 0 : disk.total(of: $0)), color: $0.color)
                } + [
                    Segment(id: "used", value: disk.scan == nil ? Double(volume.used) : 0, color: Palette.navy),
                    Segment(id: "free", value: Double(volume.available), color: Palette.free),
                ],
                height: 16, spacing: 2, radius: 5
            )
            HStack(spacing: 24) {
                ForEach(DiskGroup.allCases, id: \.self) { group in
                    legend(group.color, group.title, disk.total(of: group))
                }
                legend(Palette.free, "Vrij", volume.available)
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
        .card(padding: 18)
    }

    private func legend(_ color: Color, _ name: String, _ bytes: UInt64) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.08)) }
                .frame(width: 9, height: 9)
            Text(name)
            Text(Fmt.disk(bytes)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// Per soort (ontwikkeling, bestanden, systeem en apps) de categorieën, groot naar klein, in vaste kolommen.
/// Opengeklapt de grootste mappen erin.
private struct CategoryList: View {
    @Environment(DiskModel.self) private var disk
    @State private var expanded = Set<String>()

    private static let barWidth: CGFloat = 110
    private static let sizeWidth: CGFloat = 70
    private static let cleanWidth: CGFloat = 92

    var body: some View {
        let all = disk.categories
        // De balken lopen tot de grootste categorie, zodat je de verschillen in één oogopslag ziet.
        let largest = Double(max(all.map(\.bytes).max() ?? 1, 1))
        VStack(spacing: 0) {
            Text("Waar de ruimte heen gaat")
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)
            HStack(spacing: 12) {
                Text("Klik op een regel voor de grootste mappen").lineLimit(1)
                Spacer(minLength: 12)
                Text("Grootte").frame(width: Self.sizeWidth, alignment: .trailing)
                Text("Op te ruimen").frame(width: Self.cleanWidth, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 4)

            if disk.scan == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Bezig met tellen: \(Fmt.disk(disk.scannedBytes)) tot nu toe")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            }

            ForEach(DiskGroup.allCases, id: \.self) { group in
                let items = all.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
                let big = items.filter { $0.bytes >= 1_000_000_000 || $0.key == "system" }
                let small = items.filter { $0.bytes < 1_000_000_000 && $0.key != "system" }
                if !items.isEmpty {
                    section(group, total: items.reduce(0) { $0 + $1.bytes })
                    ForEach(big) { category in
                        row(category, largest: largest)
                        if expanded.contains(category.key) { FolderRows(category: category) }
                    }
                    if !small.isEmpty {
                        smallRow(small, group: group, largest: largest)
                    }
                }
            }
        }
        .padding(.bottom, 8)
        .card(padding: 0)
    }

    private func section(_ group: DiskGroup, total: UInt64) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(group.color).frame(width: 9, height: 9)
            Text(group.title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.4)
            Spacer()
            Text(Fmt.disk(total))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .padding(.trailing, Self.cleanWidth + 12)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    /// Een map uit de thuismap heet naar zijn pad (~/.cas), zodat hij niet lijkt op een categorie als Docker.
    private func title(_ category: DiskCategory) -> String {
        category.key.hasPrefix(DiskScanner.folderKeyPrefix) ? "~/" + category.name : category.name
    }

    private func row(_ category: DiskCategory, largest: Double) -> some View {
        let isOpen = expanded.contains(category.key)
        let cleanable = disk.cleanable(for: category.key)
        return VStack(spacing: 0) {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 20)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isOpen { expanded.remove(category.key) } else { expanded.insert(category.key) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 10)
                    Text(title(category))
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Spacer(minLength: 12)
                    MeterBar(fraction: Double(category.bytes) / largest, color: category.group.color, height: 5)
                        .frame(width: Self.barWidth)
                    Text(Fmt.disk(category.bytes))
                        .monospacedDigit()
                        .frame(width: Self.sizeWidth, alignment: .trailing)
                    Text(cleanable >= 100_000_000 ? Fmt.disk(cleanable) : "")
                        .fontWeight(.semibold)
                        .foregroundStyle(Palette.orangeText)
                        .monospacedDigit()
                        .frame(width: Self.cleanWidth, alignment: .trailing)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 20)
                .frame(height: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func smallRow(_ small: [DiskCategory], group: DiskGroup, largest: Double) -> some View {
        let key = "__small-\(group.rawValue)"
        let isOpen = expanded.contains(key)
        let bytes = small.reduce(0) { $0 + $1.bytes }
        return VStack(spacing: 0) {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 20)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isOpen { expanded.remove(key) } else { expanded.insert(key) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 10)
                    Text("\(small.count) kleinere, onder 1 GB").foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 12)
                    MeterBar(fraction: Double(bytes) / largest, color: group.color.opacity(0.5), height: 5)
                        .frame(width: Self.barWidth)
                    Text(Fmt.disk(bytes))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: Self.sizeWidth, alignment: .trailing)
                    Text("").frame(width: Self.cleanWidth)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 20)
                .frame(height: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isOpen {
                ForEach(small) { category in
                    HStack(spacing: 12) {
                        Text(title(category)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        Text(Fmt.disk(category.bytes))
                            .monospacedDigit()
                            .frame(width: Self.sizeWidth, alignment: .trailing)
                        RevealButton(paths: DiskScanner.paths(for: category.key))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 42)
                    .padding(.trailing, 20 + Self.cleanWidth - 22)
                    .frame(height: 26)
                    .background(Palette.track.opacity(0.35))
                }
            }
        }
    }
}

private struct FolderRows: View {
    let category: DiskCategory
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let folders = disk.folders(for: category.key)
        VStack(spacing: 0) {
            if category.key == "system" {
                note("macOS zelf, snapshots van Time Machine, swap, en mappen waar Meter niet in mag kijken.")
            } else if folders.isEmpty {
                note(disk.scan?.folders == nil
                     ? "Tel opnieuw om de grootste mappen te zien."
                     : "Geen map in deze categorie is groter dan 100 MB.")
            }
            ForEach(folders) { folder in
                HStack(spacing: 12) {
                    Text(folder.path.abbreviatingHome)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(folder.path)
                    Spacer(minLength: 12)
                    MeterBar(fraction: Double(folder.bytes) / Double(max(category.bytes, 1)), color: category.group.color.opacity(0.5), height: 4)
                        .frame(width: 110)
                    Text(Fmt.disk(folder.bytes))
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                    RevealButton(paths: [folder.path])
                        .frame(width: 92, alignment: .trailing)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.leading, 42)
                .padding(.trailing, 20)
                .frame(height: 28)
                .background(Palette.track.opacity(0.35))
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 42)
            .padding(.vertical, 8)
            .background(Palette.track.opacity(0.35))
    }
}

/// Wat er waarschijnlijk zonder gevolgen weg kan, als afvinklijst.
private struct CleanupList: View {
    @Binding var selected: Set<String>
    @Binding var confirming: Bool
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let items = disk.scan?.cleanup ?? []
        let selectedBytes = items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Opruimen").font(.system(size: 15, weight: .semibold))
                Text("Vink aan wat weg mag. Het gaat naar de prullenmand, dus je kunt het terugzetten.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if items.isEmpty, disk.scan != nil {
                Rectangle().fill(Palette.divider).frame(height: 1)
                Text("Niets gevonden dat zonder meer weg kan.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(20)
            }

            ForEach(items) { item in
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(alignment: .top, spacing: 10) {
                    switch item.action {
                    case .trash:
                        Toggle(item.name, isOn: Binding(
                            get: { selected.contains(item.id) },
                            set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .padding(.top, 1)
                    case .command:
                        Image(systemName: "terminal")
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                            .padding(.top, 2)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.system(size: 13, weight: .semibold))
                        Text(item.why)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 14) {
                            if let path = item.revealPath {
                                Button("Toon in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                            if case .command(let command) = item.action {
                                Button("Kopieer opdracht") { disk.copyCommand(item) }
                                    .help(command)
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                    }
                    Spacer(minLength: 8)
                    Text(Fmt.disk(item.bytes))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .contentShape(.rect)
            }

            Rectangle().fill(Palette.divider).frame(height: 1)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Geselecteerd").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Text(Fmt.disk(selectedBytes)).font(.system(size: 17, weight: .bold)).monospacedDigit()
                }
                Spacer()
                Button("Naar prullenmand…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedBytes == 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Palette.track.opacity(0.35))

            if disk.trashBytes > 0 {
                Rectangle().fill(Palette.divider).frame(height: 1)
                HStack(spacing: 10) {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                    Text("In de prullenmand: **\(Fmt.disk(disk.trashBytes))**. Pas als je hem leegt, komt die ruimte vrij.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
        .card(padding: 0)
    }
}

/// Toont een map in Finder.
private struct RevealButton: View {
    let paths: [String]

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        } label: {
            Image(systemName: "folder")
        }
        .buttonStyle(.borderless)
        .disabled(paths.isEmpty)
        .help("Toon in Finder")
        .accessibilityLabel("Toon in Finder")
    }
}
