import Foundation

/// Atomic temp-file-and-rename writer using PID+UUID unique temporary paths so concurrent
/// writers never corrupt each other's staging file.
public enum AtomicFileWriter {
    public static func write(
        _ data: Data,
        to destination: URL,
        createParentDirectory: Bool = true,
        sync: Bool = false
    ) throws {
        let fm = FileManager.default
        if createParentDirectory {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let tmp = URL(fileURLWithPath: "\(destination.path).tmp.\(pid).\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: [])
            if sync {
                let fh = try FileHandle(forUpdating: tmp)
                defer { try? fh.close() }
                try fh.synchronize()
            }
            if rename(tmp.path, destination.path) != 0 {
                let code = errno
                try? fm.removeItem(at: tmp)
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: "\(destination.path): \(String(cString: strerror(code)))"]
                )
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
