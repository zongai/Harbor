import Foundation

/// 阅读引擎。默认 Readium；经典引擎仍可选。
enum ReaderEngine: String, CaseIterable, Identifiable, Sendable {
    case readium
    case legacy

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .readium: return "Readium 阅读器"
        case .legacy: return "经典阅读器"
        }
    }

    private static let defaultsKey = "harbor.readerEngine"

    static var current: ReaderEngine {
        get {
            let raw = AppStorageEnvironment.defaults.string(forKey: defaultsKey) ?? ""
            // 无设置时默认 Readium；旧值 legacy / readium 仍有效
            if raw.isEmpty { return .readium }
            return ReaderEngine(rawValue: raw) ?? .readium
        }
        set {
            AppStorageEnvironment.defaults.set(newValue.rawValue, forKey: defaultsKey)
        }
    }
}
