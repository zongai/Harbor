import Foundation

/// E2：阅读引擎选择。默认旧版，直到 E5 验收后才可改默认。
enum ReaderEngine: String, CaseIterable, Identifiable, Sendable {
    case legacy
    case readium

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .legacy: return "经典阅读器"
        case .readium: return "Readium 引擎（实验）"
        }
    }

    private static let defaultsKey = "harbor.readerEngine"

    static var current: ReaderEngine {
        get {
            let raw = AppStorageEnvironment.defaults.string(forKey: defaultsKey) ?? ""
            return ReaderEngine(rawValue: raw) ?? .legacy
        }
        set {
            AppStorageEnvironment.defaults.set(newValue.rawValue, forKey: defaultsKey)
        }
    }
}
