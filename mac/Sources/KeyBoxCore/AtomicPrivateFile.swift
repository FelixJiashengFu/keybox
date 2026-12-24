import Darwin
import Foundation

/// Writes private files atomically with `0o600` permissions from creation through final commit.
enum AtomicPrivateFile {
    enum Failure: Error, Equatable {
        case openFailed(Int32)
        case alreadyExists
        case linkFailed(Int32)
        case renameFailed(Int32)

        var posixError: NSError {
            switch self {
            case .openFailed(let code), .linkFailed(let code), .renameFailed(let code):
                return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            case .alreadyExists:
                return NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))
            }
        }
    }

    static func write(_ data: Data, to url: URL, creating: Bool = false) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".keybox-\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
        guard fd >= 0 else {
            let err = errno
            throw Failure.openFailed(err)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); Darwin.unlink(temp.path) }
        try file.write(contentsOf: data)
        try file.synchronize()
        if creating {
            guard Darwin.link(temp.path, url.path) == 0 else {
                let err = errno
                if err == EEXIST { throw Failure.alreadyExists }
                throw Failure.linkFailed(err)
            }
        } else {
            guard Darwin.rename(temp.path, url.path) == 0 else {
                let err = errno
                throw Failure.renameFailed(err)
            }
        }
    }
}
