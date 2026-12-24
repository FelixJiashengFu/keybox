import KeyBoxCore
import SwiftUI

struct ImportSheet: View {
    @EnvironmentObject var model: VaultModel
    @State private var rows: [Row]
    private let summary: String?

    struct Row: Identifiable {
        let candidate: EnvCandidate
        var checked: Bool
        var id: UUID { candidate.id }
    }

    init(request: ImportRequest) {
        summary = request.summary
        _rows = State(initialValue: request.candidates.map { Row(candidate: $0, checked: !$0.alreadyStored && !$0.conflict && $0.guess != nil) })
    }

    private var importableCount: Int {
        rows.filter { !$0.candidate.alreadyStored }.count
    }

    private var selectedCount: Int {
        rows.filter { $0.checked && !$0.candidate.alreadyStored }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(summary == nil ? "从环境变量导入" : "智能粘贴").font(.title2).fontWeight(.semibold)
            // verbatim: a literal with two ~ would be read as Markdown strikethrough
            Text(verbatim: summary ?? "从 ~/.zshrc、~/.zprofile 等配置文件和当前环境中识别密钥变量。请勾选要导入的项目，原文件不会改动。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if importableCount > 0 {
                HStack(spacing: 8) {
                    Button("全选") { selectAll() }
                        .modifier(VaultAction(prominent: false))
                        .controlSize(.small)
                        .disabled(model.saving)
                    Button("取消全选") { deselectAll() }
                        .modifier(VaultAction(prominent: false))
                        .controlSize(.small)
                        .disabled(model.saving)
                    Button("仅选新识别") { selectRecognizedOnly() }
                        .modifier(VaultAction(prominent: false))
                        .controlSize(.small)
                        .disabled(model.saving)
                    Spacer()
                    Text("已选 \(selectedCount) / \(importableCount) 项可导入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if rows.isEmpty {
                VStack(spacing: 12) {
                    Text("没找到像 Key 的变量。")
                        .font(.headline)
                    Text("可以直接手动新增并粘贴 API Key。")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        model.addManuallyFromImport()
                    } label: {
                        Label("新增 API Key", systemImage: "plus")
                    }
                    .modifier(VaultAction())
                    .disabled(model.saving)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($rows) { $row in
                        let isConflict = !row.candidate.alreadyStored && row.candidate.conflict
                        Toggle(isOn: Binding(
                            get: { row.checked },
                            set: { newValue in
                                $row.checked.wrappedValue = newValue
                                if model.importError != nil { model.importError = nil }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(row.candidate.name.isEmpty ? row.candidate.guess?.name ?? "未命名" : row.candidate.name)
                                        .font(monoFont).fontWeight(.semibold)
                                    Spacer()
                                    Text(ApiEntry.mask(row.candidate.value))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                if isConflict {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text("前缀冲突")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                                            .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 1))
                                            .fixedSize()
                                        Text(note(row.candidate))
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                } else {
                                    Text(note(row.candidate))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(row.candidate.alreadyStored || model.saving)
                        .padding(.vertical, 3)
                        .listRowBackground(isConflict ? Color.orange.opacity(0.08) : nil)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
            }

            if let error = model.importError {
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
            }

            HStack {
                if model.saving {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在保存到密钥库…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("取消") { model.dismissImport() }
                    .modifier(VaultAction(prominent: false))
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.saving)
                Button(model.saving ? "正在保存…" : "导入所选（\(selectedCount)）") {
                    let chosen = rows.filter { $0.checked && !$0.candidate.alreadyStored }.map(\.candidate)
                    Task { await model.importSelected(chosen) }
                }
                .modifier(VaultAction())
                .keyboardShortcut(.defaultAction)
                .disabled(model.saving || selectedCount == 0)
            }
        }
        .padding(22)
        .frame(width: 600, height: 520)
        .interactiveDismissDisabled(model.saving)
    }

    private func selectAll() {
        model.importError = nil
        for i in rows.indices {
            rows[i].checked = !rows[i].candidate.alreadyStored
        }
    }

    private func deselectAll() {
        model.importError = nil
        for i in rows.indices {
            rows[i].checked = false
        }
    }

    private func selectRecognizedOnly() {
        model.importError = nil
        for i in rows.indices {
            let c = rows[i].candidate
            rows[i].checked = !c.alreadyStored && !c.conflict && c.guess != nil
        }
    }

    private func note(_ c: EnvCandidate) -> String {
        let source = "来自 " + c.source
        if c.alreadyStored { return source + " · 已经在密钥匣里了" }
        if c.conflict { return source + " · 变量名和 Key 前缀不一致。导入时将保留空白服务商和地址。" }
        if let p = c.guess { return source + " · 识别为 " + p.name }
        return source + " · 未识别服务商，导入后可以再编辑"
    }
}
