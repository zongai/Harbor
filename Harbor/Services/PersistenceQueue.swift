import Foundation

/// 持久化串行队列：保证 feeds 写入顺序，旧快照不覆盖新数据
final class PersistenceQueue {
    static let shared = PersistenceQueue()
    private let queue = DispatchQueue(label: "harbor.persistence", qos: .utility)

    /// 在串行队列上执行持久化操作，确保写盘完成后再返回
    func sync<T>(_ operation: () throws -> T) rethrows -> T {
        try queue.sync(execute: operation)
    }
}

/// 持久化错误（写入/读取可见，不再静默吞掉）
enum PersistenceError: LocalizedError, Sendable {
    case writeFailed(Error)
    case readFailed(Error)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .writeFailed(let e): return "持久化写入失败：\(e.localizedDescription)"
        case .readFailed(let e): return "持久化读取失败：\(e.localizedDescription)"
        case .invalidData: return "持久化数据无效"
        }
    }
}
