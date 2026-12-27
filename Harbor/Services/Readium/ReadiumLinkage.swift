import Foundation
import UIKit
import ReadiumShared
import ReadiumStreamer
import ReadiumNavigator

/// SPM 链接探测 + 打开本地 EPUB（E1 原型，无正式 UI）
enum ReadiumLinkage {
    static var toolkitVersionHint: String { "3.11.1" }

    static func makeHTTPClient() -> DefaultHTTPClient {
        DefaultHTTPClient()
    }

    static func makeAssetRetriever() -> AssetRetriever {
        AssetRetriever(httpClient: makeHTTPClient())
    }

    static func makePublicationOpener() -> PublicationOpener {
        let httpClient = makeHTTPClient()
        let assetRetriever = AssetRetriever(httpClient: httpClient)
        return PublicationOpener(
            parser: DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: assetRetriever,
                pdfFactory: DefaultPDFDocumentFactory()
            ),
            contentProtections: []
        )
    }

    /// 打开本地 EPUB，返回 Publication（供原型验证目录 / 资源）
    static func openLocalEPUB(at fileURL: URL) async throws -> Publication {
        guard let absolute = FileURL(url: fileURL) else {
            throw ReadiumOpenError.invalidURL
        }
        let assetRetriever = makeAssetRetriever()
        let asset = try await assetRetriever.retrieve(url: absolute).get()
        let opener = makePublicationOpener()
        return try await opener.open(
            asset: asset,
            allowUserInteraction: false,
            sender: nil as UIViewController?
        ).get()
    }

    enum ReadiumOpenError: Error {
        case invalidURL
    }
}
