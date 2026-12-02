import AppKit
import SwiftUI

struct DiskView: View {
    @Environment(DiskModel.self) private var disk
    @State private var pending: CleanupItem?

    var body: some View {
        let volume = disk.volume
        Page {
            PageHeader(title: "Schijfruimte", subtitle: AttributedString(Assessment.diskSentence(volume))) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Fmt.disk(volume.available)) vrij")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(volume.freeFraction < 0.15 ? Palette.orangeText : .primary)
                    Text("van \(Fmt.disk(volume.total))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }

            if let message = disk.message {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                    Text(message).font(.system(size: 13))
                    Spacer()
                    Button("Sluit") { disk.dismissMessage() }.buttonStyle(.borderless)
                }
                .card(padding: 14)
            }

            UsageCard()
            CleanupCard(pending: $pending)
        }
        .confirmationDialog(
            "\(pending?.name ?? "") naar de prullenmand?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { item in
            Button("Naar de prullenmand (\(Fmt.disk(item.bytes)))") { disk.trash([item]) }
            Button("Annuleer", role: .cancel) {}
        } message: { _ in
            Text("Je kunt het terugzetten vanuit de prullenmand. De ruimte komt pas vrij als je die leegt.")
        }
    }
}

/// De hele schijf in één balk, en daaronder per soort hoeveel het is. Klik op een soort voor het grootste erin.
private struct UsageCard: View {
    @Environment(DiskModel.self) private var disk
    @State private var open: DiskBucket?
    @AppStorage("diskMode") private var mode = DiskMode.buckets

    var body: some View {
        let volume = disk.volume
        let buckets = DiskBucket.allCases.filter { disk.total(of: $0) > 0 }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Wat ruimte inneemt").font(.system(size: 15, weight: .semibold))
                Picker("Weergave", selection: $mode) {
                    ForEach(DiskMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.leading, 12)
                Spacer()
                if disk.isScanning {
                    ProgressView().controlSize(.small)
                    Text("Tellen… \(Fmt.disk(disk.scannedBytes))").foregroundStyle(.secondary).monospacedDigit()
                } else if let scan = disk.scan {
                    Text("Geteld om \(Fmt.time(scan.date))").foregroundStyle(.secondary)
                    Button("Opnieuw tellen") { disk.rescan() }.buttonStyle(.link)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20)
            .padding(.top, 16)

            StackedBar(
                segments: buckets.map { Segment(id: $0.rawValue, value: Double(disk.total(of: $0)), color: $0.color) } + [
                    Segment(id: "used", value: disk.scan == nil ? Double(volume.used) : 0, color: Palette.gray),
                    Segment(id: "free", value: Double(volume.available), color: Palette.free),
                ],
                height: 22, spacing: 2, radius: 6
            )
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            if disk.scan == nil {
                Text("Meter telt wat er op je schijf staat. De eerste keer duurt dat even.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }

            if mode == .folders {
                FolderList()
            } else if mode == .apps {
                AppList()
            } else {
            ForEach(buckets, id: \.self) { bucket in
                Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
                BucketRow(bucket: bucket, bytes: disk.total(of: bucket), isOpen: open == bucket) {
                    withAnimation(.snappy(duration: 0.2)) { open = open == bucket ? nil : bucket }
                }
                if open == bucket { BucketDetail(bucket: bucket) }
            }
            }
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Palette.free)
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.1)) }
                    .frame(width: 30, height: 30)
                Text("Vrij").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(Fmt.disk(volume.available)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Color.clear.frame(width: 12)
            }
            .padding(.horizontal, 20)
            .frame(height: 50)
        }
        .padding(.bottom, 4)
        .card(padding: 0)
    }
}

private struct BucketRow: View {
    let bucket: DiskBucket
    let bytes: UInt64
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 14) {
                Image(systemName: bucket.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(bucket.color, in: .rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(bucket.title).font(.system(size: 13, weight: .semibold))
                    Text(bucket.explanation)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                Text(Fmt.disk(bytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12)
            }
            .padding(.horizontal, 20)
            .frame(height: 54)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

enum DiskMode: String, CaseIterable {
    case buckets = "Per soort"
    case apps = "Per app"
    case folders = "Per pad"
}

/// Per app de app zelf plus wat hij in ~/Library bewaart. Opengeklapt de mappen met hun pad.
private struct AppList: View {
    @Environment(DiskModel.self) private var disk
    @State private var expanded = Set<String>()
    @State private var showAll = false

    var body: some View {
        let apps = disk.apps.filter { $0.bytes >= 100_000_000 }
        let shown = showAll ? apps : Array(apps.prefix(15))
        if disk.scan != nil, disk.scan?.owners == nil || disk.isScanning, disk.apps.isEmpty {
            Text("Tel opnieuw om de ruimte per app te zien.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        ForEach(shown) { app in
            let isOpen = expanded.contains(app.id)
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isOpen { expanded.remove(app.id) } else { expanded.insert(app.id) }
                }
            } label: {
                HStack(spacing: 14) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.iconPath))
                        .resizable()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.system(size: 13, weight: .semibold))
                        Text(app.dataBytes >= 100_000_000
                             ? "App \(Fmt.disk(app.appBytes)), gegevens \(Fmt.disk(app.dataBytes))"
                             : "App \(Fmt.disk(app.appBytes))")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    Text(Fmt.disk(app.bytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                }
                .padding(.horizontal, 20)
                .frame(height: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isOpen {
                PathRows(rows: [FolderSize(path: app.path, bytes: app.appBytes)] + app.parts.filter { $0.bytes >= 10_000_000 })
            }
        }
        if apps.count > shown.count {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
            Button("Toon alle \(apps.count) apps") { withAnimation(.snappy(duration: 0.2)) { showAll = true } }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .padding(.leading, 64)
                .frame(height: 40)
        }
        let unmatched = disk.unmatchedData.filter { $0.bytes >= 500_000_000 }
        if !unmatched.isEmpty {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
            let key = "__unmatched"
            let isOpen = expanded.contains(key)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isOpen { expanded.remove(key) } else { expanded.insert(key) }
                }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "questionmark.folder")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gegevens zonder app").font(.system(size: 13, weight: .semibold))
                        Text("Mappen in Bibliotheek van apps die niet in Programma's staan, of van macOS zelf.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 16)
                    Text(Fmt.disk(unmatched.reduce(0) { $0 + $1.bytes }))
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                }
                .padding(.horizontal, 20)
                .frame(height: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isOpen { PathRows(rows: unmatched) }
        }
    }
}

/// Mappen met hun volledige pad, grootte en een knop om ze in Finder te zien.
private struct PathRows: View {
    let rows: [FolderSize]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { folder in
                HStack(spacing: 12) {
                    Text(folder.path.abbreviatingHome)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                        .help(folder.path)
                    Spacer(minLength: 12)
                    Text(Fmt.disk(folder.bytes))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .frame(width: 64, alignment: .trailing)
                    Button("Toon") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .frame(width: 34, alignment: .trailing)
                }
                .frame(height: 28)
            }
        }
        .padding(.leading, 64)
        .padding(.trailing, 20)
        .padding(.vertical, 4)
        .background(Palette.track.opacity(0.35))
    }
}

/// Per pad: een mappenboom. Bovenaan de mappen in je thuismap, /Applications en /opt/homebrew; klik om een niveau dieper te gaan.
private struct FolderList: View {
    @Environment(DiskModel.self) private var disk
    @State private var expanded = Set<String>()

    private struct Row: Identifiable {
        let folder: FolderSize
        let level: Int
        /// Wat in de map staat maar niet in een getoonde submap: losse bestanden en kleine mappen.
        var isRest = false
        var id: String { folder.path + (isRest ? "#rest" : "") }
    }

    var body: some View {
        let top = disk.children(of: nil).filter { $0.bytes >= 100_000_000 }
        let counted = top.reduce(0) { $0 + $1.bytes }
        if disk.scan != nil, disk.scan?.tree == nil {
            Text("Tel opnieuw om de mappen te zien.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        ForEach(rows(top, level: 0)) { row in
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 20)
            if row.isRest {
                HStack(spacing: 8) {
                    Text("Losse bestanden en kleinere mappen")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(Fmt.disk(row.folder.bytes))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Color.clear.frame(width: 28)
                }
                .padding(.leading, 20 + CGFloat(row.level) * 20 + 18)
                .padding(.trailing, 20)
                .frame(height: 32)
            } else {
                node(row)
            }
        }
        if let scan = disk.scan, scan.tree != nil, disk.volume.used > counted {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 20)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Rest van de schijf").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text("macOS zelf, Time Machine-snapshots, mappen buiten je thuismap en wat Meter niet mag lezen.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 12)
                Text(Fmt.disk(disk.volume.used - counted))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Color.clear.frame(width: 28)
            }
            .padding(.leading, 38)
            .padding(.trailing, 20)
            .frame(height: 46)
        }
    }

    /// De zichtbare regels: elke map, en onder een opengeklapte map haar submappen.
    private func rows(_ folders: [FolderSize], level: Int) -> [Row] {
        folders.flatMap { folder -> [Row] in
            var result = [Row(folder: folder, level: level)]
            guard expanded.contains(folder.path) else { return result }
            let children = disk.children(of: folder.path).filter { $0.bytes >= 100_000_000 }
            result += rows(children, level: level + 1)
            let rest = folder.bytes - min(folder.bytes, children.reduce(0) { $0 + $1.bytes })
            if rest >= 100_000_000 {
                result.append(Row(folder: FolderSize(path: folder.path, bytes: rest), level: level + 1, isRest: true))
            }
            return result
        }
    }

    private func node(_ row: Row) -> some View {
        let path = row.folder.path
        let canOpen = disk.hasChildren(path)
        let isOpen = expanded.contains(path)
        let display = path.abbreviatingHome
        let slash = display.lastIndex(of: "/")
        let parent = slash.map { String(display[...$0]) } ?? ""
        let name = slash.map { String(display[display.index(after: $0)...]) } ?? display
        return HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .frame(width: 10)
                .opacity(canOpen ? 1 : 0)
            (Text(parent).foregroundStyle(.secondary) + Text(name).fontWeight(.semibold))
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
                .help(path)
            Spacer(minLength: 12)
            Text(Fmt.disk(row.folder.bytes))
                .font(.system(size: 13, weight: row.level == 0 ? .semibold : .regular))
                .monospacedDigit()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Toon in Finder")
            .accessibilityLabel("Toon in Finder")
            .frame(width: 20)
        }
        .padding(.leading, 20 + CGFloat(row.level) * 20)
        .padding(.trailing, 20)
        .frame(height: 34)
        .contentShape(.rect)
        .onTapGesture {
            guard canOpen else { return }
            withAnimation(.snappy(duration: 0.2)) {
                if isOpen { expanded.remove(path) } else { expanded.insert(path) }
            }
        }
    }
}

/// Het grootste in een soort, met een knop om het in Finder te zien.
private struct BucketDetail: View {
    let bucket: DiskBucket
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let items = disk.biggest(in: bucket)
        let largest = Double(max(items.first?.bytes ?? 1, 1))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        if let location = item.location, !location.isEmpty {
                            Text("in \(location)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 12)
                    MeterBar(fraction: Double(item.bytes) / largest, color: bucket.color.opacity(0.7), height: 4)
                        .frame(width: 90)
                    Text(Fmt.disk(item.bytes))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .frame(width: 64, alignment: .trailing)
                    Button("Toon") {
                        NSWorkspace.shared.activateFileViewerSelecting(item.paths.map { URL(fileURLWithPath: $0) })
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .disabled(item.paths.isEmpty)
                    .frame(width: 34, alignment: .trailing)
                }
                .padding(.leading, 64)
                .padding(.trailing, 20)
                .frame(height: 40)
            }
            if bucket == .system {
                Text("Systeemdata is alles wat Meter niet aan een map kan koppelen: macOS zelf, Time Machine-snapshots en mappen waar Meter niet in mag kijken. Met Volledige schijftoegang (Systeeminstellingen › Privacy en beveiliging) wordt dat minder.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 64)
                    .padding(.trailing, 20)
                    .padding(.vertical, 10)
            }
        }
        .padding(.vertical, 4)
        .background(Palette.track.opacity(0.35))
    }
}

/// Wat waarschijnlijk zonder gevolgen weg kan, elk met één knop.
private struct CleanupCard: View {
    @Binding var pending: CleanupItem?
    @Environment(DiskModel.self) private var disk

    var body: some View {
        let items = disk.scan?.cleanup ?? []
        let total = items.reduce(0) { $0 + $1.bytes } + disk.trashBytes
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ruimte vrijmaken").font(.system(size: 15, weight: .semibold))
                Text(total >= 100_000_000
                     ? "Je kunt ongeveer **\(Fmt.disk(total))** vrijmaken. Alles gaat eerst naar de prullenmand, dus je kunt het terugzetten."
                     : "Er staat niets dat zonder meer weg kan.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if disk.trashBytes >= 100_000_000 {
                divider
                row(icon: "trash", color: DiskBucket.trash.color, title: "Prullenmand legen",
                    why: "Wat je hebt weggegooid, telt nog mee tot je de prullenmand leegt.", bytes: disk.trashBytes) {
                    Button("Open prullenmand") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
                    }
                }
            }

            ForEach(items) { item in
                divider
                row(icon: icon(item), color: Palette.blue, title: item.name, why: item.why, bytes: item.bytes) {
                    HStack(spacing: 8) {
                        if item.id == "downloads", let path = item.revealPath {
                            Button("Bekijk") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        }
                        switch item.action {
                        case .trash: Button("Weggooien") { pending = item }
                        case .command(let command): Button("Kopieer opdracht") { disk.copyCommand(item) }.help(command)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 4)
        .card(padding: 0)
    }

    private var divider: some View {
        Rectangle().fill(Palette.divider).frame(height: 1).padding(.leading, 64)
    }

    private func icon(_ item: CleanupItem) -> String {
        switch item.category {
        case "downloads": "arrow.down.circle"
        case "docker": "shippingbox"
        case "caches": "clock.arrow.circlepath"
        default: "hammer"
        }
    }

    private func row<Action: View>(icon: String, color: Color, title: String, why: String, bytes: UInt64,
                                   @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.12), in: .rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(why)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            Text(Fmt.disk(bytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            action()
                .frame(minWidth: 120, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

extension DiskBucket {
    var color: Color {
        switch self {
        case .apps: Color.adaptive(0x2F6FED, 0x5A8DF2)
        case .documents: Color.adaptive(0xE3A21A, 0xF0B43C)
        case .media: Color.adaptive(0x8E5BD9, 0xA67DE6)
        case .games: Color.adaptive(0x2E9E5B, 0x3DBB6E)
        case .development: Color.adaptive(0x1E8F9E, 0x3DB8C6)
        case .system: Color.adaptive(0x8C93A1, 0x6B717D)
        case .trash: Color.adaptive(0xD9577A, 0xE87A97)
        }
    }

    var icon: String {
        switch self {
        case .apps: "square.grid.2x2.fill"
        case .documents: "doc.fill"
        case .media: "photo.fill"
        case .games: "gamecontroller.fill"
        case .development: "hammer.fill"
        case .system: "gearshape.fill"
        case .trash: "trash.fill"
        }
    }
}
