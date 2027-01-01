import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Atomic temp-file-and-rename writer using PID+UUID unique temporary paths so concurrent
/// writers never corrupt each other's staging file.
package enum AtomicFileWriter {
    /// Flushes a file descriptor's data and metadata to stable storage.
    /// On Darwin, prefers `F_FULLFSYNC` and falls back to `fsync` if unsupported.
    package static func fsyncFileDescriptor(_ fd: Int32) {
        #if canImport(Darwin)
        if fcntl(fd, F_FULLFSYNC) == -1 {
            _ = Darwin.fsync(fd)
        }
        #else
        _ = fsync(fd)
        #endif
    }

    /// Flushes a directory's entries to stable storage so renames persist across crashes.
    package static func fsyncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            defer { close(fd) }
            fsyncFileDescriptor(fd)
        }
    }

    package static func write(
        _ data: Data,
        to destination: URL,
        createParentDirectory: Bool = true,
        sync: Bool = false
    ) throws {
        var stream = try AtomicFileStream(
            destination: destination,
            createParentDirectory: createParentDirectory
        )
        try stream.write(data)
        try stream.commit(sync: sync)
    }
}
