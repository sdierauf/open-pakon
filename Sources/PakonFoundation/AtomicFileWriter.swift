import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Atomic temp-file-and-rename writer using PID+UUID unique temporary paths so concurrent
/// writers never corrupt each other's staging file.
public enum AtomicFileWriter {
    /// Flushes a file descriptor's data and metadata to stable storage.
    /// On Darwin, prefers `F_FULLFSYNC` and falls back to `fsync` if unsupported.
    public static func fsyncFileDescriptor(_ fd: Int32) {
        #if canImport(Darwin)
        if fcntl(fd, F_FULLFSYNC) == -1 {
            _ = Darwin.fsync(fd)
        }
        #else
        _ = fsync(fd)
        #endif
    }

    /// Flushes a directory's entries to stable storage so renames persist across crashes.
    public static func fsyncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            defer { close(fd) }
            fsyncFileDescriptor(fd)
        }
    }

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
                fsyncFileDescriptor(fh.fileDescriptor)
                try fh.close()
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
            if sync {
                fsyncDirectory(destination.deletingLastPathComponent())
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
