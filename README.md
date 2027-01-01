# 密钥匣 KeyBox

[![最新版本](https://img.shields.io/github/v/release/FelixJiashengFu/keybox?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC)](https://github.com/FelixJiashengFu/keybox/releases/latest)
[![windows](https://github.com/FelixJiashengFu/keybox/actions/workflows/windows.yml/badge.svg?branch=main)](https://github.com/FelixJiashengFu/keybox/actions/workflows/windows.yml)
[![mac](https://github.com/FelixJiashengFu/keybox/actions/workflows/mac.yml/badge.svg?branch=main)](https://github.com/FelixJiashengFu/keybox/actions/workflows/mac.yml)
[![MIT](https://img.shields.io/github/license/FelixJiashengFu/keybox?label=%E8%AE%B8%E5%8F%AF%E8%AF%81)](LICENSE)

<a href="https://github.com/FelixJiashengFu/keybox#start-of-content" title="打开仓库后，点击右上角的 Star"><img src=".github/star-zh.svg" width="182" height="36" alt="在 GitHub 点星 · keybox"></a>

Windows 和 macOS 上的本地 API 密钥库。粘贴一个 Key 或一段配置，核对识别结果，再加密保存在自己的电脑上。两端使用相同的 `vault.json` 格式，用同一个主密码就能打开。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-list-dark.png">
  <img alt="macOS 上的密钥列表与详情" src="docs/images/mac-list-light.png">
</picture>

## 下载

到[最新版本](https://github.com/FelixJiashengFu/keybox/releases/latest)页面下载，页面上的 `SHA256SUMS.txt` 可以核对文件。

| 平台 | 文件 | 安装 |
| --- | --- | --- |
| Windows x64 | `KeyBox-<版本>-windows-x64.zip` | 解压后运行 `dist\KeyBox.exe`，不需要另装 .NET。运行 `install.ps1` 可安装到当前用户并创建快捷方式。 |
| macOS 13+ | `KeyBox-<版本>-mac-universal.zip` | 解压后把「密钥匣」拖进「应用程序」。Apple 芯片和 Intel 通用。 |

Windows 程序没有代码签名，Mac 应用没有经过 Apple 公证，首次打开时系统会拦一下：

- **Windows**：在 SmartScreen 提示里点「更多信息」→「仍要运行」。
- **macOS**：先打开一次，再到「系统设置」→「隐私与安全性」，点「仍要打开」。

## 能做什么

- **粘贴即识别**：支持原始 Key、`.env`、`export`、`$env:`、请求头和 JSON。内置 [52 个服务商预设](src/KeyBox/Core/Providers.cs)，自动补齐 Base URL、变量名和控制台网址。
- **找得到，用得快**：搜索、置顶和筛选，双击就能复制。复制的 Key 默认 30 秒后从剪贴板清除。
- **接到终端里**：生成 PowerShell、Bash 和 `.env` 行，或写入用户环境变量（Mac 为 `~/.zshrc`）。Windows 还能打开一个只带这个 Key 的临时终端。
- **测一下还能不能用**：17 个服务商有内置连接测试，只在你点击时发送 Key。
- **提醒你更换**：Key 超过 180 天没换会有提示，改备注不会重置时间。
- **备份能导出，也能导回来**：备份始终是加密文件。换电脑时用它恢复，也可以合并到现有密钥库。

## 界面预览

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/windows-create.png" alt="在 Windows 上首次创建密钥匣"><br>
      <b>创建密钥匣</b><br>主密码只用于本机加密。应用不保存它，也没有找回功能。
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/windows-edit.png" alt="粘贴 Key 后自动填充服务商信息"><br>
      <b>新增时自动填充</b><br>按前缀和变量名识别服务商，手动改过的字段会保留。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/windows-rotation.png" alt="超过 180 天未轮换的 Key 显示提醒"><br>
      <b>太久没换的提醒</b><br>用「待轮换」筛选集中处理，更新密钥后提醒消失。
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/windows-import.png" alt="智能粘贴导入预览"><br>
      <b>批量导入预览</b><br>先看掩码和识别结果，再勾选导入。有冲突的条目不会默认勾选。
    </td>
  </tr>
</table>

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

## 更新记录

**1.3.3** 加快两个平台的搜索、筛选和批量粘贴预览。Mac 版连续搜索时沿用列表顺序，复制 Key 后只更新复制时间。Windows 版输入搜索词时不再重复统计整个密钥库。密钥库格式不变。

**1.3.2** 修复 macOS 版列表中选中行的文字在深色模式下难以看清的问题。Windows 版功能与 1.3.0 相同。

**1.3.1** 修复 macOS 版的三个问题：macOS 26 上从搜索框打开新增页时，粘贴的 Key 会进到搜索框；重置筛选后列表错位；选中行里的置顶图标看不见。Windows 版功能与 1.3.0 相同。

**1.3.0** 新增从加密备份恢复、轮换提醒、「待轮换」和「缺变量名」筛选，按钮改为真正的半圆和正圆，并修复了剪贴板占用时卡住界面等问题。

各版本的完整说明见 [Releases](https://github.com/FelixJiashengFu/keybox/releases)。

## 从源码构建

### Windows x64

需要 .NET 10 SDK。加 `-SelfContained` 会带上运行时，和发布的下载包一样。不加则体积更小，但运行时需要 .NET 10 Desktop Runtime。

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

CI 在隔离的 Windows 桌面上运行完整界面检查，包含剪贴板读写、导入预览、备份恢复、自定义地址确认和空闲锁定。应用本身可用 `KeyBox.exe --data <目录>` 指定独立数据目录。

### macOS 13+

```bash
cd mac
swift test
scripts/build-app.sh
```

生成的 `mac/dist/KeyBox-mac.zip` 是通用包，只做了本地签名。需要完整的 Xcode，只装命令行工具不够。macOS 26 及以上在支持的 SDK 下使用 [SwiftUI Liquid Glass](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views)，旧版使用系统材质。Windows 采用 WPF 绘制玻璃风格，关闭系统透明效果时切换为实色。

```bash
# 界面检查：使用临时密钥库，不碰剪贴板
scripts/build-app.sh debug
scripts/ui-snapshot.sh ../shots --skip-clipboard
```

### 更新本页截图

截图来自 CI 的界面检查。手动运行 windows 工作流并勾选 `showcase`，可得到深色、高分辨率的 Windows 截图。本页的 macOS 截图来自手动运行的 mac 工作流（`macos-26`），浅色和深色各保存一套（`20-` 到 `23-` 开头）。

### 维护提供商清单

在 `src/KeyBox/Core/Providers.cs` 中编辑预设，然后运行 `python tools/sync-providers.py` 更新 Swift。运行 `python tools/sync-providers.py --check` 检查两端是否一致。两端都使用 [测试样本](tests/fixtures) 验证旧密钥库兼容性，连接测试使用模拟响应。

## 许可证

[MIT](LICENSE)
