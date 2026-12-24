# CI only: switches the hosted runner to dark apps and a larger, scaled display before the README screenshots.
# Keep this file pure ASCII: Windows PowerShell 5.1 reads scripts as the ANSI code page.
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'This changes display settings. It is only meant for CI.' }

Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' AppsUseLightTheme 0 -Type DWord

Add-Type -Namespace KeyBox -Name Display -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint action, int value, IntPtr data, uint flags);
[DllImport("user32.dll")] public static extern uint GetDpiForSystem();
'@
try { Set-DisplayResolution -Width 1920 -Height 1080 -Force } catch { Write-Warning "resolution unchanged: $_" }
# SPI_SETLOGICALDPIOVERRIDE: steps relative to the recommended scale (100% -> 125% -> 150%).
$changed = [KeyBox.Display]::SystemParametersInfo(0x009F, 2, [IntPtr]::Zero, 1)
Start-Sleep -Seconds 3
Add-Type -AssemblyName System.Windows.Forms
Write-Host "scale changed: $changed, screen: $([System.Windows.Forms.Screen]::PrimaryScreen.Bounds)"
powershell -NoProfile -Command "Add-Type -Namespace K -Name D -MemberDefinition '[DllImport(""user32.dll"")] public static extern uint GetDpiForSystem();'; 'new process DPI: ' + [K.D]::GetDpiForSystem()"
