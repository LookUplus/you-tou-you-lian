import Foundation
import YellowPageCore

struct MessageBatchReport {
    var removed = Set<Int64>()
    var attempted = 0
    var skipped = 0
    var stopped: String?
}

@MainActor enum MessageBatch {
    static func run(
        targets: [SMSDeletionTarget],
        state: (SMSDeletionTarget) async throws -> SMSDeletionState,
        move: (SMSDeletionTarget) async throws -> Bool,
        shouldStop: () -> Bool = { false },
        verificationTimeout: Duration = .seconds(5),
        progress: (Int, Int) -> Void
    ) async -> MessageBatchReport {
        var result = MessageBatchReport()
        for target in targets {
            do {
                try Task.checkCancellation()
                if shouldStop() { throw CancellationError() }
                progress(result.attempted + 1, targets.count)
                result.attempted += 1
                guard try await state(target) == .active else { result.skipped += 1; continue }
                if shouldStop() { throw CancellationError() }
                guard try await move(target) else { result.skipped += 1; continue }

                let deadline = ContinuousClock.now + verificationTimeout
                var verified = false
                repeat {
                    // The active row can disappear before the recovery record is visible.
                    if try await state(target) == .recentlyDeleted { verified = true; break }
                    try await Task.sleep(for: .milliseconds(160))
                } while ContinuousClock.now < deadline

                guard verified else {
                    throw Failure("系统没有确认这条短信进入「最近删除」。请检查「信息」后再继续。")
                }
                result.removed.insert(target.candidate.id)
            } catch {
                result.stopped = error is CancellationError ? "已停止批量清理。" : String(describing: error)
                break
            }
        }
        return result
    }
}
