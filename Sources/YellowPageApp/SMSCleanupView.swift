import SwiftUI
import YellowPageCore

struct SMSCleanupView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            WorkspaceHeading(title: "短信清理",
                             subtitle: "勾选要清理的短信。之后可以在「信息」的「最近删除」中找回。",
                             symbol: "text.bubble")
            categoryStrip
            if !model.isDemo && !model.automationAccess { accessCard }
            if model.cleanupResults != nil {
                resultPanel(model.cleanupRows)
            } else {
                placeholder(model.busy ? "正在扫描短信…" : "扫描后查看候选短信", icon: "text.bubble")
                    .panelSurface(radius: 16)
            }
        }
        .padding(.vertical, 24)
        .workspaceColumn()
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.busy || model.choosingTemplate)
            .task {
                model.refreshAutomationAccess()
                if model.cleanupResults == nil && (model.isDemo || model.messageState.isAvailable) {
                    model.scanCleanup()
                }
            }
    }

    private var categoryStrip: some View {
        let counts = Dictionary(grouping: model.cleanupResults ?? [], by: \.category)
        return HStack(spacing: 10) {
            ForEach(SMSCleanupCategory.allCases) { category in
                let active = category == model.cleanupCategory
                let count = counts[category]?.count ?? 0
                Button {
                    model.selectCleanupCategory(category)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbol(category))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(active && scheme == .dark ? Palette.coral : Palette.title(in: scheme))
                            .frame(width: 26, height: 28)
                            .accessibilityHidden(true)
                        Text(category.title).font(.callout.weight(active ? .semibold : .medium)).lineLimit(1)
                        Spacer(minLength: 3)
                        Text(model.cleanupResults == nil ? "—" : count.formatted())
                            .font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                            .foregroundStyle(active ? Palette.title(in: scheme) : Palette.secondary(in: scheme))
                    }
                    .padding(.horizontal, 12).frame(height: 47)
                    .foregroundStyle(Palette.title(in: scheme))
                    .panelSurface(radius: 12, accent: active)
                    .overlay {
                        if active {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.coral.opacity(0.47))
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                    .accessibilityLabel(model.cleanupResults == nil ? category.title : "\(category.title) \(count) 条")
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private var accessCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.square").font(.system(size: 18, weight: .medium))
                .foregroundStyle(scheme == .dark ? Palette.coral : Palette.ink)
                .frame(width: 33, height: 33)
                .background(Palette.highlight(in: scheme), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("开启批量清理").font(.callout.weight(.semibold))
                Text("在系统设置允许有头有脸控制「信息」。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("系统开关已经打开？") {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("更新本地签名版后，系统可能仍保留旧授权。请移除旧条目，再添加「应用程序」里的当前版本。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("在 Finder 中显示当前 App") { model.revealCurrentApp() }
                    }.padding(.top, 6)
                }.font(.caption)
            }
            Spacer(minLength: 4)
            Button("前往授权") { model.requestAutomationAccess() }
                .buttonStyle(WorkspaceButtonStyle())
        }.padding(14).panelSurface(radius: 14)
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
            } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .help("重新扫描短信")
        }.buttonStyle(WorkspaceButtonStyle())
    }

    private func resultPanel(_ rows: [SMSCleanupCandidate]) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                searchBar(hasRows: !rows.isEmpty)
                HStack(spacing: 8) {
                    Button("勾选显示的短信") { model.selectVisibleCleanup() }
                        .disabled(rows.allSatisfy { model.cleanupSelection.contains($0.id) || (!model.isDemo && !$0.supportsAutomation) })
                    Button("清空勾选") { model.cleanupSelection = [] }.disabled(model.cleanupSelection.isEmpty)
                    Spacer(minLength: 8)
                    let selected = model.reviewedCleanup.count
                    Text(selected > 0 ? "已勾选 \(selected) 条短信" : "\(rows.count) 条")
                        .font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(Palette.secondary(in: scheme))
                    if !model.isDemo, let term = model.cleanupTerms.first {
                        Button("在「信息」查找") { model.openCleanupSearch(term) }
                            .help("拷贝查找词并打开「信息」")
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .compact))
            }.padding(12)
            Divider()
            if rows.isEmpty {
                let title = model.cleanupQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "这一类没有待清理的短信" : "没有符合筛选条件的短信"
                placeholder(title, icon: "tray")
            } else if rows.count <= 4 {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 0) { resultRows(rows) }.fixedSize(horizontal: false, vertical: true)
                    scrollingRows(rows)
                }
            } else {
                scrollingRows(rows)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 16)).panelSurface(radius: 16)
    }

    private func scrollingRows(_ rows: [SMSCleanupCandidate]) -> some View {
        ScrollView { LazyVStack(spacing: 0) { resultRows(rows) } }
            .frame(maxHeight: .infinity)
    }

    private func resultRows(_ rows: [SMSCleanupCandidate]) -> some View {
        ForEach(rows) { row in
            rowView(row)
            if row.id != rows.last?.id { Divider().padding(.leading, 40) }
        }
    }

    private func rowView(_ row: SMSCleanupCandidate) -> some View {
        let selected = model.cleanupSelection.contains(row.id)
        return HStack(alignment: .top, spacing: 12) {
            Toggle("选中 \(row.signature ?? row.sender) 的短信", isOn: Binding(get: {
                model.cleanupSelection.contains(row.id)
            }, set: { checked in
                if checked { model.cleanupSelection.insert(row.id) } else { model.cleanupSelection.remove(row.id) }
            })).labelsHidden().toggleStyle(.checkbox)
                .disabled(!model.isDemo && !row.supportsAutomation)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(row.signature ?? row.sender).font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.title(in: scheme)).lineLimit(1)
                    if row.signature != nil {
                        Text(row.sender).font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(row.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).monospacedDigit().foregroundStyle(Palette.secondary(in: scheme))
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(row.preview).font(.callout).foregroundStyle(Palette.title(in: scheme)).lineLimit(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 14).padding(.vertical, 11)
            .background(selected ? Palette.highlight(in: scheme).opacity(0.60) : .clear)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Palette.coral).frame(width: 3).allowsHitTesting(false) }
            }
    }

    private func placeholder(_ title: String, icon: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 25)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity)
    }

    private func symbol(_ category: SMSCleanupCategory) -> String {
        switch category {
        case .pickup: return "shippingbox"
        case .verification: return "key"
        case .promotion: return "megaphone"
        }
    }
}
