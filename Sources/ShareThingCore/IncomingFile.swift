import CoreServices
import CryptoKit
import Foundation

/// A file being received. It is written next to its destination and moved into place once verified.
final class IncomingFile {
    let size: Int64
    let destination: URL
    private(set) var received: Int64 = 0
    private let partial: URL
    private let handle: FileHandle
    private var hash = SHA256()

    init(size: Int64, destination: URL) throws {
        self.size = size
        self.destination = destination
        let folder = destination.deletingLastPathComponent()
        partial = folder.appendingPathComponent(".incoming-\(UUID().uuidString)")
        // Whatever is here is left over from an attempt that didn't finish.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let space = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = space.volumeAvailableCapacityForImportantUsage, free > 0, free < size {
            throw ShareError("There isn't enough disk space.")
        }
        try Data().write(to: partial)
        handle = try FileHandle(forWritingTo: partial)
    }

    func append(_ bytes: Data) throws {
        received += Int64(bytes.count)
        guard received <= size else { throw ShareError("The file is larger than announced.") }
        hash.update(data: bytes)
        try handle.write(contentsOf: bytes)
    }

    func finish(sha256: Data) throws {
        try handle.close()
        guard received == size, Data(hash.finalize()) == sha256 else {
            throw ShareError("The file was damaged on the way.")
        }
        // Mark it as downloaded, so that macOS checks it before it can run.
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeInstantMessageAttachment as String,
            kLSQuarantineAgentNameKey as String: "ShareThing",
        ]
        var file = partial
        try file.setResourceValues(values)
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: partial)
    }
}
