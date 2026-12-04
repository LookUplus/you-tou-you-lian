import AppKit
import SwiftUI
import YellowPageCore

struct HistoryWorkspace: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceHeading(title: "操作记录",
                             subtitle: "查看号码和标签的保存结果，需要时可撤销。",
                             symbol: "clock.arrow.circlepath")
                .padding(.bottom, 3)
            controls
            if !model.historyWarning.isEmpty {
                Label(model.historyWarning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Palette.accentText(in: scheme))
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panelSurface(radius: 13, accent: true)
            }
            if model.records.isEmpty {
                WorkspaceEmptyState(title: "还没有操作记录", detail: "保存后可在这里查看变更。",
                                    symbol: "clock.arrow.circlepath")
                    .panelSurface()
            } else {
                WorkspaceRows(count: model.records.count) {
                    ForEach(model.records) { record in
                        recordRow(record)
                        if record.id != model.records.last?.id {
                            Divider().padding(.leading, 61)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .panelSurface()
            }
        }
        .padding(.top, 24)
        .padding(.bottom, 9)
        .workspaceColumn()
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(model.busy || model.choosingTemplate)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Text("\(model.records.count) 条记录")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary(in: scheme))
            Spacer(minLength: 4)
            Button { model.loadHistory() } label: {
                Label("刷新记录", systemImage: "arrow.clockwise")
            }
            Button { model.revealRecords() } label: {
                Label("打开记录文件夹", systemImage: "folder")
            }
            .disabled(model.records.isEmpty && model.historyWarning.isEmpty)
        }
        .buttonStyle(WorkspaceButtonStyle())
    }

    private func recordRow(_ record: WorkspaceRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            WorkspaceIcon(symbol: record.undone ? "arrow.uturn.backward" : record.pending > 0 ? "exclamationmark.triangle" : "clock",
                          accent: record.pending > 0)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 10) {
                    Text(record.date.formatted(date: .abbreviated, time: .standard))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.title(in: scheme))
                    Spacer(minLength: 8)
                    WorkspacePill(title: recordStatus(record),
                                  symbol: record.pending > 0 ? "exclamationmark.triangle" : record.undone ? "arrow.uturn.backward" : "clock",
                                  tone: record.pending > 0 ? .accent : (record.added > 0 || record.relabeled > 0) && !record.undone ? .success : .neutral)
                }
                Text(record.names.isEmpty ? "没有完成名片保存" : record.names.joined(separator: "、"))
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if record.notApplied > 0 {
                    Text("部分变更尚未保存，可以重新扫描。")
                        .font(.caption).foregroundStyle(Palette.secondary(in: scheme))
                }
                if record.present > 0 {
                    Text("发现部分变更已存在，请在名片中核对。")
                        .font(.caption).foregroundStyle(Palette.secondary(in: scheme))
                }
                if record.pending > 0 {
                    Text("\(record.pending) 张名片的保存结果需核对")
                        .font(.caption).foregroundStyle(Palette.accentText(in: scheme))
                }
                HStack(spacing: 7) {
                    Button("查看记录文件") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)])
                    }
                    Button("撤销这次变更…") { model.undoRecord = record }
                        .disabled(record.undone || (record.added == 0 && record.relabeled == 0))
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .compact))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }

    private func recordStatus(_ record: WorkspaceRecord) -> String {
        if record.undone { return "已撤销" }
        let summary = AppModel.changeSummary(added: record.added, relabeled: record.relabeled)
        if !summary.isEmpty { return summary }
        if record.pending > 0 { return "保存待核对" }
        if record.present > 0 { return "发现已有变更" }
        return "未保存变更"
    }
}
