import Darwin
import Foundation
import Synchronization

/// Telt de ruimte van bestanden op, met elke kloon één keer. Een kopie op APFS deelt zijn inhoud met het origineel,
/// maar `totalFileAllocatedSize` geeft voor allebei de volledige grootte: zeventien buildmappen van samen 2 GB
/// leken zo 19 GB. Eén ledger hoort bij één telling; de kloon telt mee bij de map die hem het eerst tegenkomt.
final class CloneLedger: Sendable {
    /// De eigenschappen die `bytes(of:values:)` nodig heeft.
    static let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .mayShareFileContentKey]

    private struct Clone: Hashable {
        let device: Int32
        let id: UInt64
    }

    private let seen = Mutex<Set<Clone>>([])

    /// De ruimte die dit bestand aan de telling toevoegt: nul voor een kloon die al geteld is, nil als het geen
    /// gewoon bestand is.
    func bytes(of url: URL, values: URLResourceValues) -> UInt64? {
        guard values.isRegularFile == true, let size = values.totalFileAllocatedSize else { return nil }
        guard values.mayShareFileContent == true, let clone = Self.clone(at: url) else { return UInt64(size) }
        return seen.withLock { $0.insert(clone).inserted } ? UInt64(size) : 0
    }

    /// Klonen van hetzelfde bestand hebben hetzelfde nummer zolang hun inhoud gelijk is.
    private static func clone(at url: URL) -> Clone? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_DEVID)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        // De lengte, het nummer van de schijf en het nummer van de kloon, zonder tussenruimte.
        var buffer = [UInt8](repeating: 0, count: 16)
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return getattrlist(path, &request, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
        }
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            guard raw.loadUnaligned(as: UInt32.self) == 16 else { return nil }
            let id = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
            return id == 0 ? nil : Clone(device: raw.loadUnaligned(fromByteOffset: 4, as: Int32.self), id: id)
        }
    }
}
