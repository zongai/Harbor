
import SwiftUI

/// O3：进程内下载队列状态与取消
struct OPDSDownloadQueueView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    private var queue = OPDSDownloadQueue.shared

    var body: some View {
        List {
            if queue.items.isEmpty {
                Text("队列为空")
                    .foregroundStyle(theme.muted)
            } else {
                ForEach(queue.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(AppTypography.body())
                        HStack {
                            Text(statusLabel(item.status))
                                .font(AppTypography.caption())
                                .foregroundStyle(theme.muted)
                            Spacer()
                            if item.status == .downloading || item.status == .queued {
                                Button("取消") {
                                    queue.cancel(id: item.id)
                                }
                                .font(AppTypography.caption())
                            }
                        }
                        if item.status == .downloading {
                            ProgressView(value: item.progress)
                        }
                        if let err = item.errorMessage {
                            Text(err)
                                .font(AppTypography.caption())
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .navigationTitle("下载队列")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
    }

    private func statusLabel(_ s: OPDSDownloadQueue.Item.Status) -> String {
        switch s {
        case .queued: return "排队中"
        case .downloading: return "下载中"
        case .completed: return "完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}
