import Foundation
import XCTest
@testable import KeyBoxCore

final class PasswordChangePolicyTests: XCTestCase {
    func testDecideFieldActionForWrongCurrentPasswordClearsAndFocusesOnlyCurrent() {
        let action = PasswordChangePolicy.decideFieldAction(for: .wrongCurrentPassword)
        XCTAssertEqual(
            action,
            PasswordFieldAction(clearCurrent: true, clearNew: false, clearRepeat: false, focusCurrent: true)
        )
    }

    func testDecideFieldActionForSuccessAfterRekeyAndLockedClearsAllFields() {
        let clearAll = PasswordFieldAction(clearCurrent: true, clearNew: true, clearRepeat: true, focusCurrent: false)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .succeeded), clearAll)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .failedAfterRekey), clearAll)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .vaultLockedOrClosed), clearAll)
    }

    func testDecideFieldActionForValidationSameAndPreRekeyFailurePreservesAllFields() {
        let keepAll = PasswordFieldAction(clearCurrent: false, clearNew: false, clearRepeat: false, focusCurrent: false)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .sameAsCurrent), keepAll)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .validationFailed), keepAll)
        XCTAssertEqual(PasswordChangePolicy.decideFieldAction(for: .failedBeforeRekey), keepAll)
    }

    func testNextFocusOrSubmitTransitions() {
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .current, newEmpty: true, repeatEmpty: true), .new)
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .current, newEmpty: false, repeatEmpty: true), .again)
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .current, newEmpty: false, repeatEmpty: false), .submit)
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .new, newEmpty: false, repeatEmpty: true), .again)
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .new, newEmpty: false, repeatEmpty: false), .submit)
        XCTAssertEqual(PasswordChangePolicy.nextFocusOrSubmit(active: .again, newEmpty: false, repeatEmpty: false), .submit)
    }

    func testPasswordChangeResultOkFlag() {
        XCTAssertTrue(PasswordChangeResult(outcome: .succeeded, message: "ok").ok)
        XCTAssertTrue(PasswordChangeResult(outcome: .failedAfterRekey, message: "keychain").ok)
        XCTAssertFalse(PasswordChangeResult(outcome: .wrongCurrentPassword, message: "wrong").ok)
        XCTAssertFalse(PasswordChangeResult(outcome: .sameAsCurrent, message: "same").ok)
        XCTAssertFalse(PasswordChangeResult(outcome: .validationFailed, message: "short").ok)
        XCTAssertFalse(PasswordChangeResult(outcome: .failedBeforeRekey, message: "fail").ok)
        XCTAssertFalse(PasswordChangeResult(outcome: .vaultLockedOrClosed, message: "locked").ok)
    }

    func testDescribeRekeyErrorReturnsLocalizedChineseWithoutRawNSErrorText() {
        let rawError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteOutOfSpaceError,
            userInfo: [NSLocalizedDescriptionKey: "The operation couldn't be completed. No space left on device"]
        )
        let beforeRekey = PasswordChangePolicy.describeRekeyError(rawError)
        XCTAssertEqual(beforeRekey, "修改失败，主文件仍用原密码。")
        XCTAssertFalse(beforeRekey.contains("operation"))
        XCTAssertFalse(beforeRekey.contains("NSCocoaErrorDomain"))

        let posixMessage = PasswordChangePolicy.describeRekeyError(POSIXError(.EACCES))
        XCTAssertEqual(posixMessage, "修改失败，主文件仍用原密码。")

        let lockedMessage = PasswordChangePolicy.describeRekeyError(VaultError.locked)
        XCTAssertEqual(lockedMessage, "密钥匣已锁定。")

        let afterRekey = PasswordChangePolicy.describeRekeyError(rawError, afterRekey: true)
        XCTAssertEqual(afterRekey, "主密码已修改。钥匙串更新失败，已关闭免密解锁。")
        XCTAssertFalse(afterRekey.contains("operation"))
    }
}
