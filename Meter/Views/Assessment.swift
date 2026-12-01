import SwiftUI

/// Zet de metingen om in een oordeel in gewone woorden.
enum Assessment {
    static func memory(_ memory: MemorySnapshot) -> (level: Level, label: String, short: String) {
        switch memory.pressure {
        case .normal: (.good, "Druk normaal", "Normaal")
        case .warning: (.attention, "Druk verhoogd", "Verhoogd")
        case .critical: (.alarm, "Geheugen vol", "Vol")
        }
    }

    static func cpu(_ total: Double) -> (level: Level, label: String) {
        if total < 0.5 { return (.good, "Rustig") }
        if total < 0.8 { return (.attention, "Druk bezig") }
        return (.alarm, "Vol belast")
    }

    static func disk(_ volume: VolumeInfo) -> (level: Level, label: String) {
        let free = volume.freeFraction
        if free > 0.15 { return (.good, "Ruim") }
        if free > 0.10 { return (.attention, "Raakt vol") }
        if free > 0.05 { return (.attention, "Bijna vol") }
        return (.alarm, "Vol")
    }

    static func diskSentence(_ volume: VolumeInfo) -> String {
        let free = volume.freeFraction
        if free > 0.15 { return "Ruimte genoeg." }
        if free > 0.10 { return "Raakt vol. Onder de 10% vrij heeft macOS weinig ruimte voor updates en swap." }
        return "Bijna vol. Met minder dan 10% vrij heeft macOS weinig ruimte voor updates en swap."
    }

    static func memoryNote(_ memory: MemorySnapshot, top: AppGroup?) -> AttributedString {
        var text: String
        switch memory.pressure {
        case .normal:
            text = "Er is ruimte genoeg."
            if memory.compressed > memory.total / 5 {
                text += " macOS perst wel \(Fmt.memory(memory.compressedOriginal)) aan app-geheugen samen tot \(Fmt.memory(memory.compressed))."
            }
        case .warning:
            text = "macOS moet hard werken om alles kwijt te kunnen."
            if let top { text += " **\(top.name)** gebruikt het meest: \(Fmt.memory(top.memory))." }
        case .critical:
            text = "Het geheugen is op."
            if let top { text += " Sluit **\(top.name)** (\(Fmt.memory(top.memory))) als je die niet nodig hebt." }
        }
        if memory.swapUsed > 1_073_741_824 {
            text += " Er staat \(Fmt.memory(memory.swapUsed)) in swap op de schijf."
        }
        return AttributedString(bold: text)
    }

    static func cpuNote(top: AppGroup?, cores: Int, total: Double) -> AttributedString {
        if let top, top.cpu >= 0.8 {
            return AttributedString(bold: "**\(top.name)** gebruikt \(Fmt.cores(top.cpu)) van de \(cores) kernen.")
        }
        return AttributedString(bold: "Geen app vraagt veel. Alles samen gebruikt \(Fmt.percent(total)).")
    }

    /// De zin bovenaan het overzicht.
    static func verdict(memory: MemorySnapshot, cpu: Double, topCPU: AppGroup?, cores: Int, volume: VolumeInfo) -> AttributedString {
        var issues: [String] = []
        switch memory.pressure {
        case .normal: break
        case .warning: issues.append("**het geheugen raakt krap**")
        case .critical: issues.append("**het geheugen is vol**")
        }
        if volume.total > 0, volume.freeFraction < 0.10 {
            issues.append("**de schijf is \(Fmt.percent(1 - volume.freeFraction)) vol**")
        }
        if cpu > 0.6, let topCPU, topCPU.cpu / Double(cores) > 0.25 {
            issues.append("**\(topCPU.name) gebruikt \(Fmt.cores(topCPU.cpu)) van de \(cores) kernen**")
        }

        let text: String
        switch issues.count {
        case 0:
            text = "Je Mac draait goed. Er vraagt niets om aandacht."
        case 1:
            text = "Je Mac draait goed. Eén ding vraagt aandacht: \(issues[0])."
        default:
            let words = ["", "", "Twee", "Drie"]
            let list = issues.dropLast().joined(separator: ", ") + " en " + issues.last!
            text = "\(words[min(issues.count, 3)]) dingen vragen aandacht: \(list)."
        }
        return AttributedString(bold: text)
    }
}
