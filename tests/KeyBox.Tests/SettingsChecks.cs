using KeyBox.Core;

static class SettingsChecks
{
    public static void Run(Action<string, bool> check)
    {
        Console.WriteLine("Settings password-change policy");

        var wrong = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.WrongCurrentPassword);
        check("wrong current password clears and focuses only CurrentBox",
            wrong == new PasswordFieldAction(ClearCurrent: true, ClearNew: false, ClearRepeat: false, FocusCurrent: true));

        var succeeded = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.Succeeded);
        check("successful password change clears all fields",
            succeeded == new PasswordFieldAction(ClearCurrent: true, ClearNew: true, ClearRepeat: true, FocusCurrent: false));

        var afterRekey = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.FailedAfterRekey);
        check("post-rekey device unlock failure still clears all fields",
            afterRekey == new PasswordFieldAction(ClearCurrent: true, ClearNew: true, ClearRepeat: true, FocusCurrent: false));

        var locked = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.VaultLockedOrClosed);
        check("locking or closing clears all fields",
            locked == new PasswordFieldAction(ClearCurrent: true, ClearNew: true, ClearRepeat: true, FocusCurrent: false));

        var same = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.SameAsCurrent);
        var beforeRekey = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.FailedBeforeRekey);
        var validation = PasswordChangePolicy.DecideFieldAction(PasswordChangeOutcome.ValidationFailed);
        var keepAll = new PasswordFieldAction(ClearCurrent: false, ClearNew: false, ClearRepeat: false, FocusCurrent: false);
        check("same-password, validation, and pre-rekey failures preserve fields",
            same == keepAll && beforeRekey == keepAll && validation == keepAll);

        check("Enter in CurrentBox moves to NewBox when NewBox is empty",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.Current, newEmpty: true, repeatEmpty: true) == PasswordBoxTarget.New);
        check("Enter in CurrentBox moves to RepeatBox when only RepeatBox is empty",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.Current, newEmpty: false, repeatEmpty: true) == PasswordBoxTarget.Repeat);
        check("Enter in CurrentBox submits when NewBox and RepeatBox are already filled",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.Current, newEmpty: false, repeatEmpty: false) == PasswordBoxTarget.Submit);
        check("Enter in NewBox moves to RepeatBox when RepeatBox is empty",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.New, newEmpty: false, repeatEmpty: true) == PasswordBoxTarget.Repeat);
        check("Enter in NewBox submits when RepeatBox is filled",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.New, newEmpty: false, repeatEmpty: false) == PasswordBoxTarget.Submit);
        check("Enter in RepeatBox submits",
            PasswordChangePolicy.NextFocusOrSubmit(PasswordBoxTarget.Repeat, newEmpty: false, repeatEmpty: false) == PasswordBoxTarget.Submit);
    }
}
