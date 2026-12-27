import Foundation
import ReadiumOPDS
import ReadiumShared

/// 用 Readium OPDS 1/2 解析器解析响应，映射到 Harbor `OPDSFeed`。
/// 网络仍由 `OPDSClient`（限额 / 凭据 / 重定向）负责。
enum OPDSReadiumBridge {
    static func parse(data: Data, url: URL, response: URLResponse) throws -> OPDSFeed {
        if let parseData = try? OPDS1Parser.parse(xmlData: data, url: url, response: response) {
            if let feed = parseData.feed {
                return mapFeed(feed, baseURL: url)
            }
            if let pub = parseData.publication {
                return OPDSFeed(
                    title: pub.metadata.title ?? "Publication",
                    entries: [mapPublication(pub, baseURL: url)],
                    nextURL: nil,
                    searchURL: nil
                )
            }
        }
        if let parseData = try? OPDS2Parser.parse(jsonData: data, url: url, response: response) {
            if let feed = parseData.feed {
                return mapFeed(feed, baseURL: url)
            }
            if let pub = parseData.publication {
                return OPDSFeed(
                    title: pub.metadata.title ?? "Publication",
                    entries: [mapPublication(pub, baseURL: url)],
                    nextURL: nil,
                    searchURL: nil
                )
            }
        }
        throw OPDSError.parse("Readium OPDS 无法识别该目录")
    }

    private static func mapFeed(_ feed: Feed, baseURL: URL) -> OPDSFeed {
        var entries: [OPDSEntry] = []

        for link in feed.navigation {
            entries.append(mapNavigationLink(link, baseURL: baseURL))
        }
        for pub in feed.publications {
            entries.append(mapPublication(pub, baseURL: baseURL))
        }
        for group in feed.groups {
            for link in group.navigation {
                entries.append(mapNavigationLink(link, baseURL: baseURL))
            }
            for pub in group.publications {
                entries.append(mapPublication(pub, baseURL: baseURL))
            }
        }

        let next = absoluteHref(
            feed.links.first(where: { $0.rels.contains(.next) })?.url().string,
            base: baseURL
        )
        let search = absoluteHref(
            feed.links.first(where: { $0.rels.contains(.search) })?.url().string,
            base: baseURL
        )

        return OPDSFeed(
            title: feed.metadata.title,
            entries: entries,
            nextURL: next,
            searchURL: search
        )
    }

    private static func mapNavigationLink(_ link: ReadiumShared.Link, baseURL: URL) -> OPDSEntry {
        let href = absoluteHref(link.url().string, base: baseURL) ?? link.url().string
        let name = link.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (name?.isEmpty == false) ? name! : href
        return OPDSEntry(
            id: href,
            title: title,
            authors: [],
            summary: nil,
            language: nil,
            published: nil,
            coverURL: nil,
            navigationURL: href,
            acquisitionLinks: []
        )
    }

    private static func mapPublication(_ pub: Publication, baseURL: URL) -> OPDSEntry {
        let title = pub.metadata.title ?? "Untitled"
        let authors = pub.metadata.authors.map(\.name)
        let id = pub.metadata.identifier ?? title
        let cover = absoluteHref(
            pub.linkWithRel(.cover)?.url().string
                ?? pub.links.first(where: { $0.rels.contains(where: \.isImage) })?.url().string,
            base: baseURL
        )

        var acquisitions: [OPDSAcquisition] = []
        for link in pub.links {
            let isAcquire = link.rels.contains(where: \.isOPDSAcquisition)
                || (link.mediaType?.string.lowercased().contains("epub") == true)
            guard isAcquire else { continue }
            let href = absoluteHref(link.url().string, base: baseURL) ?? link.url().string
            let type = link.mediaType?.string ?? "application/epub+zip"
            let rel = link.rels.first?.string ?? "http://opds-spec.org/acquisition"
            acquisitions.append(OPDSAcquisition(href: href, type: type, rel: rel))
        }

        return OPDSEntry(
            id: id,
            title: title,
            authors: authors,
            summary: pub.metadata.description,
            language: pub.metadata.languages.first,
            published: pub.metadata.published.map { ISO8601DateFormatter().string(from: $0) },
            coverURL: cover,
            navigationURL: nil,
            acquisitionLinks: acquisitions
        )
    }

    private static func absoluteHref(_ href: String?, base: URL) -> String? {
        guard let href, !href.isEmpty else { return nil }
        if href.hasPrefix("http://") || href.hasPrefix("https://") {
            return href
        }
        return URL(string: href, relativeTo: base)?.absoluteString
    }
}
