import Foundation
import ReadiumShared
import ReadiumStreamer
import ReadiumNavigator

/// 确认 SPM 产品已链接（exact 3.11.1）。完整打开 EPUB + Navigator 在 E1 原型 UI 中继续。
enum ReadiumLinkage {
    static var toolkitVersionHint: String { "3.11.1" }

    /// 创建 Streamer 侧 HTTP 客户端（占位，验证符号可见）
    static func makeHTTPClient() -> DefaultHTTPClient {
        DefaultHTTPClient()
    }

    /// 创建资源检索器
    static func makeAssetRetriever() -> AssetRetriever {
        AssetRetriever(httpClient: makeHTTPClient())
    }
}
