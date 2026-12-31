import CryptoKit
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

    func testRejectsUnexpectedReleaseRedirects() throws {
        for address in ["https://example.org/houleixx/PicSee/releases/tag/v1.2.3",
                        "http://github.com/houleixx/PicSee/releases/tag/v1.2.3",
                        "https://github.com/other/PicSee/releases/tag/v1.2.3",
                        "https://github.com/houleixx/PicSee/releases/tag/extra/v1.2.3"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertThrowsError(try GitHubReleaseClient.release(fromFinalURL: url))
        }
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

    func testPublishedDownloadIfRequested() async throws {
        guard ProcessInfo.processInfo.environment["PICSEE_TEST_DOWNLOAD"] == "1" else {
            throw XCTSkip("Requires access to the public release")
        }
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.116")!)
        let attempts = Attempts()
        let progress = await MainActor.run { LiveProgress() }
        _ = try await UpdateDownloadRace.run(from: source, progress: { progress.value = $0 }, transfer: { url, file, report in
            await attempts.record(url)
            try await UpdateChecker.downloadDMG(url, original: source, to: file, report: report)
            print("Downloaded from", url.host!)
        }, prepare: { file in
            let data = try Data(contentsOf: file)
            XCTAssertEqual(data.count, 4673210)
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                           "4ffb9a0ccdb4433e20ef342230b9bd742464f5eb5122643a5166ac7cab9498c5")
            return source
        })
        let fraction = await progress.value
        XCTAssertGreaterThan(fraction, 0.1)
        let hosts = await attempts.hosts
        XCTAssertEqual(Set(hosts), ["github.com", "picsee.pages.dev"])
    }

    func testEachRouteCanWinAndFailedRoutesAreNotRetried() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        for winner in ["github.com", "picsee.pages.dev"] {
            let calls = Attempts()
            let url = try await UpdateDownloadRace.run(from: source, progress: { _ in }, transfer: { url, file, report in
                await calls.record(url)
                if url.host != winner { throw URLError(.noPermissionsToReadFile) }
                try await Task.sleep(for: .milliseconds(30))
                report(524288, 1048576)
                try Data(url.absoluteString.utf8).write(to: file)
            }, prepare: { file in
                URL(string: try String(contentsOf: file, encoding: .utf8))!
            })
            XCTAssertEqual(url.host, winner)
            let hosts = await calls.hosts
            XCTAssertEqual(hosts.sorted(), ["github.com", "picsee.pages.dev"])
        }
    }

    func testSlowLeaderRetainsItsDownloadWhileStandbyRestarts() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        let calls = Attempts()
        let url = try await UpdateDownloadRace.run(from: source, progress: { _ in }, interval: .milliseconds(30),
            transfer: { url, file, report in
                await calls.record(url)
                if url == source {
                    report(524288, 1048576)
                    try await Task.sleep(for: .seconds(2))
                    throw URLError(.timedOut)
                }
                if await calls.hosts.filter({ $0 == "picsee.pages.dev" }).count == 1 {
                    try await Task.sleep(for: .seconds(2))
                }
                try Data(url.absoluteString.utf8).write(to: file)
            }, prepare: { URL(string: try String(contentsOf: $0, encoding: .utf8))! })
        XCTAssertEqual(url.host, "picsee.pages.dev")
        let hosts = await calls.hosts
        XCTAssertEqual(hosts.sorted(), ["github.com", "picsee.pages.dev", "picsee.pages.dev"])
    }

    func testFailedVerificationCanUseOtherFile() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        var checked = Set<URL>()
        _ = try await UpdateDownloadRace.run(from: source, progress: { _ in }, transfer: { _, file, _ in
            try Data([1]).write(to: file)
        }, prepare: { file in
            checked.insert(file)
            if checked.count == 1 { throw UpdateInstaller.Failure.invalidApplication }
            return file
        })
        XCTAssertEqual(checked.count, 2)
        XCTAssertTrue(checked.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testCancellationStopsBothRoutes() async throws {
        let source = GitHubReleaseClient.dmgDownloadURL(for: AppVersion("0.2.115")!)
        let calls = Attempts()
        let job = Task {
            try await UpdateDownloadRace.run(from: source, progress: { _ in }, transfer: { url, _, _ in
                await calls.record(url)
                try await Task.sleep(for: .seconds(5))
            }, prepare: { _ in XCTFail("Canceled download reached installer"); return source })
        }
        for _ in 0..<100 {
            if await calls.hosts.count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        job.cancel()
        do { _ = try await job.value; XCTFail("expected cancellation") }
        catch is CancellationError {}
        let hosts = await calls.hosts
        XCTAssertEqual(hosts.count, 2)
    }

    @MainActor private final class LiveProgress { var value = 0.0 }

    private actor Attempts {
        var hosts: [String] = []
        func record(_ url: URL) { hosts.append(url.host!) }
    }
}
