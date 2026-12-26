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
