import Foundation

/// Ownership is tracked per field, including fields the user deliberately cleared.
/// Automatic defaults are outputs, never evidence for the next provider guess.
public struct DraftFill {
    public enum Field: Hashable { case key, provider, name, baseUrl, envVar, consoleUrl }
    private var manual = Set<Field>()
    private var pastedName = ""
    public private(set) var conflict = false

    public init(_ entry: ApiEntry) {
        let preset = Providers.find(entry.provider)
        if !entry.provider.isEmpty { manual.insert(.provider) }
        if !entry.name.isEmpty { manual.insert(.name) }
        if entry.baseUrl != (preset?.baseUrl ?? "") { manual.insert(.baseUrl) }
        if entry.envVar != (preset?.envVar ?? "") { manual.insert(.envVar) }
        if entry.consoleUrl != (preset?.consoleUrl ?? "") { manual.insert(.consoleUrl) }
    }

    public mutating func update(_ draft: inout ApiEntry, changed: Field, variable: String? = nil) -> String? {
        if changed == .key { pastedName = variable ?? "" }
        else { manual.insert(changed) }
        let selected = manual.contains(.provider) ? Providers.find(draft.provider) : nil
        let byKey = Providers.guess(fromKey: draft.key)
        let byName = Providers.guess(fromEnvVar: manual.contains(.envVar) ? draft.envVar : pastedName)
        let byUrl = manual.contains(.baseUrl) ? Providers.guess(fromBaseUrl: draft.baseUrl) : nil
        let clues = Set([selected, byKey, byName, byUrl].compactMap { $0 })
        conflict = clues.count > 1
        let preset = !manual.contains(.provider) && !conflict ? clues.first : selected
        if !manual.contains(.provider) { draft.provider = preset?.name ?? "" }
        if !manual.contains(.name) { draft.name = preset?.name ?? pastedName }
        if !manual.contains(.baseUrl) { draft.baseUrl = preset?.baseUrl ?? "" }
        if !manual.contains(.consoleUrl) { draft.consoleUrl = preset?.consoleUrl ?? "" }
        if !manual.contains(.envVar) { draft.envVar = pastedName.isEmpty ? preset?.envVar ?? "" : pastedName }

        if conflict { return "识别信息不一致（\(clues.map(\.name).sorted().joined(separator: "、"))）。请核对服务商和地址。" }
        if let preset { return "已匹配 \(preset.name)，手动修改的字段会保留。" }
        if !pastedName.isEmpty { return "已提取变量名和 Key。请核对服务商。" }
        return !draft.key.isEmpty && draft.provider.isEmpty ? "可选择服务商或填写变量名、官方 Base URL。" : nil
    }
}
