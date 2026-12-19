import XCTest
@testable import PicSee

final class GitHubReleaseClientTests: XCTestCase {
    func testVersionCacheSkipsGitHub() async throws {
        let release = try await GitHubReleaseClient.fetchLatest { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://picsee.pages.dev/updates/latest")
            XCTAssertEqual(request.timeoutInterval, 5)
            return (Data(#"{"tag_name":"v0.2.115"}"#.utf8),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertEqual(release.tagName, "v0.2.115")
        XCTAssertEqual(release.dmgURL.host, "github.com")
    }

    func testInvalidOrUnavailableCacheUsesGitHub() async throws {
        for status in [0, 200, 502] {
            var attempts: [URL] = []
            let release = try await GitHubReleaseClient.fetchLatest { request in
                let url = try XCTUnwrap(request.url)
                attempts.append(url)
                if url == GitHubReleaseClient.versionHintURL {
                    if status == 0 { throw URLError(.timedOut) }
                    let body = status == 200 ? #"{"tag_name":"v42"}"# : #"{"tag_name":"v1.0.0"}"#
                    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
                let final = URL(string: "https://github.com/houleixx/PicSee/releases/tag/v0.2.115")!
                return (Data(), HTTPURLResponse(url: final, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            XCTAssertEqual(attempts, [GitHubReleaseClient.versionHintURL, GitHubReleaseClient.latestReleaseURL])
            XCTAssertEqual(release.tagName, "v0.2.115")
        }
    }

    func testCancelledVersionCheckDoesNotRetry() async {
        do {
            _ = try await GitHubReleaseClient.fetchLatest { request in
                XCTAssertEqual(request.url, GitHubReleaseClient.versionHintURL)
                throw URLError(.cancelled)
            }
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
    }

    func testDecodesLatestReleaseTag() throws {
        let data = Data(#"{"tag_name":"v0.2.13"}"#.utf8)

        let release = try GitHubReleaseClient.decodeRelease(from: data)

        XCTAssertEqual(release.tagName, "v0.2.13")
        XCTAssertEqual(release.version.displayString, "0.2.13")
    }

    func testBuildsDeterministicDMGDownloadURL() throws {
        let version = try XCTUnwrap(AppVersion("0.2.13"))

        let url = GitHubReleaseClient.dmgDownloadURL(for: version)

        XCTAssertEqual(
            url.absoluteString,
            "https://github.com/houleixx/PicSee/releases/download/v0.2.13/PicSee-0.2.13.dmg"
        )
    }

    func testRejectsInvalidReleaseTag() {
        let data = Data(#"{"tag_name":"latest"}"#.utf8)

        XCTAssertThrowsError(try GitHubReleaseClient.decodeRelease(from: data))
    }

    func testBuildsLatestReleaseRedirectRequestWithoutUsingGitHubAPI() {
        let request = GitHubReleaseClient.makeLatestReleaseRequest()

        XCTAssertEqual(request.url, GitHubReleaseClient.latestReleaseURL)
        XCTAssertEqual(request.url?.absoluteString, "https://github.com/houleixx/PicSee/releases/latest")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "PicSee")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
    }

    func testParsesLatestReleaseFromRedirectedTagURL() throws {
        let responseURL = try XCTUnwrap(URL(string: "https://github.com/houleixx/PicSee/releases/tag/v0.2.13"))

        let release = try GitHubReleaseClient.release(fromFinalURL: responseURL)

        XCTAssertEqual(release.tagName, "v0.2.13")
        XCTAssertEqual(release.version.displayString, "0.2.13")
        XCTAssertEqual(
            release.dmgURL.absoluteString,
            "https://github.com/houleixx/PicSee/releases/download/v0.2.13/PicSee-0.2.13.dmg"
        )
    }

    func testProxyFallsBackToTheSameGitHubRelease() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        var attempts: [URL] = []
        let result = try await UpdateChecker.prepareWithFallback(from: source, progress: { _ in }) { url in
            attempts.append(url)
            if attempts.count == 1 { throw UpdateInstaller.Failure.invalidResponse }
            return url
        }
        XCTAssertEqual(attempts.map(\.absoluteString), [
            "https://picsee.pages.dev/download/PicSee-0.2.115.dmg",
            source.absoluteString,
        ])
        XCTAssertEqual(result, source)
    }

    func testProxySuccessAndCancellationDoNotStartAnotherDownload() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        for cancel in [false, true] {
            var attempts = 0
            do {
                let result = try await UpdateChecker.prepareWithFallback(from: source, progress: { _ in }) { url in
                    attempts += 1
                    if cancel { throw CancellationError() }
                    return url
                }
                XCTAssertFalse(cancel)
                XCTAssertEqual(result.host, "picsee.pages.dev")
            } catch is CancellationError {
                XCTAssertTrue(cancel)
            }
            XCTAssertEqual(attempts, 1)
        }
    }
}
