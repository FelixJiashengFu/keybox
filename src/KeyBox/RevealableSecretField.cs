using System.Windows;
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
    bool syncing;

    public bool IsRevealed { get; private set; }
    public string Value => IsRevealed ? plainBox.Text : passwordBox.Password;

    public RevealableSecretField(
        PasswordBox passwordBox,
        TextBox plainBox,
        Button revealButton,
        TextBlock revealGlyph,
        Action<string>? onChanged = null)
    {
        this.passwordBox = passwordBox;
        this.plainBox = plainBox;
        this.revealButton = revealButton;
        this.revealGlyph = revealGlyph;
        this.onChanged = onChanged;

        passwordBox.PasswordChanged += OnPasswordChanged;
        plainBox.TextChanged += OnPlainTextChanged;
        revealButton.Click += OnRevealClick;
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
        revealGlyph.Text = revealed ? "\uED1A" : "\uE890";
        revealButton.ToolTip = revealed ? "隐藏" : "显示";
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
