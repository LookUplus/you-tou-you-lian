import Contacts
import SwiftUI
import YellowPageCore

struct ReviewWorkspace: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: "核对号码与标签",
                             subtitle: "确认号码归属和标签，再勾选要保存的变更。",
                             symbol: "checklist")
                .padding(.bottom, 3)
            if let plan = model.plan {
                filters(plan)
                results(plan)
            } else {
                WorkspaceEmptyState(title: "还没有扫描结果",
                                    detail: "准备好资料并扫描后，可以在这里核对。",
                                    symbol: "checklist")
                    .panelSurface()
            }
        }
        .padding(.top, 24)
        .padding(.bottom, 9)
        .workspaceColumn()
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.busy || model.choosingTemplate)
    }

    private func filters(_ plan: Plan) -> some View {
        HStack(spacing: 10) {
            filter("可添加", count: plan.additions.count, symbol: "plus.circle")
            filter("标签建议", count: plan.labelSuggestions.count, symbol: "tag")
            filter("待核对", count: plan.additions.filter { $0.requiresReview == true }.count,
                   symbol: "person.crop.circle.badge.questionmark")
        }
    }

    private func filter(_ title: String, count: Int, symbol: String) -> some View {
        WorkspaceChoice(title: title, count: count.formatted(), symbol: symbol, selected: model.filter == title) {
            model.filter = title
        }
    }

    private var filteredRows: [Decision] {
        let query = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.rows.filter { row in
            let fields = [row.sender, row.contactName ?? "", row.existingPhone?.value ?? "",
                          row.status == .add ? row.labelForAddition : row.proposedLabel ?? "",
                          row.existingPhone.map { displayLabel($0.label) } ?? ""]
            return query.isEmpty || (fields + row.signatures).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func results(_ plan: Plan) -> some View {
        let rows = filteredRows
        return VStack(spacing: 0) {
            VStack(spacing: 9) {
                HStack(spacing: 9) {
                    WorkspaceSearch(prompt: "搜索号码、签名或标签", text: $model.search)
                    Picker("显示", selection: $model.filter) {
                        ForEach(["可添加", "标签建议", "待核对", "已保存", "已跳过", "全部"], id: \.self) { Text($0) }
                    }
                    .labelsHidden()
                    .frame(width: 105)
                    .help("按处理状态筛选")
                }
                selectionControls(plan, rows: rows)
            }
            .padding(12)
            Divider()
            if rows.isEmpty {
                WorkspaceEmptyState(title: model.search.isEmpty ? "这一类暂无号码" : "没有符合条件的号码",
                                    detail: "可切换分类或修改搜索词。",
                                    symbol: "magnifyingglass")
            } else {
                WorkspaceRows(count: rows.count) {
                    ForEach(rows, id: \.sender) { row in
                        reviewRow(row)
                        if row.sender != rows.last?.sender {
                            Divider().padding(.leading, 41)
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .panelSurface()
    }

    private func selectionControls(_ plan: Plan, rows: [Decision]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectionButtons(plan, rows: rows)
                Spacer(minLength: 6)
                if !model.isDemo { saveMethod }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { selectionButtons(plan, rows: rows) }
                if !model.isDemo { saveMethod }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(WorkspaceButtonStyle(kind: .compact))
    }

    @ViewBuilder
    private func selectionButtons(_ plan: Plan, rows: [Decision]) -> some View {
        if model.filter == "标签建议" {
            Button("勾选显示的标签") { model.selected.formUnion(rows.map(\.sender)) }
                .disabled(rows.isEmpty || rows.allSatisfy { model.selected.contains($0.sender) })
        } else {
            Button("勾选名称匹配") {
                model.selected.formUnion(plan.additions.filter { $0.requiresReview != true }.map(\.sender))
            }
            .disabled(plan.additions.allSatisfy { $0.requiresReview == true || model.selected.contains($0.sender) })
        }
        Button("清空勾选") { model.selected = [] }
            .disabled(model.selected.isEmpty)
    }

    private var saveMethod: some View {
        Picker("保存方式", selection: $model.writer) {
            Text("自动（推荐）").tag("automatic")
            Text("标准").tag("native")
            Text("通过联系人 App（兼容）").tag("contacts-app")
        }
        .frame(maxWidth: 235)
    }

    private func reviewRow(_ row: Decision) -> some View {
        let selected = model.selected.contains(row.sender)
        return HStack(alignment: .top, spacing: 12) {
            Toggle("选择 \(row.sender)", isOn: Binding(get: { selected }, set: { checked in
                if checked { model.selected.insert(row.sender) } else { model.selected.remove(row.sender) }
            }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!row.isChange)
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.contactName ?? (row.signatures.isEmpty ? "无有效签名" : row.signatures.joined(separator: "、")))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.title(in: scheme))
                Text(row.existingPhone?.value ?? row.sender)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .textSelection(.enabled)
                if let name = row.contactName, !row.signatures.isEmpty, row.signatures != [name] {
                    Text(row.signatures.map { "【\($0)】" }.joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(Palette.secondary(in: scheme))
                        .textSelection(.enabled)
                }
                Text(row.reason)
                    .font(.caption)
                    .foregroundStyle(Palette.secondary(in: scheme))
            }
            Spacer(minLength: 8)
            rowLabel(row)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 170, alignment: .trailing)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .workspaceSelection(selected)
    }

    private func rowLabel(_ row: Decision) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            switch row.status {
            case .relabel:
                Text("原标签 · \(displayLabel(row.existingPhone?.label))")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary(in: scheme))
                WorkspacePill(title: row.proposedLabel ?? "", symbol: "arrow.right", tone: .accent)
            case .add:
                WorkspacePill(title: row.labelForAddition, symbol: "tag", tone: row.proposedLabel != nil ? .accent : .neutral)
                if row.requiresReview == true {
                    Text("待核对").font(.caption).foregroundStyle(Palette.accentText(in: scheme))
                }
            default:
                WorkspacePill(title: row.status == .alreadySaved ? "已保存" : "已跳过",
                              symbol: row.status == .alreadySaved ? "checkmark" : "minus",
                              tone: row.status == .alreadySaved ? .success : .neutral)
            }
        }
    }

    private func displayLabel(_ label: String?) -> String {
        guard let label, !label.isEmpty else { return "无标签" }
        return CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: label)
    }
}
