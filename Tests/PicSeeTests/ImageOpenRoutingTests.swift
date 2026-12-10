import XCTest
@testable import PicSee

final class ImageOpenRoutingTests: XCTestCase {
    func testMultiWindowOpensEveryImageInOrder() {
        let urls = [
            URL(fileURLWithPath: "/tmp/1.png"),
            URL(fileURLWithPath: "/tmp/2.png"),
            URL(fileURLWithPath: "/tmp/3.png")
        ]

        XCTAssertEqual(ImageOpenRouting.urlsToOpen(urls, singleWindowEnabled: false), urls)
    }
}
