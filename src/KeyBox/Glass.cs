using Microsoft.Win32;
using System.Windows;
using System.Windows.Media;

namespace KeyBox;

/// <summary>Local glass layers, never a capture of the desktop or another window.</summary>
static class Glass
{
    public static void Apply(ResourceDictionary resources)
    {
        var highContrast = SystemParameters.HighContrast;
        const string prefs = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
        var dark = Registry.GetValue(prefs, "AppsUseLightTheme", 1) is 0;
        var solid = highContrast || Registry.GetValue(prefs, "EnableTransparency", 1) is 0;
        static Color Hex(string text) => (Color)ColorConverter.ConvertFromString("#" + text);
        static SolidColorBrush Solid(string text)
        {
            var brush = new SolidColorBrush(Hex(text));
            brush.Freeze();
            return brush;
        }
        static LinearGradientBrush Wash(double angle, params string[] stops)
        {
            var brush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(angle, 1) };
            for (int i = 0; i < stops.Length; i++)
                brush.GradientStops.Add(new(Hex(stops[i]), (double)i / (stops.Length - 1)));
            brush.Freeze();
            return brush;
        }

        var paper = new SolidColorBrush(Hex(dark ? "242830" : "FDFEFF"));
        var baseColor = new SolidColorBrush(Hex(dark ? "161B24" : "EAF1F8"));
        resources["Stage"] = highContrast ? SystemColors.WindowBrush : solid ? baseColor :
            dark ? Wash(.78, "112237", "223D51", "172337", "171C2B", "29263A") :
            Wash(.78, "98C9EB", "D1E9F7", "E6EDF9", "F2F5FA", "D9E4F6");
        resources["Ribbon"] = solid ? Brushes.Transparent : dark ?
            Wash(.6, "003C80FA", "29379BCF", "7170B4DC", "183F8CF5", "004F61A9") :
            Wash(.6, "00F3FEFF", "89FFFFFF", "ACF9FEFF", "485CB6EF", "00809FE9");
        resources["Pane"] = highContrast ? SystemColors.WindowBrush : solid ? paper :
            dark ? Wash(.36, "D72D3949", "A51C2735", "DC1E2330") : Wash(.36, "CCFFFFFF", "8FF3FAFF", "C9F8FCFF");
        resources["Edge"] = highContrast ? SystemColors.WindowTextBrush : solid ? SystemColors.ActiveBorderBrush :
            dark ? Wash(.85, "7AE4FBFF", "1BFBFDFF", "0DFFFFFF", "448EA8BA") :
            Wash(.85, "FFFFFFFF", "BFFFFFFF", "4695B8D3", "CBFFFFFF");
        resources["ReadingSurface"] = highContrast ? SystemColors.WindowBrush : paper;
        resources["ControlTint"] = highContrast ? SystemColors.ControlBrush : solid ? baseColor :
            dark ? Wash(0, "BB4B576A", "98404D5F", "B3394455") : Wash(0, "F8FFFFFF", "B9FFFFFF", "DBF1F7FD");
        resources["ControlLine"] = highContrast ? SystemColors.ControlTextBrush :
            dark ? Wash(.1, "8DB4C6DC", "445C728A", "5170889C") : Wash(.1, "E6FFFFFF", "667996B8", "969FBAD1");
        resources["PrimaryTint"] = highContrast ? SystemColors.HighlightBrush : Wash(0, "5AA9FF", "266FDE", "2269D8", "1F62CF"); // light on top only: white text needs 4.5:1
        resources["PrimaryGlow"] = solid ? null : Solid(dark ? "664A9BFF" : "593B8BF2");
        resources["PrimaryText"] = highContrast ? SystemColors.HighlightTextBrush : Brushes.White;
        // SystemFillColorCriticalBrush is dark red (#C42B1C) in light mode and light red (#FF99A4) in dark mode.
        resources["DangerText"] = highContrast ? SystemColors.HighlightTextBrush : dark ? Solid("1A0A0C") : Brushes.White;
        resources["DangerGlow"] = solid ? null : Solid(dark ? "55FF99A4" : "55C42B1C");
        resources["HoverSheen"] = solid ? Brushes.Transparent :
            Wash(.4, "79FFFFFF", "0DF2FAFF", "22B4EDFF");
        resources["FocusLine"] = highContrast ? SystemColors.HighlightBrush :
            Solid(dark ? "8BC9FF" : "075BAE");
        resources["WarningForeground"] = highContrast ? SystemColors.WindowTextBrush :
            Solid(dark ? "FFB77D" : "904D00");
        resources["WarningBadgeBackground"] = highContrast ? SystemColors.WindowBrush :
            Solid(dark ? "3D2914" : "FFDCC3");
        resources["WarningBorder"] = highContrast ? SystemColors.WindowTextBrush :
            Solid(dark ? "80FE932C" : "99FE932C");
        resources["WarningCardBackground"] = highContrast ? SystemColors.WindowBrush :
            Solid(dark ? "1FFE932C" : "33FFDCC3");
        resources["RecoverySurface"] = highContrast ? SystemColors.WindowBrush :
            Solid(dark ? "28C83C4B" : "C4FFF1F2");
        resources["RecoveryBorder"] = highContrast ? SystemColors.WindowTextBrush :
            Solid(dark ? "5CE0606E" : "B8FECDD3");
        resources["RecoveryAccentSurface"] = highContrast ? SystemColors.HighlightBrush :
            Solid(dark ? "333B82F6" : "E6EFF6FF");
        resources["RecoveryAccentBorder"] = highContrast ? SystemColors.HighlightBrush :
            Solid(dark ? "6660A5FA" : "CCBFDBFE");
        resources["RecoveryAccentText"] = highContrast ? SystemColors.HighlightTextBrush :
            Solid(dark ? "93C5FD" : "1D4ED8");
    }
}
