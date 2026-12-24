import AppKit
import KeyBoxCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @EnvironmentObject var model: VaultModel
    let entry: ApiEntry
    @State private var confirmZshrc = false
    @State private var confirmTest = false
    @State private var pendingOrigin: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header

                if entry.isStale() {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        Text("该密钥已 \(entry.secretAgeDays()) 天未轮换（超过 \(VaultStats.staleDaysThreshold) 天），建议前往控制台轮换后更新。")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if VaultModel.isWebURL(entry.consoleUrl), let url = URL(string: entry.consoleUrl.trimmed) {
                            Button("打开控制台") { NSWorkspace.shared.open(url) }
                                .modifier(VaultSecondaryAction())
                                .controlSize(.small)
                        }
                        Button("更新密钥") { model.beginEdit(entry) }
                            .modifier(VaultSecondaryAction())
                            .controlSize(.small)
                            .disabled(model.saving)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.32)))
                }

                Card("API KEY") {
                    HStack(spacing: 10) {
                        Text(model.revealed ? entry.key : entry.maskedKey)
                            .font(.system(size: 14, design: .monospaced))
                            .privacySensitive()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if model.revealed {
                            RevealCountdownLabel(countdown: model.countdown)
                        }
                        Button { model.toggleReveal() } label: {
                            Image(systemName: model.revealed ? "eye.slash" : "eye")
                        }
                        .modifier(VaultSecondaryAction())
                        .help(model.revealed ? "隐藏" : "显示 30 秒")
                        Button { model.copyKey(entry) } label: { Label("复制", systemImage: "doc.on.doc") }
                            .modifier(VaultAction())
                            .help("复制 Key（⇧⌘C）")
                    }
                }

                if !entry.baseUrl.isEmpty {
                    Card("BASE URL") {
                        HStack {
                            Text(entry.baseUrl).font(monoFont).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button { model.copyPlain(entry.baseUrl, " Base URL") } label: { Label("复制", systemImage: "doc.on.doc") }
                                .modifier(VaultSecondaryAction())
                        }
                    }
                }

                if !entry.envVar.isEmpty {
                    Card("环境变量") {
                        Text(entry.envVar).font(monoFont).textSelection(.enabled)
                        HStack {
                            Button { model.copyExport(entry) } label: { Label("复制 export 行", systemImage: "terminal") }
                                .modifier(VaultSecondaryAction())
                            Button { model.copyDotEnv(entry) } label: { Label("复制 .env 行", systemImage: "doc.plaintext") }
                                .modifier(VaultSecondaryAction())
                            Button { confirmZshrc = true } label: { Label("写入 ~/.zshrc", systemImage: "square.and.pencil") }
                                .modifier(VaultSecondaryAction())
                        }
                        .disabled(!EnvScanner.isSecretName(entry.envVar) || !Snippets.isKey(entry.key))
                        .padding(.top, 4)
                        Text(model.zshrcStatus(entry)).font(.caption).foregroundStyle(.secondary)
                    }
                }

                if VaultModel.isWebURL(entry.consoleUrl), let url = URL(string: entry.consoleUrl.trimmed) {
                    Card("控制台") {
                        Link(entry.consoleUrl, destination: url)
                    }
                }

                if !entry.notes.isEmpty {
                    Card("备注") {
                        Text(entry.notes).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }

                Card("连接测试") {
                    let testEligibility = KeyTester.eligibility(entry)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Button {
                            if let origin = testEligibility.confirmationTarget {
                                pendingOrigin = origin
                                confirmTest = true
                            } else {
                                model.test(entry)
                            }
                        } label: { Label("测试这个 Key", systemImage: "bolt") }
                            .modifier(VaultSecondaryAction())
                            .disabled(!testEligibility.canTest || model.testing)
                        if model.testing {
                            ProgressView().controlSize(.small)
                            Button("取消") { model.cancelTest() }
                                .modifier(VaultSecondaryAction())
                        }
                        testText(testEligibility)
                    }
                    if testEligibility.canTest {
                        let target = entry.baseUrl.isEmpty ? (Providers.find(entry.provider)?.baseUrl ?? "") : entry.baseUrl
                        let action = entry.provider == "DeepSeek" ? "点击后发送 Key 并查询余额" : "点击后发送 Key"
                        Text(verbatim: action + "  ·  " + target)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                Text(meta).font(.caption).foregroundStyle(.tertiary).padding(.leading, 4)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
        .alert("确认接收 Key 的地址", isPresented: $confirmTest) {
            Button("取消", role: .cancel) { pendingOrigin = nil }
            Button("发送并测试", role: .destructive) {
                if let origin = pendingOrigin { model.test(entry, confirmedOrigin: origin) }
                pendingOrigin = nil
            }
        } message: {
            Text(verbatim: "这是自定义地址，或识别信息与预设不一致。目标会收到完整 Key，请确认可信。\n\n" + (pendingOrigin ?? ""))
        }
        .alert("写入 ~/.zshrc？", isPresented: $confirmZshrc) {
            Button("写入") { model.writeToZshrc(entry) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会在 ~/.zshrc 里写一行 export \(entry.envVar)=…（已经有就替换），原文件另存为 .zshrc.keybox.bak。注意那是明文文件，你账户下的程序都能读到；新开的终端才会生效。")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Avatar(entry: entry, size: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayName).font(.system(size: 24, weight: .semibold)).lineLimit(1)
                if !entry.provider.isEmpty && entry.provider != entry.displayName {
                    Text(entry.provider).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Button { Task { await model.togglePin(entry) } } label: {
                    Label(entry.pinLabel, systemImage: entry.pinSymbol)
                }
                .modifier(PinAction(pinned: entry.pinned))
                .disabled(model.saving)
                .help(entry.pinned ? "取消置顶，回到普通排序" : "置顶，排在列表最前面")
                Button { model.beginEdit(entry) } label: { Label("编辑", systemImage: "pencil") }
                    .modifier(VaultSecondaryAction())
                    .disabled(model.saving)
                    .help("编辑（⌘E）")
                Button { model.beginDuplicate(entry) } label: { Label("以此新建", systemImage: "plus.square.on.square") }
                    .modifier(VaultSecondaryAction())
                    .disabled(model.saving)
                    .help("以此新建（保留配置，⌘D）")
                Button { model.requestDelete(entry) } label: { Label("删除", systemImage: "trash") }
                    .modifier(VaultSecondaryAction())
                    .disabled(model.saving)
            }
            .layoutPriority(1)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder private func testText(_ eligibility: KeyTester.Eligibility) -> some View {
        if let r = model.testResult {
            Text((r.ok ? "✓ " : "✗ ") + r.message).foregroundStyle(r.ok ? .green : .red)
                .fixedSize(horizontal: false, vertical: true)
        } else if !eligibility.canTest {
            Text(eligibility.unavailableReason ?? "暂不支持连接测试。").foregroundStyle(.secondary)
        }
    }

    private static let metaDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = .autoupdatingCurrent
        return f
    }()

    private var meta: String {
        let f = Self.metaDateFormatter
        let copied = entry.lastCopied.map { f.string(from: $0) } ?? "从未"
        let age = ApiEntry.relativeAge(for: entry)
        return "创建于 \(f.string(from: entry.created))　·　修改于 \(f.string(from: entry.updated))　·　密钥轮换 \(age)　·　上次复制 \(copied)"
    }
}

private struct RevealCountdownLabel: View {
    @ObservedObject var countdown: CountdownState

    var body: some View {
        if countdown.revealSecondsRemaining > 0 {
            Text("\(countdown.revealSecondsRemaining) 秒")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

struct EditView: View {
    @EnvironmentObject var model: VaultModel
    @Binding var draft: ApiEntry
    @FocusState private var focus: Focus?

    enum Focus { case key, name }

    private func field(_ path: KeyPath<ApiEntry, String>, _ changed: DraftFill.Field) -> Binding<String> {
        Binding(get: { draft[keyPath: path] }, set: { model.draftChanged(changed, value: $0) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(model.editingID == nil ? "新增 API Key" : "编辑「\(draft.displayName)」")
                        .font(.system(size: 24, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Button("取消") { model.requestCancelEdit() }
                        .modifier(VaultSecondaryAction())
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.saving)
                    Button { Task { await model.saveDraft() } } label: { Label("保存", systemImage: "checkmark") }
                        .modifier(VaultAction())
                        .keyboardShortcut("s")
                        .disabled(model.saving)
                        .help("保存（⌘S）")
                }
                if model.draftRecovered {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("已恢复自动锁定前未保存的草稿")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { model.draftRecovered = false } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("关闭提示")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.1)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(0.25)))
                    .padding(.top, 12)
                }
                if let error = model.editError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                            .padding(.top, 1)
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.red.opacity(0.25)))
                    .padding(.top, 10)
                }

                Field("API Key（必填）") {
                    HStack {
                        Group {
                            if model.editKeyRevealed {
                                TextField("Key、变量赋值或请求头", text: field(\.key, .key))
                            } else {
                                SecureField("Key、变量赋值或请求头", text: field(\.key, .key))
                            }
                        }
                        .font(monoFont)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .key)
                        .privacySensitive()
                        .onPasteCommand(of: [UTType.plainText]) { _ in model.pasteKey() }
                        Button { model.editKeyRevealed.toggle() } label: {
                            Image(systemName: model.editKeyRevealed ? "eye.slash" : "eye")
                        }
                        .modifier(VaultSecondaryAction())
                        .help(model.editKeyRevealed ? "隐藏" : "显示")
                        .accessibilityLabel(model.editKeyRevealed ? "隐藏 API Key" : "显示 API Key")
                        Button { model.pasteKey() } label: { Label("粘贴识别", systemImage: "doc.on.clipboard") }
                            .modifier(VaultSecondaryAction())
                            .help("读取剪贴板里的一个 Key。多项内容请使用「智能粘贴」。")
                    }
                }
                if let hint = model.keyGuessHint {
                    Text(hint).font(.caption).foregroundStyle(model.draftConflict ? .red : Color.accentColor).padding(.top, 5)
                }

                HStack(alignment: .top, spacing: 16) {
                    Field("服务商") { ProviderField(text: field(\.provider, .provider)) }
                    Field("名称（如「DeepSeek 主账号」）") {
                        TextField("", text: field(\.name, .name)).textFieldStyle(.roundedBorder).focused($focus, equals: .name)
                    }
                }

                Field("Base URL（可选）") {
                    TextField("", text: field(\.baseUrl, .baseUrl)).font(monoFont).textFieldStyle(.roundedBorder)
                }

                HStack(alignment: .top, spacing: 16) {
                    Field("环境变量名（可选）") {
                        TextField("", text: field(\.envVar, .envVar)).font(monoFont).textFieldStyle(.roundedBorder)
                    }
                    Field("控制台网址（可选）") {
                        TextField("", text: field(\.consoleUrl, .consoleUrl)).textFieldStyle(.roundedBorder)
                    }
                }

                Field("备注（账号、额度、用在哪个项目…）") {
                    TextEditor(text: $draft.notes)
                        .font(.body)
                        .frame(minHeight: 80)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                        .onChangeCompat(of: draft.notes) { _ in model.editError = nil }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .onAppear { focus = model.editingID == nil ? .key : .name }
    }
}

private struct PinAction: ViewModifier {
    let pinned: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if pinned {
            content
                .modifier(VaultAction())
                .tint(.accentColor)
        } else {
            content
                .modifier(VaultSecondaryAction())
        }
    }
}
