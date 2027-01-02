import AppKit
import KeyBoxCore
import SwiftUI
import UniformTypeIdentifiers

struct BackupRestoreSheet: View {
    enum Mode {
        case locked(replacingExisting: Bool)
        case unlocked
    }

    /// Exported backups are .json. The automatic vault.json.bak has its own extension and must be selectable too.
    static let fileTypes: [UTType] = [.json] + [UTType(filenameExtension: "bak")].compactMap { $0 }

    let url: URL
    let mode: Mode
    let onSubmit: (String, Bool) async -> (message: String, ok: Bool)

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var revealed = false
    @State private var replaceVault = false
    @State private var working = false
    @State private var errorMessage: String?
    @FocusState private var passwordFocused: Bool

    private var isUnlockedMode: Bool {
        if case .unlocked = mode { return true }
        return false
    }

    private var isDestructive: Bool {
        isUnlockedMode && replaceVault
    }

    private var heading: String {
        isUnlockedMode ? "从加密备份导入/恢复" : "从加密备份恢复"
    }

    private var subtitle: String {
        switch mode {
        case .unlocked:
            return "输入该备份文件的主密码。系统会先验证解密，再按所选方式合并或替换当前密钥库。"
        case .locked(replacingExisting: true):
            return "输入该备份文件的主密码。验证通过后会将损坏的 vault.json 另存为备份副本，并恢复解锁。"
        case .locked(replacingExisting: false):
            return "输入该备份文件的主密码。验证通过后会写入本机 vault.json 并直接解锁。"
        }
    }

    private var confirmTitle: String {
        if working {
            if isUnlockedMode { return replaceVault ? "正在替换…" : "正在合并…" }
            return "正在恢复…"
        }
        if isUnlockedMode { return replaceVault ? "替换密钥库" : "合并条目" }
        return "恢复并解锁"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(heading)
                .font(.title3.weight(.semibold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 3) {
                Text("已选备份文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(url.lastPathComponent)
                    .font(.callout.weight(.semibold))
                Text(url.path)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )

            if isUnlockedMode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("恢复方式")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("恢复方式", selection: $replaceVault) {
                        Text("合并缺失条目（推荐）").tag(false)
                        Text("替换当前密钥库").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .disabled(working)

                    Text(replaceVault
                         ? "将用备份中的全部条目替换当前密钥库，并切换到备份文件的主密码。替换前会把当前 vault.json 备存为 vault.json.bak，那份仍用现在的主密码打开。"
                         : "仅导入当前密钥库中尚未存在的条目；保留现有条目与当前主密码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("该备份文件的主密码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Group {
                        if revealed {
                            TextField("", text: $password)
                        } else {
                            SecureField("", text: $password)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .privacySensitive()
                    .focused($passwordFocused)
                    .disabled(working)
                    .onSubmit(submit)

                    Button { revealed.toggle() } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                    }
                    .modifier(VaultAction(prominent: false, round: true))
                    .disabled(working)
                    .help(revealed ? "隐藏" : "显示")
                    .accessibilityLabel(revealed ? "隐藏备份主密码" : "显示备份主密码")
                }
            }

            if let errorMessage {
                ErrorNotice(message: errorMessage)
            }

            HStack {
                if working {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .modifier(VaultAction(prominent: false))
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button(confirmTitle, role: isDestructive ? .destructive : nil, action: submit)
                    .modifier(VaultAction(destructive: isDestructive))
                    .keyboardShortcut(.defaultAction)
                    .disabled(working)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 440)
        .onAppear { passwordFocused = true }
        .interactiveDismissDisabled(working)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealed = false }
        .onDisappear { password = "" }
    }

    private func submit() {
        guard !working else { return }
        guard !password.isEmpty else {
            errorMessage = "请输入该备份文件的主密码。"
            passwordFocused = true
            return
        }
        working = true
        errorMessage = nil
        let submittedPassword = password
        let shouldReplace = isUnlockedMode && replaceVault
        Task {
            let result = await onSubmit(submittedPassword, shouldReplace)
            working = false
            if result.ok {
                password = ""
                dismiss()
            } else {
                errorMessage = result.message
                passwordFocused = true
            }
        }
    }
}
