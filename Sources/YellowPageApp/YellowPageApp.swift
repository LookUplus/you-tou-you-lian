import SwiftUI
import AppKit
import YellowPageCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var model: AppModel?
    private var iconObservation: NSKeyValueObservation?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.mutating == true else { return .terminateNow }
        model?.notice = "正在处理本次操作，请等它结束后再退出。"
        return .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model?.mutating == true else { return true }
        model?.notice = "正在处理本次操作，请等它结束后再关闭。"
        return false
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 26.0, *), Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") != nil {
            return // The Dock and Finder resolve the system-selected Icon Composer rendition.
        }
        iconObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { application, _ in
            let appearance = application.effectiveAppearance
            DispatchQueue.main.async { NSApp.applicationIconImage = AppIconAppearance.image(for: appearance) }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct YellowPageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @AppStorage("appearance.v1") private var appearance = "system"
    init() {
        HeadlessRunner.runIfRequested()
        _model = StateObject(wrappedValue: AppModel())
    }
    var body: some Scene {
        Window("有头有脸", id: "main") {
            MainView(model: model).frame(minWidth: 860, minHeight: 620)
                .onAppear { delegate.model = model; DispatchQueue.main.async { NSApp.windows.filter { $0.title == "有头有脸" }.forEach { $0.delegate = delegate } } }
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .preferredColorScheme(appearance == "dark" ? .dark : (appearance == "light" ? .light : nil))
        }
        .defaultSize(width: 1170, height: 790)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("外观") {
                Picker("界面模式", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色模式").tag("light")
                    Text("深色模式").tag("dark")
                }
                .pickerStyle(.inline)
            }
        }
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    private var page: Page { model.page ?? .prepare }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 248)
        } detail: {
            workspace
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .safeAreaInset(edge: .bottom, spacing: 0) { WorkspaceActionDock(model: model, page: page) }
                .background(Palette.canvas(in: scheme).ignoresSafeArea())
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        WorkspaceSegments(label: "数据来源",
                                          options: [WorkspaceMode.demo, WorkspaceMode.personal],
                                          selection: Binding(get: { model.mode }, set: { model.changeMode($0) }),
                                          title: { $0 == .demo ? "演示数据" : "自己的数据" })
                            .frame(width: 192)
                            .tint(nil)
                        .disabled(model.busy || model.choosingTemplate)
                        .help("切换演示数据与本机数据")
                    }
                    if model.isDemo {
                        ToolbarItem(placement: .automatic) {
                            Button { model.confirmReset = true } label: {
                                Label("重置演示", systemImage: "arrow.counterclockwise")
                            }
                            .disabled(model.busy || model.choosingTemplate)
                        }
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(Palette.coral)
        .task { model.start() }
        .alert("确认保存变更", isPresented: $model.confirmAdd) {
            Button("取消", role: .cancel) {}
            Button(model.isDemo ? "模拟保存" : "保存到通讯录") { model.apply() }
        } message: {
            let counts = model.selectedChanges
            let summary = AppModel.changeSummary(added: counts.added, relabeled: counts.relabeled)
            Text(model.isDemo
                 ? "将在虚构的演示名片中\(summary)。"
                 : "将在「\(model.targetName)」的企业名片中\(summary)。可在「操作记录」中撤销。")
        }
        .alert("撤销这次变更？", isPresented: Binding(get: { model.undoRecord != nil }, set: { if !$0 { model.undoRecord = nil } })) {
            Button("取消", role: .cancel) { model.undoRecord = nil }
            Button("撤销变更", role: .destructive) {
                if let record = model.undoRecord { model.undo(record) }
                model.undoRecord = nil
            }
        } message: {
            Text("会移除本次新增的号码，并恢复原标签。若相关号码或标签后来改过，App 会停止撤销。")
        }
        .alert("重置演示数据？", isPresented: $model.confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重置演示") { model.resetDemo() }
        } message: {
            Text("将演示名片和短信恢复到初始状态。")
        }
        .sheet(item: $model.cleanupReview) { review in
            CleanupReviewSheet(model: model, review: review)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshContactAuthorization()
            model.refreshAutomationAccess()
        }
        .alert("本次操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("复制详情") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.errorDetails, forType: .string)
            }
            Button("知道了", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    @ViewBuilder
    private var workspace: some View {
        switch page {
        case .prepare: PrepareWorkspace(model: model)
        case .review: ReviewWorkspace(model: model)
        case .cleanup: SMSCleanupView(model: model)
        case .history: HistoryWorkspace(model: model)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack(spacing: 10) {
                BrandArtwork(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("有头有脸")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.title(in: scheme))
                    Text("短信与通讯录")
                        .font(.caption)
                        .foregroundStyle(Palette.secondary(in: scheme))
                }
            }
            .padding(.horizontal, 6)

            VStack(spacing: 4) {
                ForEach(Page.allCases) { destination in
                    SidebarDestination(destination: destination, selected: page == destination,
                                       count: badge(for: destination)) {
                        model.page = destination
                    }
                }
            }
            .disabled(model.mutating)

            Spacer(minLength: 0)
            VStack(spacing: 11) {
                Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
                HStack(spacing: 6) {
                    Label("本机处理", systemImage: "lock.shield")
                    Spacer(minLength: 0)
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(Palette.secondary(in: scheme))
                .padding(.horizontal, 5)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .background(Palette.sidebar(in: scheme))
    }

    private func badge(for destination: Page) -> Int {
        switch destination {
        case .prepare: return 0
        case .review: return model.plan?.changes.count ?? 0
        case .cleanup: return model.cleanupResults?.count ?? 0
        case .history: return model.records.count
        }
    }
}

private struct SidebarDestination: View {
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    let destination: Page
    let selected: Bool
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: destination.symbol)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .frame(width: 23)
                    .accessibilityHidden(true)
                Text(destination.rawValue)
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if count > 0 {
                    Text(count.formatted())
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.063), in: Capsule())
                }
            }
            .foregroundStyle(selected ? Palette.accentText(in: scheme) : Palette.title(in: scheme))
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(selected ? Palette.selectionSurface(in: scheme) : hovering ? Color.primary.opacity(0.05) : .clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(destination.rawValue)
        .accessibilityValue(count > 0 ? count.formatted() : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct WorkspaceActionDock: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    let page: Page

    private var selection: String {
        let counts = model.selectedChanges
        return AppModel.changeSummary(added: counts.added, relabeled: counts.relabeled)
    }

    var body: some View {
        HStack(spacing: 11) {
            if model.busy && model.cleanupProgress == nil {
                ProgressView().controlSize(.small).frame(width: 34)
                    .accessibilityLabel("正在处理")
            } else {
                WorkspaceIcon(symbol: statusSymbol, size: 34, accent: page == .prepare && model.canScan)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(Palette.title(in: scheme))
                    .lineLimit(3)
                if page == .cleanup, let progress = model.cleanupProgress {
                    ProgressView(value: Double(progress.current - 1), total: Double(progress.total))
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 240)
                        .accessibilityLabel("短信清理进度")
                }
            }
            Spacer(minLength: 7)
            action
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .actionSurface()
        .workspaceColumn()
        .padding(.top, 5)
        .padding(.bottom, 13)
    }

    private var status: String {
        if model.busy { return model.activity }
        switch page {
        case .prepare: return model.preparationHint
        case .cleanup: return model.cleanupNotice.isEmpty ? "选择需要清理的短信。" : model.cleanupNotice
        case .review: return selection.isEmpty ? model.notice : "已选 · \(selection)"
        case .history: return model.notice
        }
    }

    private var statusSymbol: String {
        if page == .prepare && model.canScan { return "checkmark.circle" }
        return page.symbol
    }

    @ViewBuilder
    private var action: some View {
        switch page {
        case .prepare:
            primaryAction(model.isDemo ? "扫描演示数据" : "扫描短信", symbol: "magnifyingglass",
                          enabled: model.canScan) { model.scan() }
        case .review where model.plan != nil:
            primaryAction(model.isDemo ? "模拟保存…" : "保存所选变更…", symbol: "checkmark",
                          enabled: !selection.isEmpty && !model.busy) { model.confirmAdd = true }
        case .cleanup:
            if model.cleanupRunning {
                Button(model.stopCleanupRequested ? "正在停止…" : "停止清理") { model.stopCleanup() }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(model.stopCleanupRequested)
            } else if model.cleanupResults != nil {
                primaryAction(model.isDemo ? "模拟清理…" : "清理所选…", symbol: "trash",
                              enabled: model.canDeleteReviewed) { model.beginCleanupReview() }
            } else {
                primaryAction("扫描短信", symbol: "magnifyingglass", enabled: !model.busy) { model.scanCleanup() }
            }
        case .review, .history:
            primaryAction("准备扫描", symbol: "arrow.right", enabled: !model.busy) { model.page = .prepare }
        }
    }

    private func primaryAction(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(WorkspaceButtonStyle(kind: .prominent))
            .disabled(!enabled || model.choosingTemplate)
    }
}
