namespace KeyBox.Core;

public enum PasswordChangeOutcome
{
    Succeeded,
    WrongCurrentPassword,
    SameAsCurrent,
    ValidationFailed,
    FailedAfterRekey,
    FailedBeforeRekey,
    VaultLockedOrClosed,
}

public readonly record struct PasswordFieldAction(
    bool ClearCurrent,
    bool ClearNew,
    bool ClearRepeat,
    bool FocusCurrent);

public enum PasswordBoxTarget
{
    Current,
    New,
    Repeat,
    Submit,
}

/// <summary>Pure field-retention and Enter-key progression rules for the master password change form.</summary>
public static class PasswordChangePolicy
{
    public static PasswordFieldAction DecideFieldAction(PasswordChangeOutcome outcome) => outcome switch
    {
        PasswordChangeOutcome.Succeeded
            or PasswordChangeOutcome.FailedAfterRekey
            or PasswordChangeOutcome.VaultLockedOrClosed => new(ClearCurrent: true, ClearNew: true, ClearRepeat: true, FocusCurrent: false),
        PasswordChangeOutcome.WrongCurrentPassword => new(ClearCurrent: true, ClearNew: false, ClearRepeat: false, FocusCurrent: true),
        PasswordChangeOutcome.SameAsCurrent
            or PasswordChangeOutcome.ValidationFailed
            or PasswordChangeOutcome.FailedBeforeRekey => new(ClearCurrent: false, ClearNew: false, ClearRepeat: false, FocusCurrent: false),
        _ => new(ClearCurrent: true, ClearNew: true, ClearRepeat: true, FocusCurrent: false),
    };

    public static PasswordBoxTarget NextFocusOrSubmit(PasswordBoxTarget active, bool newEmpty, bool repeatEmpty) => active switch
    {
        PasswordBoxTarget.Current => newEmpty ? PasswordBoxTarget.New : repeatEmpty ? PasswordBoxTarget.Repeat : PasswordBoxTarget.Submit,
        PasswordBoxTarget.New => repeatEmpty ? PasswordBoxTarget.Repeat : PasswordBoxTarget.Submit,
        _ => PasswordBoxTarget.Submit,
    };
}
