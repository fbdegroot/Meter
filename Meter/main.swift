import Foundation

// `Meter cli <opdracht>` is het commando `meter`: dezelfde metingen als tekst of JSON, zonder venster.
// Alles anders start de app.
if CommandLine.arguments.dropFirst().first == "cli" {
    exit(await CLI.run(Array(CommandLine.arguments.dropFirst(2))))
}
MeterApp.main()
