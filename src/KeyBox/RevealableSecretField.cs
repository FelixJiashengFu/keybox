using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace KeyBox;

/// <summary>A PasswordBox with a plain-text twin and an eye button that switches between them.</summary>
sealed class RevealableSecretField
{
    readonly PasswordBox passwordBox;
    readonly TextBox plainBox;
    readonly Button revealButton;
    readonly TextBlock revealGlyph;
    readonly Action<string>? onChanged;
    readonly string? secretLabel;
    bool syncing;

    public bool IsRevealed { get; private set; }
    public string Value => IsRevealed ? plainBox.Text : passwordBox.Password;

    public RevealableSecretField(
        PasswordBox passwordBox,
        TextBox plainBox,
        Button revealButton,
        TextBlock revealGlyph,
        Action<string>? onChanged = null,
        string? secretLabel = null)
    {
        this.passwordBox = passwordBox;
        this.plainBox = plainBox;
        this.revealButton = revealButton;
        this.revealGlyph = revealGlyph;
        this.onChanged = onChanged;
        this.secretLabel = secretLabel;

        passwordBox.PasswordChanged += OnPasswordChanged;
        plainBox.TextChanged += OnPlainTextChanged;
        revealButton.Click += OnRevealClick;
        UpdateRevealMetadata(revealed: false);
    }

    public bool Owns(object sender) => sender == passwordBox || sender == plainBox;

    public void SetEnabled(bool enabled)
    {
        passwordBox.IsEnabled = enabled;
        plainBox.IsEnabled = enabled;
        revealButton.IsEnabled = enabled;
    }

    public void SetValue(string value)
    {
        syncing = true;
        try
        {
            passwordBox.Password = value;
            plainBox.Text = IsRevealed ? value : "";
        }
        finally { syncing = false; }
    }

    public void Clear()
    {
        syncing = true;
        try
        {
            passwordBox.Clear();
            plainBox.Clear();
        }
        finally { syncing = false; }
    }

    public void SetRevealed(bool revealed)
    {
        syncing = true;
        try
        {
            if (revealed)
            {
                if (!IsRevealed) plainBox.Text = passwordBox.Password;
                passwordBox.Visibility = Visibility.Collapsed;
                plainBox.Visibility = Visibility.Visible;
            }
            else
            {
                if (IsRevealed) passwordBox.Password = plainBox.Text;
                plainBox.Clear(); // keep no readable copy behind a hidden box
                plainBox.Visibility = Visibility.Collapsed;
                passwordBox.Visibility = Visibility.Visible;
            }
            IsRevealed = revealed;
        }
        finally { syncing = false; }
        UpdateRevealMetadata(revealed);
    }

    void UpdateRevealMetadata(bool revealed)
    {
        revealGlyph.Text = revealed ? "\uED1A" : "\uE890";
        revealButton.ToolTip = revealed ? "隐藏" : "显示";
        if (!string.IsNullOrEmpty(secretLabel))
            AutomationProperties.SetName(revealButton, revealed ? $"隐藏{secretLabel}" : $"显示{secretLabel}");
    }

    public void Toggle()
    {
        SetRevealed(!IsRevealed);
        if (IsRevealed)
        {
            plainBox.Focus();
            plainBox.CaretIndex = plainBox.Text.Length;
        }
        else
        {
            passwordBox.Focus();
        }
    }

    public void Focus()
    {
        if (IsRevealed) plainBox.Focus();
        else passwordBox.Focus();
    }

    public void SelectAllAndFocus()
    {
        if (IsRevealed)
        {
            plainBox.SelectAll();
            plainBox.Focus();
        }
        else
        {
            passwordBox.SelectAll();
            passwordBox.Focus();
        }
    }

    void OnPasswordChanged(object sender, RoutedEventArgs e)
    {
        if (syncing) return;
        onChanged?.Invoke(passwordBox.Password);
    }

    void OnPlainTextChanged(object sender, TextChangedEventArgs e)
    {
        if (syncing) return;
        syncing = true;
        try { passwordBox.Password = plainBox.Text; }
        finally { syncing = false; }
        onChanged?.Invoke(plainBox.Text);
    }

    void OnRevealClick(object sender, RoutedEventArgs e) => Toggle();
}

/// <summary>Updates the shared 8-character minimum and confirmation-match cues for password creation and change forms.</summary>
static class PasswordValidationCues
{
    public static void Update(TextBlock lengthCue, TextBlock matchCue, string password, string confirm)
    {
        if (password.Length >= 8)
        {
            lengthCue.Text = $"✓ 已满足至少 8 位（{password.Length} 位）";
            lengthCue.SetResourceReference(TextBlock.ForegroundProperty, "SystemFillColorSuccessBrush");
        }
        else
        {
            lengthCue.Text = password.Length == 0 ? "○ 至少 8 位字符" : $"○ 至少 8 位字符（还差 {8 - password.Length} 位）";
            lengthCue.SetResourceReference(TextBlock.ForegroundProperty, "TextFillColorSecondaryBrush");
        }

        if (confirm.Length == 0)
        {
            matchCue.Text = "○ 两次输入一致";
            matchCue.SetResourceReference(TextBlock.ForegroundProperty, "TextFillColorSecondaryBrush");
        }
        else if (password == confirm)
        {
            matchCue.Text = "✓ 两次输入一致";
            matchCue.SetResourceReference(TextBlock.ForegroundProperty, "SystemFillColorSuccessBrush");
        }
        else
        {
            matchCue.Text = "✗ 两次输入不一致";
            matchCue.SetResourceReference(TextBlock.ForegroundProperty, "SystemFillColorCriticalBrush");
        }
    }
}
