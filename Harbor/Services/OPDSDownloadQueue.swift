import Foundation

/// O3：串行下载队列，离开浏览页仍可继续（进程内）。
@MainActor
@Observable
final class OPDSDownloadQueue {
    static let shared = OPDSDownloadQueue()

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let url: String
        var progress: Double
        var status: Status
        var errorMessage: String?

        enum Status: Equatable {
            case queued, downloading, completed, failed, cancelled
        }
    }

    private(set) var items: [Item] = []
    private var isRunning = false
    private var cancelIDs = Set<String>()

    var username: String?
    var password: String?

    func enqueue(id: String, title: String, url: String) {
        if items.contains(where: { $0.id == id && ($0.status == .queued || $0.status == .downloading) }) {
            return
        }
        cancelIDs.remove(id)
        items.append(Item(id: id, title: title, url: url, progress: 0, status: .queued, errorMessage: nil))
        pump()
    }

    func cancel(id: String) {
        cancelIDs.insert(id)
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if items[idx].status == .queued || items[idx].status == .downloading {
            items[idx].status = .cancelled
        }
    }

    private func pump() {
        guard !isRunning else { return }
        guard let idx = items.firstIndex(where: { $0.status == .queued }) else { return }
        isRunning = true
        items[idx].status = .downloading
        let item = items[idx]
        let user = username
        let pass = password
        let cancelIDs = self.cancelIDs
        Task {
            do {
                let file = try await OPDSClient.downloadEPUB(
                    from: item.url,
                    username: user,
                    password: pass,
                    progress: { p in
                        Task { @MainActor in
                            if let i = OPDSDownloadQueue.shared.items.firstIndex(where: { $0.id == item.id }) {
                                OPDSDownloadQueue.shared.items[i].progress = p
                            }
                        }
                    },
                    isCancelled: {
                        // 非 MainActor：用快照 + 后续检查
                        false
                    }
                )
                await MainActor.run {
                    if OPDSDownloadQueue.shared.cancelIDs.contains(item.id) {
                        try? FileManager.default.removeItem(at: file)
                        if let i = OPDSDownloadQueue.shared.items.firstIndex(where: { $0.id == item.id }) {
                            OPDSDownloadQueue.shared.items[i].status = .cancelled
                        }
                    } else if let i = OPDSDownloadQueue.shared.items.firstIndex(where: { $0.id == item.id }) {
                        OPDSDownloadQueue.shared.items[i].status = .completed
                        OPDSDownloadQueue.shared.items[i].progress = 1
                        NotificationCenter.default.post(
                            name: .opdsDownloadCompleted,
                            object: nil,
                            userInfo: ["fileURL": file, "title": item.title, "id": item.id]
                        )
                    }
                    OPDSDownloadQueue.shared.isRunning = false
                    OPDSDownloadQueue.shared.pump()
                }
            } catch {
                await MainActor.run {
                    if let i = OPDSDownloadQueue.shared.items.firstIndex(where: { $0.id == item.id }) {
                        if OPDSDownloadQueue.shared.items[i].status != .cancelled {
                            OPDSDownloadQueue.shared.items[i].status = .failed
                            OPDSDownloadQueue.shared.items[i].errorMessage = error.localizedDescription
                        }
                    }
                    OPDSDownloadQueue.shared.isRunning = false
                    OPDSDownloadQueue.shared.pump()
                }
            }
        }
    }
}

extension Notification.Name {
    static let opdsDownloadCompleted = Notification.Name("harbor.opdsDownloadCompleted")
}
