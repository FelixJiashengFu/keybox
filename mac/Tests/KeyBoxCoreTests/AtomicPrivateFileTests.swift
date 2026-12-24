import Darwin
import Foundation
import XCTest
@testable import KeyBoxCore

final class AtomicPrivateFileTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-atomic-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func tempFiles(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".keybox-") && $0.hasSuffix(".tmp") }
    }

    private func permissions(of url: URL) throws -> Int? {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue
    }

    func testWriteCreatesAndOverwritesWith0600PermissionsAndCleansUpTempFiles() throws {
        let target = dir.appendingPathComponent("secret.dat")
        let first = Data("first-secret".utf8)
        let second = Data("second-secret-payload".utf8)

        try AtomicPrivateFile.write(first, to: target)
        XCTAssertEqual(try Data(contentsOf: target), first)
        XCTAssertEqual(try permissions(of: target), 0o600)
        XCTAssertTrue(try tempFiles(in: dir).isEmpty)

        try AtomicPrivateFile.write(second, to: target)
        XCTAssertEqual(try Data(contentsOf: target), second)
        XCTAssertEqual(try permissions(of: target), 0o600)
        XCTAssertTrue(try tempFiles(in: dir).isEmpty)
    }

    func testWriteCreatingTrueRejectsExistingTargetWithAlreadyExists() throws {
        let target = dir.appendingPathComponent("exclusive.dat")
        let initial = Data("initial".utf8)
        let replacement = Data("replacement".utf8)

        try AtomicPrivateFile.write(initial, to: target, creating: true)
        XCTAssertEqual(try Data(contentsOf: target), initial)
        XCTAssertEqual(try permissions(of: target), 0o600)
        XCTAssertTrue(try tempFiles(in: dir).isEmpty)

        XCTAssertThrowsError(try AtomicPrivateFile.write(replacement, to: target, creating: true)) { error in
            XCTAssertEqual(error as? AtomicPrivateFile.Failure, .alreadyExists)
            let posix = (error as? AtomicPrivateFile.Failure)?.posixError
            XCTAssertEqual(posix?.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(posix?.code, Int(EEXIST))
        }
        XCTAssertEqual(try Data(contentsOf: target), initial)
        XCTAssertTrue(try tempFiles(in: dir).isEmpty)
    }

    func testWriteToMissingDirectoryThrowsOpenFailedWithPOSIXError() throws {
        let missing = dir.appendingPathComponent("nonexistent/secret.dat")
        XCTAssertThrowsError(try AtomicPrivateFile.write(Data("data".utf8), to: missing)) { error in
            XCTAssertEqual(error as? AtomicPrivateFile.Failure, .openFailed(ENOENT))
            let posix = (error as? AtomicPrivateFile.Failure)?.posixError
            XCTAssertEqual(posix?.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(posix?.code, Int(ENOENT))
        }
    }

    func testWriteOverDirectoryThrowsRenameFailedAndCleansUpTempFile() throws {
        let targetDir = dir.appendingPathComponent("occupied")
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        XCTAssertThrowsError(try AtomicPrivateFile.write(Data("data".utf8), to: targetDir)) { error in
            guard case .renameFailed(let code)? = error as? AtomicPrivateFile.Failure else {
                return XCTFail("expected renameFailed, got \(error)")
            }
            let posix = (error as? AtomicPrivateFile.Failure)?.posixError
            XCTAssertEqual(posix?.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(posix?.code, Int(code))
        }
        XCTAssertTrue(try tempFiles(in: dir).isEmpty)
    }

    func testShellProfileMapsOpenFailureToCocoaError() throws {
        guard geteuid() != 0 else { return }
        let readOnlyHome = dir.appendingPathComponent("ro-home")
        try FileManager.default.createDirectory(at: readOnlyHome, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyHome.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyHome.path) }

        let profile = ShellProfile.zshrc(home: readOnlyHome)
        XCTAssertThrowsError(try ShellProfile.set("TEST_API_KEY", to: "sk-demo-value", in: profile)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
    }
}
