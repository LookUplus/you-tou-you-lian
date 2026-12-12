import SwiftUI
import YellowPageCore

struct SMSCleanupView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceHeading(title: "短信清理",
                                 subtitle: "按用途筛选并勾选短信，清理后可在「信息」的「最近删除」中找回。",
                                 symbol: "text.bubble")
                    .padding(.bottom, 3)
                categories
                if !model.isDemo && !model.automationAccess {
                    accessCard
                }
                if model.cleanupResults != nil {
                    results(model.cleanupRows)
                } else {
                    WorkspaceEmptyState(title: model.busy ? "正在扫描短信…" : "扫描后查看候选短信",
                                        detail: model.busy ? "" : "可按取件码、验证码和推广分类浏览。",
                                        symbol: "text.bubble")
                        .panelSurface()
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 9)
            .workspaceColumn()
        }
        .disabled(model.busy || model.choosingTemplate)
        .task {
            model.refreshAutomationAccess()
            if model.cleanupResults == nil && (model.isDemo || model.messageState.isAvailable) {
                model.scanCleanup()
            }
        }
    }

    private var categories: some View {
        let counts = Dictionary(grouping: model.cleanupResults ?? [], by: \.category)
        return HStack(spacing: 10) {
            ForEach(SMSCleanupCategory.allCases) { category in
                WorkspaceChoice(title: category.title,
                                count: model.cleanupResults == nil ? "–" : (counts[category]?.count ?? 0).formatted(),
                                symbol: categorySymbol(category),
                                selected: model.cleanupCategory == category) {
                    model.selectCleanupCategory(category)
                }
            }
        }
    }

    private var accessCard: some View {
        HStack(alignment: .top, spacing: 11) {
            WorkspaceIcon(symbol: "hand.raised", size: 34)
            VStack(alignment: .leading, spacing: 5) {
                Text("允许控制「信息」")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.title(in: scheme))
                Text("批量清理需要在系统设置开启设备控制权限。")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary(in: scheme))
                DisclosureGroup("系统开关已经打开？") {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("更新本地签名版后，请移除旧条目，再添加「应用程序」中的当前版本。")
                            .foregroundStyle(Palette.secondary(in: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                        Button("在 Finder 中显示当前 App") { model.revealCurrentApp() }
                            .buttonStyle(WorkspaceButtonStyle(kind: .compact))
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
            }
            Spacer(minLength: 6)
            Button("前往授权") { model.requestAutomationAccess() }
                .buttonStyle(WorkspaceButtonStyle())
        }
        .padding(13)
        .panelSurface(radius: 15)
    }

    private func results(_ rows: [SMSCleanupCandidate]) -> some View {
        let reviewed = model.reviewedCleanup
        let hiddenCount = model.outsideCleanupSearch(in: reviewed).count
        return VStack(spacing: 0) {
            VStack(spacing: 9) {
                searchBar(hasRows: !rows.isEmpty)
                batchControls(rows, selectedCount: reviewed.count)
                if hiddenCount > 0 {
                    HStack(spacing: 8) {
                        Label(hiddenCount == reviewed.count ? "已勾选的 \(hiddenCount) 条短信都在搜索结果外。"
                                                           : "搜索结果外还有 \(hiddenCount) 条已勾选短信。", systemImage: "eye.slash")
                            .font(.caption)
                            .foregroundStyle(Palette.accentText(in: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("查看全部已勾选") { model.beginCleanupReview() }
                            .buttonStyle(WorkspaceButtonStyle(kind: .compact))
                    }
                }
            }
            .padding(12)
            Divider()
            if rows.isEmpty {
                let searching = !model.cleanupQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                WorkspaceEmptyState(title: searching ? "没有符合条件的短信" : "这一类暂无待清理短信",
                                    detail: searching ? "可修改搜索词，或切换类别。" : "",
                                    symbol: "tray")
            } else {
                LazyVStack(spacing: 0) { resultRows(rows) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .panelSurface()
    }

    private func searchBar(hasRows: Bool) -> some View {
        HStack(spacing: 8) {
            WorkspaceSearch(prompt: "搜索发件人或短信摘要", text: $model.cleanupQuery)
            if !model.isDemo && model.automationAccess && hasRows {
                Button("试定位") { model.previewCleanupLocation() }
                    .help("检查一条短信是否能在「信息」中定位")
            }
            Button {
                model.scanCleanup()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .help("重新扫描短信")
        }
        .buttonStyle(WorkspaceButtonStyle())
    }

    private func batchControls(_ rows: [SMSCleanupCandidate], selectedCount: Int) -> some View {
        HStack(spacing: 7) {
            Button("勾选显示的短信") { model.selectVisibleCleanup() }
                .disabled(rows.allSatisfy { model.cleanupSelection.contains($0.id) || (!model.isDemo && !$0.supportsAutomation) })
            Button("清空全部勾选") { model.cleanupSelection = [] }
                .disabled(model.cleanupSelection.isEmpty)
            Spacer(minLength: 4)
            Text(selectedCount > 0 ? "已勾选 \(selectedCount) 条" : "\(rows.count) 条短信")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(selectedCount > 0 ? Palette.accentText(in: scheme) : Palette.secondary(in: scheme))
                .lineLimit(1)
            if !model.isDemo, let term = model.cleanupTerms.first {
                Button("在「信息」查找") { model.openCleanupSearch(term) }
                    .help("拷贝查找词并打开「信息」")
            }
        }
        .buttonStyle(WorkspaceButtonStyle(kind: .compact))
    }

    private func resultRows(_ rows: [SMSCleanupCandidate]) -> some View {
        ForEach(rows) { row in
            CleanupCandidateRow(row: row, selected: Binding(get: { model.cleanupSelection.contains(row.id) }, set: { checked in
                if checked { model.cleanupSelection.insert(row.id) } else { model.cleanupSelection.remove(row.id) }
            }), canSelect: model.isDemo || row.supportsAutomation)
            if row.id != rows.last?.id {
                Divider().padding(.leading, 41)
            }
        }
    }

    private func categorySymbol(_ category: SMSCleanupCategory) -> String {
        switch category {
        case .pickup: return "shippingbox"
        case .verification: return "key"
        case .promotion: return "megaphone"
        }
    }
}

private struct CleanupCandidateRow: View {
    @Environment(\.colorScheme) private var scheme
    let row: SMSCleanupCandidate
    @Binding var selected: Bool
    var canSelect = true
    var outsideSearch = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("选中 \(row.signature ?? row.sender) 的短信", isOn: $selected)
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!canSelect)
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(row.signature ?? row.sender)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.title(in: scheme))
                        .lineLimit(1)
                    if row.signature != nil {
                        Text(row.sender)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Palette.secondary(in: scheme))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 5)
                    Text(row.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.secondary(in: scheme))
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(row.preview)
                    .font(.callout)
                    .foregroundStyle(Palette.title(in: scheme))
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if outsideSearch {
                    Label("搜索结果外", systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(Palette.accentText(in: scheme))
                }
                if !canSelect {
                    Text("需在「信息」中核对")
                        .font(.caption)
                        .foregroundStyle(Palette.accentText(in: scheme))
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .workspaceSelection(selected)
    }

}

struct CleanupReviewSheet: View {
    @ObservedObject var model: AppModel
    let review: CleanupReview
    @State private var excluded = Set<Int64>()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let count = review.rows.count - excluded.count
        let hidden = review.outsideSearch.subtracting(excluded).count
        VStack(alignment: .leading, spacing: 14) {
            Text("核对待清理短信")
                .font(.title2.bold())
                .foregroundStyle(Palette.title(in: scheme))
                .accessibilityAddTraits(.isHeader)
            Text(model.isDemo ? "确认后，勾选的短信会从演示列表移除。"
                              : "确认后，勾选的短信会移到「信息」的「最近删除」。已开启 iCloud 云端信息的设备会同步。切离「信息」可停止清理。")
                .font(.callout)
                .foregroundStyle(Palette.secondary(in: scheme))
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.rows) { row in
                        CleanupCandidateRow(row: row, selected: Binding(get: { !excluded.contains(row.id) }, set: { checked in
                            if checked { excluded.remove(row.id) } else { excluded.insert(row.id) }
                        }), outsideSearch: review.outsideSearch.contains(row.id))
                        if row.id != review.rows.last?.id { Divider() }
                    }
                }
            }
            .frame(height: min(250, CGFloat(review.rows.count) * 98))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .panelSurface(radius: 12)
            HStack(spacing: 8) {
                Text(hidden > 0 ? "已勾选 \(count) 条，其中 \(hidden) 条在搜索结果外" : "已勾选 \(count) 条")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("取消", role: .cancel) { model.cleanupReview = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle())
                Button(model.isDemo ? "模拟清理 \(count) 条" : "移到最近删除（\(count) 条）", role: .destructive) {
                    model.deleteReviewedMessages(reviewID: review.id, excluding: excluded)
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .prominent))
                .disabled(count == 0 || !model.canDeleteReviewed)
            }
        }
        .padding(20)
        .frame(width: 510)
        .background(Palette.canvas(in: scheme))
        .tint(Palette.coral)
    }
}
