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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(summary == nil ? "从环境变量导入" : "粘贴导入").font(.title2).fontWeight(.semibold)
            // verbatim: a literal with two ~ would be read as Markdown strikethrough
            Text(verbatim: summary ?? "从 ~/.zshrc、~/.zprofile 等配置文件和当前环境中识别密钥变量。请勾选要导入的项目，原文件不会改动。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if rows.isEmpty {
                Text("没找到像 Key 的变量。可以关掉这个窗口，点「新增」手动粘贴。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($rows) { $row in
                        Toggle(isOn: $row.checked) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.candidate.name.isEmpty ? row.candidate.guess?.name ?? "未命名" : row.candidate.name)
                                    .font(monoFont).fontWeight(.semibold)
                                Text(ApiEntry.mask(row.candidate.value)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                Text(note(row.candidate)).font(.caption).foregroundColor(row.candidate.conflict ? .orange : .secondary)
                            }
                        }
                        .disabled(row.candidate.alreadyStored)
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
            }

            HStack {
                Spacer()
                Button("取消") { model.importRequest = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.saving)
                Button("导入所选（\(rows.filter(\.checked).count)）") {
                    let chosen = rows.filter { $0.checked && !$0.candidate.alreadyStored }.map(\.candidate)
                    Task { await model.importSelected(chosen) }
                }
                .modifier(VaultAction())
                .keyboardShortcut(.defaultAction)
                .disabled(model.saving || !rows.contains { $0.checked && !$0.candidate.alreadyStored })
            }
        }
        .padding(22)
        .frame(width: 580, height: 500)
    }

    private func note(_ c: EnvCandidate) -> String {
        let source = "来自 " + c.source
        if c.alreadyStored { return source + " · 已经在密钥匣里了" }
        if c.conflict { return "变量名和 Key 前缀不一致。导入时将保留空白服务商和地址。" }
        if let p = c.guess { return source + " · 识别为 " + p.name }
        return source + " · 未识别服务商，导入后可以再编辑"
    }
}
