import Foundation

struct GitHubRelease: Equatable {
    let tagName: String
    let version: AppVersion
    let dmgURL: URL
}

enum GitHubReleaseClientError: Error {
    case invalidReleaseTag(String)
    case invalidHTTPStatus(Int)
}

struct GitHubReleaseClient {
    static let versionHintURL = URL(string: "https://picsee.pages.dev/updates/latest")!
    static let latestReleaseURL = URL(string: "https://github.com/houleixx/PicSee/releases/latest")!

    private struct ReleasePayload: Decodable {
        let tagName: String

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
        }
    }

    func fetchLatestRelease() async throws -> GitHubRelease {
        try await Self.fetchLatest { try await URLSession.shared.data(for: $0) }
    }

    static func fetchLatest(
        using load: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> GitHubRelease {
        try Task.checkCancellation()
        var request = URLRequest(url: versionHintURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("PicSee", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await load(request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               http.url == versionHintURL, data.count <= 1024 {
                let release = try decodeRelease(from: data)
                if release.tagName.wholeMatch(of: /^v(?:0|[1-9][0-9]{0,9})(?:[.](?:0|[1-9][0-9]{0,9})){2}$/) != nil {
                    return release
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            // Network and decoding failures fall through to the public release page.
        }

        try Task.checkCancellation()
        let (data, response) = try await load(makeLatestReleaseRequest())
        if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
            throw GitHubReleaseClientError.invalidHTTPStatus(httpResponse.statusCode)
        }
        if let finalURL = response.url {
            return try Self.release(fromFinalURL: finalURL)
        }
        return try Self.decodeRelease(from: data)
    }

    static func makeLatestReleaseRequest() -> URLRequest {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("PicSee", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        return request
    }

    static func release(fromFinalURL url: URL) throws -> GitHubRelease {
        let tagName = url.lastPathComponent
        guard url.scheme == "https", url.host == "github.com", url.port == nil,
              url.user == nil, url.password == nil,
              url.path(percentEncoded: true) == "/houleixx/PicSee/releases/tag/\(tagName)",
              tagName.wholeMatch(of: /^v(?:0|[1-9][0-9]{0,9})(?:[.](?:0|[1-9][0-9]{0,9})){2}$/) != nil,
              let version = AppVersion(tagName) else {
            throw GitHubReleaseClientError.invalidReleaseTag(tagName)
        }

        return GitHubRelease(
            tagName: tagName,
            version: version,
            dmgURL: dmgDownloadURL(for: version)
        )
    }

    static func decodeRelease(from data: Data) throws -> GitHubRelease {
        let payload = try JSONDecoder().decode(ReleasePayload.self, from: data)
        guard let version = AppVersion(payload.tagName) else {
            throw GitHubReleaseClientError.invalidReleaseTag(payload.tagName)
        }

        return GitHubRelease(
            tagName: payload.tagName,
            version: version,
            dmgURL: dmgDownloadURL(for: version)
        )
    }

    static func dmgDownloadURL(for version: AppVersion) -> URL {
        URL(string: "https://github.com/houleixx/PicSee/releases/download/v\(version.displayString)/PicSee-\(version.displayString).dmg")!
    }
}
