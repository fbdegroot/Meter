import AppKit
import Observation
import SwiftUI

/// Volledige schijftoegang. macOS heeft geen functie om dat te vragen; de gangbare manier is een bestand proberen te
/// openen dat alleen met dat recht leesbaar is, zoals de toestemmingendatabase van macOS zelf.
/// Een mislukte poging toont geen melding.
@MainActor
@Observable
final class DiskAccess {
    private(set) var isGranted = DiskAccess.check()

    static func check() -> Bool {
        let h = NSHomeDirectory()
        // Alleen leesbaar met Volledige schijftoegang. Wat op deze Mac bestaat, beslist; ontbreekt alles, dan geen recht.
        let probes = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            h + "/Library/Safari/Bookmarks.plist",
            h + "/Library/Mail",
        ]
        for probe in probes {
            let handle = open(probe, O_RDONLY)
            if handle >= 0 {
                close(handle)
                return true
            }
        }
        return false
    }

    /// Kijkt elke seconde opnieuw, tot het recht er is. Daarna gaat de app vanzelf verder.
    func waitUntilGranted() async {
        while !isGranted {
            try? await Task.sleep(for: .seconds(1))
            isGranted = DiskAccess.check()
        }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

/// Over de hele app zolang Volledige schijftoegang ontbreekt. Niet weg te klikken: zonder het recht vraagt macOS
/// voor elke beschermde map apart om toestemming, en klopt de telling van de schijf niet.
struct DiskAccessGate: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.25)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Meter heeft Volledige schijftoegang nodig")
                            .font(.system(size: 18, weight: .bold))
                        Text("Zonder dat recht kan Meter niet alle mappen tellen, en vraagt macOS voor elke map apart om toestemming.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Klik op **Open Systeeminstellingen**.")
                    step(2, "Zet **Meter** aan in de lijst. Staat Meter er niet tussen, klik dan op **+** en kies Meter, of sleep Meter uit Finder in de lijst.")
                    step(3, "Meter gaat daarna vanzelf verder.")
                }
                HStack(spacing: 10) {
                    Button("Open Systeeminstellingen") { DiskAccess.openSettings() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .fixedSize()
                    Button("Toon Meter in Finder") { DiskAccess.revealApp() }
                        .controlSize(.large)
                        .fixedSize()
                    Spacer()
                    ProgressView().controlSize(.small)
                    Text("Wacht op toestemming…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .frame(width: 600)
            .background(Palette.card, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.cardBorder) }
            .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
        }
        .ignoresSafeArea()
        // Alles eronder blijft onbereikbaar: klikken en scrollen gaan naar deze laag.
        .contentShape(.rect)
        .onTapGesture {}
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Palette.blue, in: Circle())
            Text(text)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
