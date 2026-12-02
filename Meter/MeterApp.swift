import Sparkle
import SwiftUI
import SystemConfiguration

struct MeterApp: App {
    @State private var monitor = Monitor()
    @State private var disk = DiskModel()
    @State private var access = DiskAccess()
    private let updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    private static var isSnapshotRun: Bool {
        #if DEBUG
        Snapshots.directory != nil
        #else
        false
        #endif
    }

    var body: some Scene {
        Window("Meter", id: "main") {
            ContentView()
                .environment(monitor)
                .environment(disk)
                .disabled(!access.isGranted && !Self.isSnapshotRun)
                .overlay {
                    if !access.isGranted && !Self.isSnapshotRun { DiskAccessGate() }
                }
                .frame(minWidth: 1100, minHeight: 720)
                .task {
                    monitor.start()
                    #if DEBUG
                    if let directory = Snapshots.directory {
                        disk.start()
                        await Snapshots.run(monitor: monitor, disk: disk, into: directory)
                        return
                    }
                    #endif
                    // Pas tellen met het recht; anders vraagt macOS voor elke beschermde map apart.
                    await access.waitUntilGranted()
                    disk.start()
                }
        }
        .defaultSize(width: 1280, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updaterController.updater)
            }
        }
    }
}

enum Screen: Hashable {
    case overview, memory, cpu, disk, processes

    var title: String {
        switch self {
        case .overview: "Overzicht"
        case .memory: "Geheugen"
        case .cpu: "CPU"
        case .disk: "Schijfruimte"
        case .processes: "Alle processen"
        }
    }
}

struct ContentView: View {
    @State private var screen: Screen? = .overview
    @AppStorage("period") private var period: Period = .hour
    @State private var search = ""
    @Environment(DiskModel.self) private var disk

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $screen)
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
        } detail: {
            Group {
                switch screen ?? .overview {
                case .overview: OverviewView(screen: $screen, search: search)
                case .memory: MemoryView(period: period, search: search)
                case .cpu: CPUView(period: period, search: search)
                case .disk: DiskView()
                case .processes: ProcessesView(search: search)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.window)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Periode", selection: $period) {
                        ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help("Periode van de grafieken")
                }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Zoek een app")
        .navigationTitle((screen ?? .overview).title)
        .toolbar(removing: .title)
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            disk.refreshVolume()
        }
    }
}

struct Sidebar: View {
    @Binding var selection: Screen?
    @Environment(Monitor.self) private var monitor
    @Environment(DiskModel.self) private var disk

    var body: some View {
        List(selection: $selection) {
            Label("Overzicht", systemImage: "square.grid.2x2").tag(Screen.overview)
            Section("Bronnen") {
                if let snapshot = monitor.snapshot {
                    let memory = Assessment.memory(snapshot.memory)
                    let cpu = Assessment.cpu(snapshot.cpu.total)
                    row("Geheugen", icon: "memorychip", screen: .memory, level: memory.level, value: memory.short)
                    row("CPU", icon: "cpu", screen: .cpu, level: cpu.level, value: Fmt.percent(snapshot.cpu.total))
                } else {
                    Label("Geheugen", systemImage: "memorychip").tag(Screen.memory)
                    Label("CPU", systemImage: "cpu").tag(Screen.cpu)
                }
                row("Schijfruimte", icon: "internaldrive", screen: .disk, level: Assessment.disk(disk.volume).level,
                    value: Fmt.percent(1 - disk.volume.freeFraction))
            }
            Section("Details") {
                Label {
                    HStack {
                        Text("Alle processen")
                        Spacer()
                        Text("\(monitor.snapshot?.processCount ?? 0)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } icon: {
                    Image(systemName: "list.bullet")
                }
                .tag(Screen.processes)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { DeviceFooter() }
    }

    private func row(_ title: String, icon: String, screen: Screen, level: Level, value: String) -> some View {
        Label {
            HStack {
                Text(title)
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(level.color).frame(width: 6, height: 6)
                    Text(value)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        } icon: {
            Image(systemName: icon)
        }
        .tag(screen)
    }
}

private struct DeviceFooter: View {
    private static let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    private static let detail: String = {
        let chip = Sampler.sysctlString("machdep.cpu.brand_string") ?? "Mac"
        let memory = Fmt.memory(ProcessInfo.processInfo.physicalMemory)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(chip) · \(memory) · macOS \(version.majorVersion).\(version.minorVersion)"
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle().fill(.separator).frame(height: 1).padding(.bottom, 10)
            Text(Self.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(Self.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}
