import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Noncopyable atomic streaming file writer backed by a PID+UUID sibling temporary file.
///
/// Streams bytes directly to a newly created temporary file descriptor and atomically renames
/// it into place on `commit(sync:)`. If the stream is abandoned or an error occurs before
/// `commit(sync:)` completes, `deinit` closes the descriptor and unlinks the temporary file.
package struct AtomicFileStream: ~Copyable, Sendable {
    package let destination: URL
    package let tempURL: URL
    private var fd: Int32
    private var committed: Bool = false

    package init(destination: URL, createParentDirectory: Bool = true) throws {
        if createParentDirectory {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let tmp = URL(fileURLWithPath: "\(destination.path).tmp.\(pid).\(UUID().uuidString)")
        let mode: mode_t = S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH
        let descriptor = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        if descriptor < 0 {
            throw Self.posixError(path: tmp.path, code: errno)
        }
        self.destination = destination
        self.tempURL = tmp
        self.fd = descriptor
    }

    deinit {
        if fd >= 0 {
            _ = close(fd)
        }
        if !committed {
            _ = unlink(tempURL.path)
        }
    }

    /// Writes all bytes from `buffer` to the temporary file, retrying short writes and `EINTR`.
    package mutating func write(_ buffer: UnsafeRawBufferPointer) throws {
        guard fd >= 0 && !committed else {
            throw Self.posixError(path: tempURL.path, code: EBADF)
        }
        guard !buffer.isEmpty, let base = buffer.baseAddress else { return }
        var written = 0
        while written < buffer.count {
            #if canImport(Darwin)
            let n = Darwin.write(fd, base.advanced(by: written), buffer.count - written)
            #else
            let n = Glibc.write(fd, base.advanced(by: written), buffer.count - written)
            #endif
            if n > 0 {
                written += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                throw Self.posixError(path: tempURL.path, code: n == 0 ? EIO : errno)
            }
        }
    }

    /// Writes `data` to the temporary file.
    package mutating func write(_ data: Data) throws {
        try data.withUnsafeBytes { try write($0) }
    }

    /// Writes `count` bytes starting at `bytes` to the temporary file.
    package mutating func write(bytes: UnsafeRawPointer, count: Int) throws {
        guard count >= 0 else {
            throw POSIXError(.EINVAL)
        }
        guard count > 0 else { return }
        try write(UnsafeRawBufferPointer(start: bytes, count: count))
    }

    /// Optionally flushes data to stable storage, closes the descriptor, and atomically
    /// renames the sibling temporary file onto `destination`.
    package consuming func commit(sync: Bool = false) throws {
        var stream = self
        guard stream.fd >= 0 && !stream.committed else {
            throw Self.posixError(path: stream.destination.path, code: EBADF)
        }
        if sync {
            AtomicFileWriter.fsyncFileDescriptor(stream.fd)
        }
        let closeResult = close(stream.fd)
        stream.fd = -1
        if closeResult != 0 {
            throw Self.posixError(path: stream.tempURL.path, code: errno)
        }
        if rename(stream.tempURL.path, stream.destination.path) != 0 {
            throw Self.posixError(path: stream.destination.path, code: errno)
        }
        stream.committed = true
        if sync {
            AtomicFileWriter.fsyncDirectory(stream.destination.deletingLastPathComponent())
        }
    }

    private static func posixError(path: String, code: Int32) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "\(path): \(String(cString: strerror(code)))"]
        )
    }
}
