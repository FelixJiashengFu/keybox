# Cross-Platform UI Parity Checklist (Windows & macOS)

Windows (`src/KeyBox`) and macOS (`mac/Sources/KeyBox`) share one encrypted `vault.json` format and interaction model. Use this checklist when adding or reviewing UI features to keep both native clients aligned while preserving OS-native conventions.

## 1. Lock Screen & First-Run Vault Creation
- [ ] **Initial focus**: Focus starts in the master password field whenever the lock screen appears.
- [ ] **First-run Enter / Return**: When creating a vault (`Confirm` field visible) and the confirmation field is empty, pressing Enter / Return in the master password field moves focus to the confirmation field instead of submitting a premature mismatch error.
- [ ] **Submit on Enter / Return**: Pressing Enter / Return in the confirmation field (or in the master password field when unlocking or when confirmation is non-empty) submits the form.
- [ ] **Validation rules**: Master password requires at least 8 characters when creating; empty password is rejected on unlock; mismatch shows a clear inline error.
- [ ] **Lock cleanup**: Locking immediately clears active clipboard copies owned by KeyBox, discards unsaved edit drafts, clears the search query, hides any revealed key, and returns to the lock screen.
- [ ] **Auto-lock**: Locks after configured idle timeout, screen lock, sleep, or session switch.

## 2. Search & Sidebar Counts
- [ ] **Live filtering**: Search matches across `Name`, `Provider`, `EnvVar`, `BaseUrl`, and `Notes` (case-insensitive; terms separated by any whitespace, including the full-width space).
- [ ] **Filtered count ratio**:
  - When vault is empty: count indicator is hidden/empty.
  - When unfiltered (or all entries match): shows total count (Windows: `"{total} 个"`, macOS: `"\(total) 个 Key · 双击复制"`).
  - When search filters the list: shows filtered ratio (Windows: `"{shown} / {total}"`, macOS: `"\(shown) / \(total) 个 Key · 双击复制"`).
- [ ] **Empty search list text**: Shows `"没有匹配的 Key"` in the sidebar when `entries` is non-empty and search yields zero matches, and `"保存的 Key 会列在这里"` when the vault is empty.
- [ ] **Search submit & list navigation**: Pressing Enter / Return in the search field copies the currently selected entry's key. On Windows, pressing `Down` in `SearchBox` moves focus into `EntryList` where `Enter` copies the selected key and `Up` on row 0 returns focus to `SearchBox`; pressing `Esc` in `SearchBox` clears text first and resets the active filter to `All` second.

## 3. Keyboard Shortcuts
All unlocked-mode shortcuts require the vault to be unlocked. Shortcuts marked **View only** must be disabled while `EditView` is open (`draft != null`) so text editing is never interrupted and unsaved drafts cannot be lost.

| Action | Windows | macOS | Scope & Guardrails |
| --- | --- | --- | --- |
| New API Key | `Ctrl+N` | `⌘N` | Unlocked, view only (`draft == null`) |
| Edit selected entry | `Ctrl+E` | `⌘E` | Unlocked, view only, requires active selection |
| Duplicate draft (`以此新建`) | `Ctrl+D` | `⌘D` | Unlocked, view only, requires active selection |
| Delete selected entry | `Delete` (list focused) | `⌫` (list focused) | Unlocked, view only, always confirmed |
| Save draft | `Ctrl+S` | `⌘S` | Unlocked, edit mode only (`draft != null`) |
| Cancel edit | `Esc` | `Esc` | Unlocked, edit mode only (`draft != null`) |
| Smart Paste (`智能粘贴`) | `Ctrl+Shift+V` | `⇧⌘V` | Unlocked, view only |
| Import from environment | `Ctrl+Shift+I` | `⇧⌘I` | Unlocked, view only |
| Copy selected API Key | `Ctrl+Shift+C` | `⇧⌘C` | Unlocked, view only, requires active selection |
| Focus search | `Ctrl+F` | `⌘F` | Unlocked, view only |
| Settings | `Ctrl+,` | `⌘,` | Unlocked, view only |
| Close Settings | `Esc` | `Esc` / `⌘W` | Settings window; Windows ignores `Esc` while a dropdown is open or password rekeying is running |
| Lock immediately | `Ctrl+L` | `⌘L` | Unlocked (any mode) |

- [ ] **Tooltips & menus**: Toolbar/detail buttons document their platform shortcut in tooltips (and `CommandMenu("密钥")` on macOS lists Copy, Edit, Duplicate Draft, Pin/Unpin, Delete, and Lock with proper disabled states), and `README.md` reflects the full shortcut table.

## 4. Empty States & Terminology
- [ ] **Standardized terminology**: Smart Paste is consistently labeled `"智能粘贴"` across toolbars, menus, empty states, import preview titles, and edit hints on both platforms.
- [ ] **Empty vault state**: Shows `"还没有保存任何 API Key"` with onboarding copy and side-by-side `"新增"`, `"智能粘贴"`, and `"环境变量"` action buttons.
- [ ] **Filtered / search-empty state (`entries > 0`, no selection)**: Shows `"没有选中的 Key"` and filter-aware copy that explains whether search and/or the active filter pill (`"置顶"` / `"可测"` / `"待轮换"` / `"缺变量名"`) hid all keys, hides creation and `"智能粘贴"` buttons, and offers a one-click `"重置筛选"` button in both the sidebar overlay and detail empty view (disabled while editing or saving) that clears search, restores `"全部"`, and selects the first visible entry.

## 5. Detail Header & Pin State
- [ ] **Header actions**: The detail header surfaces Pin/Unpin, Edit (`Ctrl+E` / `⌘E`), Duplicate Draft (`以此新建`, `Ctrl+D` / `⌘D`), and Delete (always confirmed via dialog). Duplicate and Delete are icon-only with a tooltip and an accessibility label, so the name stays readable at the minimum window width.
- [ ] **Duplicate names**: A copy is named `"X 副本"`, then `"X 副本 2"`, never `"X 副本 副本"`. Cancelling an untouched copy closes it without a prompt.
- [ ] **Rotation cues**: Ages count calendar days since `secretRotatedAt` (falling back to `updated`). At 180 days both platforms show the row icon, the `"待轮换"` pill and the detail banner. Metadata-only edits do not reset the age.
- [ ] **Header deduplication**: The secondary `Provider` subtitle beneath `DisplayName` is hidden whenever `Provider` is empty or equals `DisplayName`.
- [ ] **Pin highlight**: The detail header pin button visually highlights with an active accent tint when `Pinned` is true and returns to standard button styling when unpinned.
- [ ] **Pin ordering & persistence**: Pinned entries sort ahead of unpinned entries (alphabetically within each group in `zh-CN` locale), update live without losing selection under `"全部"`, immediately leave the list and reconcile selection when unpinned under `"置顶"`, and persist in `vault.json` across both platforms.

## 6. Copy & Clipboard Security
- [ ] **Masked by default**: Keys are masked in `DetailView` and `EditView`; revealing temporarily shows the key for 30 seconds and auto-hides on app deactivation or entry switch. Masks show 4+4 characters, 2+2 for keys shorter than 20, and nothing for 12 or fewer.
- [ ] **Quick copy gestures**: Double-clicking a list row, pressing Enter/Return in search (or Enter in `EntryList` on Windows), clicking the Copy button, or pressing `Ctrl+Shift+C` / `⇧⌘C` copies the selected key and shows a confirmation toast.
- [ ] **Auto-clear & privacy**: Copied secrets expire after the configured clipboard timer (default 30 s) unless overwritten by newer clipboard content, and opt out of OS clipboard history/sync (Windows clipboard exclusion formats; macOS concealed & transient pasteboard types).

## 7. Backup Import & Restore
- [ ] **Entry points**: `"从加密备份恢复…"` on the create screen and in the damaged-vault panel; `"从加密备份导入/恢复…"` in Settings.
- [ ] **Verify first**: The backup must decrypt with its own master password before any file changes. A damaged `vault.json` is archived as `vault.json.corrupt.<time>`.
- [ ] **Merge (default)** adds entries whose ID and key are both new, and keeps the current master password. **Replace** rotates the current vault to `vault.json.bak`, which still opens with the previous master password.
- [ ] **No edits meanwhile**: No other save may start while entries are being merged or replaced (macOS Settings is not app-modal).

## 8. Intentional Platform Differences
Keep these native conventions distinct rather than forcing artificial uniformity:
- Modifier keys: `Ctrl` on Windows vs `⌘` on macOS.
- Device quick unlock: Windows DPAPI vs macOS Touch ID / Keychain.
- Environment integration: Windows User Environment (`HKCU\Environment`) and temporary PowerShell vs macOS `~/.zshrc` (with `.zshrc.keybox.bak` backup).
- Visual surfaces: WPF glass styling vs macOS SwiftUI Liquid Glass / system materials.
- Dialog & form footers: Windows places the primary action on the left (with `IsDefault="True"` in modal dialogs) and Cancel on the right (`IsCancel="True"`) across `BackupRestoreWindow`, `ImportWindow`, and `EditView`; macOS places Cancel on the left and the primary action (`.defaultAction`) on the right across `BackupRestoreSheet`, `ImportSheet`, and `DetailView`.

## 9. Buttons
- [ ] **Shape**: Labelled buttons are capsules with true half-circle ends; icon-only buttons are circles (Windows: `Pill` and the `RoundButton` style, macOS: `VaultAction(round: true)`). Do not set a large fixed `CornerRadius` in WPF: it draws pointed, elliptical ends.
- [ ] **Press feedback**: Buttons shrink slightly and spring back, except when the system asks for reduced motion.
- [ ] **Contrast**: White labels sit on fills of at least 4.5:1; only the top third of the primary gradient is lighter.
