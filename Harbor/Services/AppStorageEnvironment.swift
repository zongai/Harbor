import Foundation

// MARK: - Ubiquitous KVS 抽象（生产包装 NSUbiquitousKeyValueStore；测试 = 内存）

protocol UbiquitousKeyValueStoring: AnyObject {
    func object(forKey aKey: String) -> Any?
    func data(forKey aKey: String) -> Data?
    func set(_ anObject: Any?, forKey aKey: String)
    func removeObject(forKey aKey: String)
    func dictionaryRepresentation() -> [String: Any]
    @discardableResult
    func synchronize() -> Bool
}

/// 生产：包装系统 KVS（避免 extension 在部分 SDK 上的协议一致性问题）
final class SystemUbiquitousKeyValueStore: UbiquitousKeyValueStoring {
    private let store: NSUbiquitousKeyValueStore

    init(_ store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    func object(forKey aKey: String) -> Any? { store.object(forKey: aKey) }
    func data(forKey aKey: String) -> Data? { store.object(forKey: aKey) as? Data }
    func set(_ anObject: Any?, forKey aKey: String) { store.set(anObject, forKey: aKey) }
    func removeObject(forKey aKey: String) { store.removeObject(forKey: aKey) }
    func dictionaryRepresentation() -> [String: Any] { store.dictionaryRepresentation }
    func synchronize() -> Bool { store.synchronize() }

    /// 供 NotificationCenter 使用真实对象
    var notificationObject: AnyObject { store }
}

/// 测试用内存 KVS（不触碰真实 iCloud）
final class InMemoryUbiquitousKeyValueStore: UbiquitousKeyValueStoring, @unchecked Sendable {
    private var storage: [String: Any] = [:]
    private let lock = NSLock()

    func object(forKey aKey: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return storage[aKey]
    }

    func data(forKey aKey: String) -> Data? {
        object(forKey: aKey) as? Data
    }

    func set(_ anObject: Any?, forKey aKey: String) {
        lock.lock(); defer { lock.unlock() }
        if let anObject {
            storage[aKey] = anObject
        } else {
            storage.removeValue(forKey: aKey)
        }
    }

    func removeObject(forKey aKey: String) {
        set(nil, forKey: aKey)
    }

    func dictionaryRepresentation() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func synchronize() -> Bool { true }
}

// MARK: - 统一存储环境

/// 文件根目录、UserDefaults、钥匙串服务名、iCloud KVS 的唯一注入点。
/// 生产默认值与改造前完全一致；检测到 XCTest 时自动切到临时目录与独立 suite。
struct AppStorageEnvironment: @unchecked Sendable {
    /// Application Support 下的「Harbor」根目录（或测试临时根）
    let fileRoot: URL
    let defaults: UserDefaults
    /// Keychain `kSecAttrService`
    let keychainService: String
    let iCloudStore: UbiquitousKeyValueStoring

    // MARK: 全局当前环境（首次访问时根据是否 XCTest 选定）

    private static let lock = NSLock()
    private static var _current: AppStorageEnvironment?

    /// 当前环境。首次读取时：若在 XCTest 进程则自动 `makeEphemeral()`，否则生产默认。
    static var current: AppStorageEnvironment {
        lock.lock(); defer { lock.unlock() }
        if let c = _current { return c }
        let made = isRunningUnderXCTest ? makeEphemeral() : makeProduction()
        _current = made
        return made
    }

    /// 测试可显式替换（例如每个用例独立 suite）。须在任何 AppStore / OfflineCache 访问之前调用。
    static func install(_ env: AppStorageEnvironment) {
        lock.lock(); defer { lock.unlock() }
        _current = env
    }

    /// 恢复为「下次访问时重新按规则创建」
    static func reset() {
        lock.lock(); defer { lock.unlock() }
        _current = nil
    }

    /// XCTest 进程检测：环境变量或已加载 XCTestCase 类（在 AppStore 创建之前即可判定）
    static var isRunningUnderXCTest: Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        return false
    }

    // MARK: 工厂

    /// 生产环境：路径/键/服务名与改造前一致
    static func makeProduction() -> AppStorageEnvironment {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("Harbor", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return AppStorageEnvironment(
            fileRoot: root,
            defaults: .standard,
            keychainService: "com.example.Harbor.keys",
            iCloudStore: SystemUbiquitousKeyValueStore(.default)
        )
    }

    /// 测试用隔离环境：临时目录 + suite UserDefaults + 独立钥匙串服务名 + 内存 KVS
    static func makeEphemeral(label: String = UUID().uuidString) -> AppStorageEnvironment {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HarborTests-\(label)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suiteName = "HarborTests.\(label)"
        UserDefaults().removePersistentDomain(forName: suiteName)
        let defaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        return AppStorageEnvironment(
            fileRoot: root,
            defaults: defaults,
            keychainService: "com.example.Harbor.tests.\(label)",
            iCloudStore: InMemoryUbiquitousKeyValueStore()
        )
    }
}

// MARK: - 便捷访问

extension AppStorageEnvironment {
    static var defaults: UserDefaults { current.defaults }
    static var fileRoot: URL { current.fileRoot }
    static var keychainService: String { current.keychainService }
    static var iCloudStore: UbiquitousKeyValueStoring { current.iCloudStore }
}
