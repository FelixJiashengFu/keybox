# 密钥匣 KeyBox

KeyBox 是 Windows 和 macOS 上的本地 API 密钥库。把一个 Key 或一段配置粘贴进来，核对识别结果，再保存。两端沿用相同的 `vault.json` 格式，可以用同一个主密码打开。

**1.2.0** 包含 52 个服务商预设、43 种前缀和 17 个内置连接测试。完整清单见 [Providers.cs](src/KeyBox/Core/Providers.cs)。[下载已发布版本](../../releases)时请核对版本号，也可直接从本分支构建。

### 1.2.0 之后（尚未发布）

- **备份能导出，也能导回来**：首次启动、密钥库损坏时和设置页都可以选择加密备份。先用备份自己的主密码验证，再恢复。解锁状态下可选「合并缺失条目」或「替换当前密钥库」，替换前的版本保留在 `vault.json.bak`，仍用原主密码打开。
- **该换的 Key 会提醒**：单独记录 Key 的轮换时间，改备注不会重置。超过 180 天的条目在列表和详情页提示，侧栏多出「待轮换」和「缺变量名」筛选，设置页可一键跳转。
- **键盘更顺手**：Ctrl+D / ⌘D 以此新建，列表中按 Delete / ⌫ 删除（需确认）。Windows 列表里按 Enter 复制，保存或取消后焦点回到所选条目。
- **导入时不丢勾选**：保存期间窗口保持打开，失败原因就地显示。Windows 粘贴 500 项也不会卡住窗口。
- **更圆的按钮**：Windows 的按钮两端原来是尖的椭圆，现在是真正的半圆。图标按钮是正圆，主按钮带柔光，按下会轻轻回弹（系统关闭动画时不动）。macOS 13–15 也用上了真正的胶囊按钮。
- **细节修正**：剪贴板被占用时不再卡界面，退出时仍会短暂重试清除。空闲锁定不受系统时间回拨影响。较短的 Key 掩码只露出首尾各 2 位。搜索支持全角空格。小屏幕上窗口不会超出工作区。

### 1.2.0 升级亮点

- **体验与界面焕新**：Windows 与 macOS 全部按钮升级为圆润胶囊风格（macOS 26 适配 Liquid Glass 胶囊，macOS 13–15 保持统一胶囊圆角）。卡片、横幅与提示条圆角同步柔和化，并支持语义化提示等级（成功 / 信息 / 错误）。
- **快速筛选胶囊与模板新建**：侧栏新增 `全部` / `置顶` / `可测` 筛选胶囊，可与搜索叠加；右键条目支持「以此新建（保留配置）」，清空 Key 后直接打开新草稿。
- **密钥库概览、相对时间与加密备份导出**：设置页展示本地条目健康概览（总数 / 置顶 / 可测 / 未填变量名 / 超 180 天未更新）并提供「导出加密备份…」（始终只复制已加密的 `vault.json`，拒绝覆盖活动库及 `.bak`，macOS 保持 `0o600` 权限）；详情页底部显示相对更新时间和超过 180 天的轮换提醒。
- **更稳的编辑、保存与恢复**：全链路异步串行写入（不卡界面）+ `EntryCollection` 批量刷新、未保存改动离开确认与空闲自动锁定内存加密草稿恢复、引导式锁屏损坏恢复与仅结构变更轮换 `.bak`、批量导入分拣工具栏与冲突徽标、主密码与编辑 Key 内联显隐切换、首次创建实时强度提示、可取消连接测试与并发 DeepSeek 探针、30 秒显隐与剪贴板实时倒计时横幅。
- **安全与现代化**：macOS 数据目录与密钥库强制 `0o700`/`0o600` POSIX 权限；免密解锁移至后台线程；Windows `user32.dll` 全面迁移至 `[LibraryImport]`；macOS 迁移至 `.foregroundStyle`、`Task.sleep(for:)`、Swift `Regex` 与 macOS 13 兼容的 `onChangeCompat`。

## 界面预览

![创建密钥匣](docs/images/create-vault.png)

首次使用时设置主密码创建密钥匣。主密码只用于本机加密，应用不保存它，也没有找回功能。

![密钥列表与详情](docs/images/key-list.png)

主界面左侧是搜索和密钥列表，右侧显示选中 Key 的掩码、Base URL、环境变量、控制台网址和连接测试。复制、临时终端和复制配置行都在详情页。在详情页点「置顶」或右键列表条目，可以把常用的 Key 固定在列表最前；置顶状态随条目一起加密保存，Windows 和 Mac 两端通用。

![新增 Key 自动填充](docs/images/key-edit-autofill.png)

粘贴一条 Key 后会按前缀识别服务商，并补齐名称、Base URL、环境变量名和控制台网址；手动改过的字段会保留。

![智能粘贴导入预览](docs/images/smart-paste-preview.png)

粘贴多条配置时先显示掩码预览，核对服务商识别结果再导入。Windows 按 Ctrl+Shift+V，macOS 按 ⇧⌘V。

## 先试一次智能粘贴

解锁后，Windows 按 **Ctrl+Shift+V**，Mac 按 **⇧⌘V**。也可以在新增或编辑页的 Key 栏粘贴一条记录。以下均为示例值。

```dotenv
export DEEPSEEK_API_KEY='demo-deepseek'
$env:GITHUB_TOKEN = 'demo-github'
TAVILY_API_KEY=demo-tavily
```

- **单条**打开未保存的草稿。可用原始 Key、环境变量赋值、`Authorization: Bearer …`、`x-api-key: …`、`x-goog-api-key: …`、`api-key: …`。也可粘贴形如 `{"HF_TOKEN":"demo-hf"}` 的扁平 JSON 对象。
- **多条**先显示掩码、变量名和服务商。相同值只保留一份，已保存的 Key 不能再次导入。检查勾选项后点「导入所选」。粘贴单个已保存的 Key 会直接定位到它。
- **自动填充**会参考密钥前缀、变量名、所选服务商和手动填写的官方 HTTPS 主机，补齐名称、Base URL、变量名和控制台网址。手动修改的字段会保留。普通 `sk-` 无法区分多家服务商，建议一起粘贴变量名。信息冲突时请核对目标。
- **解析范围**为单行可见 ASCII 密钥，每条最长 16 KiB，每批不超过 256 KiB、500 项。只解析字面量，跳过命令、变量展开、非密钥变量及不支持的内容。不会执行粘贴的脚本，也不会采纳粘贴配置中的地址。若要使用自定义地址，请手动填写。
- **从环境变量导入**会在你点击后扫描 Windows 用户环境变量，或 Mac 的常用 shell 配置文件和进程环境。导入不会删除原来的明文配置。

## 使用已保存的 Key

| 操作 | Windows | macOS |
| --- | --- | --- |
| 新增 / 编辑 / 以此新建 | Ctrl+N / Ctrl+E / Ctrl+D | ⌘N / ⌘E / ⌘D |
| 保存 / 取消编辑 | Ctrl+S / Esc | ⌘S / Esc |
| 智能粘贴 / 从环境变量导入 | Ctrl+Shift+V / Ctrl+Shift+I | ⇧⌘V / ⇧⌘I |
| 聚焦搜索与列表导航 | Ctrl+F；搜索框按 ↓ 进列表、首行按 ↑ 回搜索框；Esc 先清空搜索再重置筛选 | ⌘F |
| 删除（需确认） | 列表中按 Delete | 列表中按 ⌫ |
| 复制 | 搜索框或列表按 Enter、双击或 Ctrl+Shift+C | 搜索框按 Return、双击或 ⇧⌘C |
| 设置 / 立即锁定 | Ctrl+,（设置窗口按 Esc 关闭） / Ctrl+L | ⌘, / ⌘L |
| 写入持久变量 | Windows 用户环境变量 | `~/.zshrc` |
| 免密解锁（可选） | Windows DPAPI | Touch ID 或 Mac 登录密码、钥匙串 |
| 数据目录 | `%APPDATA%\KeyBox` | `~/Library/Application Support/KeyBox` |

**仅本次使用**可在 Windows 详情页点「临时 PowerShell」。确认后打开一个不加载用户配置的新终端，直接设置所选的环境变量。Key 不经过命令行参数、剪贴板或注册表。该终端和它启动的程序都能读取变量，锁定密钥匣不会撤销已传出的值。用完请关闭这些进程。

**复制配置**可生成 Bash 和 .env 行，Windows 另有 PowerShell 行。粘贴命令可能在终端历史中留下明文。写入用户环境变量或 shell 配置也会留下明文，Mac 更新时还会备份原文件到 `.zshrc.keybox.bak`。仅密钥类变量名（例如 `MY_API_KEY`、`MY_TOKEN`、`MY_SECRET`）启用这些操作。

**连接测试**只在你点击时发送 Key。17 个预设提供内置测试，包括 OpenAI、Anthropic、DeepSeek、Gemini、GitHub 和 Cerebras。其他预设支持保存和填充。自定义的 OpenAI 兼容服务可填写 HTTPS Base URL。测试列出模型、查询账号或验证令牌，DeepSeek 成功后还会查询余额。成功仅表示接口返回了预期格式，不能证明所有权限或额度可用。

## 安全和备份

- 新库使用 AES-256-GCM 和 PBKDF2-HMAC-SHA256（60 万次迭代）。请使用独立的长主密码，至少 8 位。应用不保存主密码，没有找回功能。
- 解锁前检查文件大小、算法参数、盐和随机数长度。加密文件上限 16 MiB，迭代次数允许 10 万至 500 万。
- 保存时通过临时文件替换主文件，通常上一版保存在 `vault.json.bak`。**成功修改主密码时**，自动备份也换成用新密码加密的当前快照。自行复制到其他地方的旧备份仍可用旧密码打开。跨设备迁移时，在旧设备的设置页「导出加密备份…」，到新设备首次启动时选「从加密备份恢复…」。也可以关闭应用后直接复制加密的 `vault.json`。保留原件直到验证成功。
- 默认空闲 5 分钟后锁定，系统锁屏、睡眠或断开会话时也会锁定。Key 编辑时隐藏，临时显示在切换应用或 30 秒后取消。
- 复制 Key 默认 30 秒后清除，锁定或退出也会尝试清除本次复制的内容。Windows 请求排除系统剪贴板历史与云同步，Mac 标记为隐藏和临时内容。其他进程或剪贴板工具仍可能读取它。应用不会在后台监听剪贴板。
- 内置连接测试拒绝重定向、账号密码式 URL、查询参数和片段。HTTP 仅允许 `localhost`、`127.0.0.1`、`[::1]`。更换预设地址、使用自定义地址或检测到服务商不一致时，每次都需确认接收方。响应上限 2 MiB，界面不回显原始错误正文。
- Windows 免密解锁默认关闭。用同一 Windows 用户身份运行的程序也可能使用 DPAPI 解开保存在本机的密钥。锁定无法保护已经交给其他程序的明文。

## 安装和开发

### Windows x64

从源码构建需要 .NET 10 SDK。普通包需要 .NET 10 Desktop Runtime，自包含包可单独运行。

```powershell
dotnet run --project tests/KeyBox.Tests
./build.ps1 -SelfContained
./install.ps1
```

安装前先关闭旧版。安装脚本会更新 `%LOCALAPPDATA%\Programs\KeyBox\KeyBox.exe` 和快捷方式，不替换密钥库。运行 `./install.ps1 -Uninstall` 卸载，保留密钥库。

```powershell
# 使用独立临时库，保留本机剪贴板
dotnet run --project tests/KeyBox.UiSmoke -- dist/KeyBox.exe shots --skip-clipboard
```

CI 在隔离的 Windows 桌面上运行完整界面检查，包含剪贴板读写、导入预览、自定义地址确认和空闲锁定。应用本身可用 `KeyBox.exe --data <目录>` 指定独立数据目录。

### macOS 13+

```bash
cd mac
swift test
scripts/build-app.sh
```

将 `mac/dist/KeyBox-mac.zip` 解压，把「密钥匣」拖进「应用程序」。通用包包含 Apple 芯片和 Intel 二进制，仅做了本地签名，未经 Apple 公证。请核对下载来源。macOS 26 在支持的 SDK 下使用 [SwiftUI Liquid Glass](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views)，旧版使用系统材质。Windows 采用 WPF 绘制玻璃风格，关闭系统透明效果时切换为实色。

### 维护提供商清单

在 `src/KeyBox/Core/Providers.cs` 中编辑预设，然后运行 `python tools/sync-providers.py` 更新 Swift。运行 `python tools/sync-providers.py --check` 检查两端是否一致。两端都使用 [测试样本](tests/fixtures) 验证旧密钥库兼容性，连接测试使用模拟响应。

## 许可证

[MIT](LICENSE)
