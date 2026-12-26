# Meter

Een overzicht van geheugen, CPU en schijfruimte voor macOS, in gewone woorden. Bedoeld als duidelijker alternatief
voor Activiteitenweergave.

- **Overzicht**: één zin over hoe de Mac ervoor staat, drie kaarten en de apps die het meest kosten.
- **Geheugen**: de verdeling Apps, Gecomprimeerd, Systeem, Cache en Vrij met uitleg, de geheugendruk over tijd en
  de grootste gebruikers.
- **CPU**: wie de CPU gebruikte over tijd, de kernen, en de zwaarste apps als deel van de hele Mac.
- **Schijfruimte**: waar de ruimte heen gaat en wat er waarschijnlijk zonder gevolgen weg kan.
- **Alle processen**: per app opengeklapt, met stoppen via het contextmenu.

Hulpprocessen tellen mee bij hun app: alles binnen dezelfde buitenste `.app` is één app.

## Installeren

Download de nieuwste DMG van [Releases](https://github.com/fbdegroot/Meter/releases/latest), open hem en sleep
`Meter.app` naar `/Applications`. De app is ondertekend met een Developer ID, genotariseerd door Apple, en werkt
zichzelf bij via Sparkle (dagelijks, of met *Check for Updates…* in het app-menu).

Of in één keer, met het commando `meter` erbij:

```bash
scripts/install.sh
```

## Release

`Releases/release.sh` doet wat het voor Peek doet: bouwen, ondertekenen met de Developer ID, notariseren, een DMG
maken, die ondertekenen voor Sparkle, `Releases/appcast.xml` bijwerken, committen, pushen en een GitHub-release
maken. Geïnstalleerde Meters zien de nieuwe versie bij hun volgende check.

```bash
Releases/release.sh          # de versie uit project.yml
Releases/release.sh 0.2.0    # nieuwe versie, buildnummer gaat vanzelf omhoog
```

Het notarisatieprofiel (`AC_PASSWORD`), het Developer ID-certificaat en de Sparkle-sleutel zijn dezelfde als die van
Peek; de publieke sleutel staat in `project.yml`.

## Commando `meter`

`scripts/install.sh` zet de app in `/Applications` en maakt `~/.local/bin/meter` (`--from-source` bouwt hem zelf).
Dat commando start geen venster en geeft dezelfde metingen als tekst of JSON:

```bash
meter                      # overview: oordeel, geheugen, CPU, schijf, apps die het meest kosten
meter memory               # verdeling met uitleg, druk, swap, grootste apps
meter cpu --seconds 5      # CPU totaal en per kern, zwaarste apps
meter processes CAS.Tool   # processen per app met werkmap, opdracht, starttijd en pid
meter disk --rescan        # waar de ruimte heen gaat en wat er weg kan
meter processes --json     # alles ook als JSON
```

Intern is het `Meter.app/Contents/MacOS/Meter cli <opdracht>` (`Meter/main.swift`).

## Bouwen

```bash
xcodegen generate
xcodebuild -project Meter.xcodeproj -scheme Meter -derivedDataPath build build
open build/Build/Products/Debug/Meter.app
```

Het project staat in `project.yml`; `Meter.xcodeproj` maakt `xcodegen` daaruit.

## Hoe het meet

| Wat | Bron |
|-----|------|
| Geheugenverdeling | `host_statistics64` (dezelfde tellers als Activiteitenweergave) |
| Geheugendruk | `kern.memorystatus_vm_pressure_level` en `kern.memorystatus_level` |
| CPU per kern | `host_processor_info`, verschil tussen twee metingen |
| Processen | `/bin/ps` (ziet ook processen van root); geheugen per eigen proces via `proc_pid_rusage` |
| CPU per proces | verschil in CPU-tijd uit `ps` tussen twee metingen |
| Schijf | alle mappen in de thuismap, `/Applications` en `/opt/homebrew`; de rest is Systeemdata |

De telling van de schijf wordt bewaard in `~/Library/Application Support/Meter/disk-scan.json` en is zes uur geldig.
Een kloon (een kopie die op APFS zijn inhoud deelt met het origineel) telt één keer mee, bij de map die de telling het
eerst tegenkomt (`Meter/Disk/CloneLedger.swift`). Een map die je in Per pad los laat meten, telt alleen klonen binnen
zichzelf één keer.
Zonder Volledige schijftoegang telt Meter een deel van de bibliotheek niet mee; dat valt dan onder Systeemdata.

## Nakijken zonder schermopname

Een debug-build tekent elk scherm, licht en donker, naar PNG en stopt daarna:

```bash
build/Build/Products/Debug/Meter.app/Contents/MacOS/Meter --snapshots /tmp/meter-shots
```
