import Foundation

public enum PasswordChangeOutcome: Equatable, Sendable {
    case succeeded
    case wrongCurrentPassword
    case sameAsCurrent
    case validationFailed
    case failedAfterRekey
    case failedBeforeRekey
    case vaultLockedOrClosed
}

public struct PasswordChangeResult: Equatable, Sendable {
    public let outcome: PasswordChangeOutcome
    public let message: String

    public var ok: Bool {
        outcome == .succeeded || outcome == .failedAfterRekey
    }

    public init(outcome: PasswordChangeOutcome, message: String) {
        self.outcome = outcome
        self.message = message
    }
}

public struct PasswordFieldAction: Equatable, Sendable {
    public let clearCurrent: Bool
    public let clearNew: Bool
    public let clearRepeat: Bool
    public let focusCurrent: Bool

    public init(clearCurrent: Bool, clearNew: Bool, clearRepeat: Bool, focusCurrent: Bool) {
        self.clearCurrent = clearCurrent
        self.clearNew = clearNew
        self.clearRepeat = clearRepeat
        self.focusCurrent = focusCurrent
    }
}

public enum PasswordBoxTarget: Equatable, Sendable {
    case current
    case new
    case again
    case submit
}

/// Pure field-retention, Enter-key progression, and localized error copy rules for master password changes.
public enum PasswordChangePolicy {
    public static func decideFieldAction(for outcome: PasswordChangeOutcome) -> PasswordFieldAction {
        switch outcome {
        case .succeeded, .failedAfterRekey, .vaultLockedOrClosed:
            return PasswordFieldAction(clearCurrent: true, clearNew: true, clearRepeat: true, focusCurrent: false)
        case .wrongCurrentPassword:
            return PasswordFieldAction(clearCurrent: true, clearNew: false, clearRepeat: false, focusCurrent: true)
        case .sameAsCurrent, .validationFailed, .failedBeforeRekey:
            return PasswordFieldAction(clearCurrent: false, clearNew: false, clearRepeat: false, focusCurrent: false)
        }
    }

    public static func nextFocusOrSubmit(active: PasswordBoxTarget, newEmpty: Bool, repeatEmpty: Bool) -> PasswordBoxTarget {
        switch active {
        case .current:
            if newEmpty { return .new }
            if repeatEmpty { return .again }
            return .submit
        case .new:
            return repeatEmpty ? .again : .submit
        case .again, .submit:
            return .submit
        }
    }

    /// Maps rekey failure errors to a localized Chinese recovery message without raw NSError/OS text.
    public static func describeRekeyError(_ error: Error, afterRekey: Bool = false) -> String {
        if afterRekey {
            return "主密码已修改。钥匙串更新失败，已关闭免密解锁。"
        }
        if let vaultError = error as? VaultError, vaultError == .locked {
            return "密钥匣已锁定。"
        }
        return "修改失败，主文件仍用原密码。"
    }
}
