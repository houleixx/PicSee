import Foundation

enum ImageOpenRouting {
    static func urlsToOpen(_ urls: [URL], singleWindowEnabled: Bool) -> [URL] {
        singleWindowEnabled ? Array(urls.prefix(1)) : urls
    }
}
