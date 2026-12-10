import SwiftUI

struct PrepareWorkspace: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    private var accountReady: Bool {
        (model.isDemo || model.contactState.isAvailable) && model.accounts.contains { $0.id == model.accountID }
    }

    private var catalogReady: Bool {
        model.isDemo || model.templateCount > 0
    }

    private var readiness: [Bool] {
        model.isDemo ? [accountReady, catalogReady] : [model.messageState.isAvailable, accountReady, catalogReady]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                preparationHeader
                    .padding(.bottom, 3)
                if model.isDemo {
                    accountCard
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            messagesCard.frame(minWidth: 290)
                            accountCard.frame(minWidth: 265)
                        }
                        VStack(spacing: 14) {
                            messagesCard
                            accountCard
                        }
                    }
                }
                catalogCard
                dateRange
            }
            .padding(.top, 24)
            .padding(.bottom, 14)
            .workspaceColumn()
        }
        .disabled(model.busy || model.choosingTemplate)
    }

    private var preparationHeader: some View {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("准备资料")
                    .font(.system(size: 34, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.isDemo ? "用内置样本体验扫描、核对和保存。" : "连接短信、通讯录账户和黄页，开始扫描。")
                    .foregroundStyle(Palette.paper.opacity(0.82))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                readinessIndicator
                    .padding(.top, 4)
            }
            Spacer(minLength: 3)
            BrandArtwork(size: 91)
                .shadow(color: .black.opacity(0.19), radius: 12, y: 6)
        }
        .foregroundStyle(Palette.paper)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, minHeight: 152, alignment: .leading)
        .background {
            shape.fill(LinearGradient(colors: [Palette.ink, Color(red: 0.24, green: 0.25, blue: 0.32)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RadialGradient(colors: [Palette.coral.opacity(0.24), .clear],
                                   center: .trailing, startRadius: 9, endRadius: 240)
                }
                .overlay(alignment: .trailing) {
                    ZStack {
                        ForEach(0..<4) { index in
                            let diameter = CGFloat(155 + index * 29)
                            Circle()
                                .strokeBorder(Palette.peach.opacity(0.17 - Double(index) * 0.025))
                                .frame(width: diameter, height: diameter)
                        }
                    }
                    .offset(x: 67, y: 40)
                    .accessibilityHidden(true)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
        }
        .overlay {
            shape.strokeBorder(.white.opacity(0.11)).allowsHitTesting(false)
        }
    }

    private var readinessIndicator: some View {
        HStack(spacing: 9) {
            HStack(spacing: 4) {
                ForEach(readiness.indices, id: \.self) { index in
                    Capsule()
                        .fill(readiness[index] ? Palette.coral : .white.opacity(0.20))
                        .frame(width: 22, height: 5)
                }
            }
            .accessibilityHidden(true)
            Text("\(readiness.filter { $0 }.count) / \(readiness.count) 项就绪")
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
    }

    private var messagesCard: some View {
        SetupCard(title: "读取本机短信", symbol: "bubble.left.and.bubble.right", ready: model.messageState.isAvailable) {
            Text(model.messageAccess)
                .font(.callout)
                .foregroundStyle(Palette.secondary(in: scheme))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) { messageActions }
                VStack(alignment: .leading, spacing: 7) { messageActions }
            }
            DisclosureGroup("更换 App 后仍无法读取？") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("在系统设置中移除旧的「有头有脸」条目，添加当前版本并打开权限，再退出并重新打开 App。")
                        .foregroundStyle(Palette.secondary(in: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("在 Finder 中显示当前 App") { model.revealCurrentApp() }
                }
                .padding(.top, 7)
            }
            .font(.caption)
        }
    }

    @ViewBuilder
    private var messageActions: some View {
        Button("检查短信访问") { model.checkMessages() }
        Button("打开完全磁盘访问设置") { model.settings("Privacy_AllFiles") }
    }

    private var accountCard: some View {
        SetupCard(title: "通讯录账户", symbol: "person.crop.rectangle", ready: accountReady) {
            if !model.isDemo {
                Text(model.contactAccess)
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { accountActions }
                    VStack(alignment: .leading, spacing: 7) { accountActions }
                }
            }
            Picker("保存到", selection: $model.accountID) {
                if model.accounts.isEmpty { Text("等待读取账户").tag(model.accountID) }
                ForEach(model.accounts) { account in
                    Text(account.name + (account.isDefault ? "（默认）" : "")).tag(account.id)
                }
            }
            .disabled(model.accounts.isEmpty)
            .onChange(of: model.accountID) { _ in model.invalidate() }
        }
    }

    @ViewBuilder
    private var accountActions: some View {
        Button("授权并读取账户") { model.loadAccounts() }
        if case .unavailable = model.contactState {
            Button("打开联系人权限设置") { model.settings("Privacy_Contacts") }
        }
    }

    private var catalogCard: some View {
        SetupCard(title: "黄页资料", symbol: "tray.full", ready: catalogReady) {
            if model.isDemo {
                Text("已载入示例企业名片。")
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
            } else {
                HStack(spacing: 8) {
                    if model.downloadingCatalog && model.usingOfficialCatalog {
                        ProgressView().controlSize(.small)
                    }
                    Text(model.usingOfficialCatalog ? "GitHub · metowolf/vCards" : (model.template?.lastPathComponent ?? "本地黄页"))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                }
                Text(model.templateStatus)
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { catalogActions }
                    VStack(alignment: .leading, spacing: 7) { catalogActions }
                }
                Text("需要补号码的名片请先导入「联系人」App。")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary(in: scheme))
            }
        }
    }

    @ViewBuilder
    private var catalogActions: some View {
        Button {
            model.useOfficialCatalog()
        } label: {
            Label(model.usingOfficialCatalog ? "检查更新" : "使用官方黄页", systemImage: "arrow.down.circle")
        }
        .disabled(model.downloadingCatalog)
        Button {
            model.chooseTemplate()
        } label: {
            Label("选择本地文件或文件夹…", systemImage: "folder")
        }
        if model.usingOfficialCatalog && model.templateCount > 0 {
            Button("显示 vCard") { model.revealTemplate() }
        }
    }

    private var dateRange: some View {
        HStack(spacing: 11) {
            WorkspaceIcon(symbol: "calendar", size: 33, accent: false)
            Text("只整理指定日期以来的新号码")
                .font(.callout.weight(.medium))
                .accessibilityHidden(true)
            Spacer(minLength: 7)
            if model.limitDate {
                DatePicker("开始日期", selection: $model.since, in: ...Date(), displayedComponents: .date)
                    .labelsHidden()
                    .onChange(of: model.since) { _ in model.invalidate() }
            }
            Toggle("只整理指定日期以来的新号码", isOn: $model.limitDate)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: model.limitDate) { _ in model.invalidate() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .panelSurface(radius: 14)
    }
}
