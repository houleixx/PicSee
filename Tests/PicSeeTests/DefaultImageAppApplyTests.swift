import AppKit
import Testing
@testable import PicSee

struct DefaultImageAppApplyTests {
    @Test func failureDoesNotPreventLaterFormatsFromBeingSet() throws {
        let png = try format("PNG")
        let dds = try format("DDS")
        let exr = try format("OpenEXR")
        let hdr = try format("Radiance HDR")
        let jxl = try format("JPEG XL")
        let handler = RecordingDefaultHandler(defaults: [png.id], failures: [dds.id: -50])

        let result = DefaultImageAppSettings.apply([png, dds, exr, hdr, jxl], deselected: [], using: handler)

        #expect(handler.attempted == [dds.id, exr.id, hdr.id, jxl.id])
        #expect(result.completed == [png, exr, hdr, jxl])
        #expect(result.failures.map(\.format) == [dds])
        #expect(result.failureDetails.contains("DDS"))
        #expect(result.failureDetails.contains("-50"))
        #expect(result.statusMessage == L10n.text("已完成 %1$@ 种，%2$@ 种失败。", "4", "1"))
    }

    @Test func successfulBatchUsesFixedConfirmation() throws {
        let formats = [try format("DDS"), try format("OpenEXR")]
        let handler = RecordingDefaultHandler(defaults: [formats[0].id])

        let result = DefaultImageAppSettings.apply(formats, deselected: [], using: handler)

        #expect(result.completed == formats)
        #expect(result.failures.isEmpty)
        #expect(result.statusMessage == L10n.text("默认打开方式设置完成"))
        #expect(formats.allSatisfy { handler.isDefaultApp(for: $0) })
    }

    @Test func appliesPreviewOnlyToDeselectedFormatsCurrentlyUsingPicSee() throws {
        let png = try format("PNG")
        let jpeg = try format("JPEG")
        let gif = try format("GIF")
        let tiff = try format("TIFF")
        let handler = RecordingDefaultHandler(defaults: [png.id, jpeg.id, tiff.id])

        let result = DefaultImageAppSettings.apply([jpeg], deselected: [png, gif], using: handler)

        #expect(handler.attempted.isEmpty)
        #expect(handler.previewAttempts == [png.id])
        #expect(handler.isDefaultApp(for: tiff))
        #expect(result.completed == [jpeg, png])
        #expect(result.failures.isEmpty)
    }

    @Test @MainActor func errorAlertPreservesFormatAndErrorCode() throws {
        let dds = try format("DDS")
        let handler = RecordingDefaultHandler(failures: [dds.id: -50])
        let result = DefaultImageAppSettings.apply([dds], deselected: [], using: handler)

        let alert = DefaultImageAppSettingsViewController.makeFailureAlert(for: result)

        #expect(alert.messageText == L10n.text("设置默认打开方式失败"))
        #expect(alert.informativeText.contains("DDS"))
        #expect(alert.informativeText.contains("-50"))
        #expect(alert.informativeText.contains(L10n.languageCode == "en" ? "Change All" : "全部更改"))
    }

    private func format(_ label: String) throws -> DefaultImageFormat {
        try #require(DefaultImageAppSettings.formats.first { $0.label == label })
    }
}

final class RecordingDefaultHandler: DefaultImageAppHandling {
    private var defaults: Set<String>
    private let failures: [String: OSStatus]
    private(set) var attempted: [String] = []
    private(set) var previewAttempts: [String] = []

    init(defaults: Set<String> = [], failures: [String: OSStatus] = [:]) {
        self.defaults = defaults
        self.failures = failures
    }

    func isDefaultApp(for format: DefaultImageFormat) -> Bool {
        defaults.contains(format.id)
    }

    func setDefaultApp(for format: DefaultImageFormat, to app: DefaultImageApp) throws {
        switch app {
        case .picSee: attempted.append(format.id)
        case .preview: previewAttempts.append(format.id)
        }
        if let status = failures[format.id] {
            throw DefaultImageAppError.launchServicesFailed(status, format.contentType)
        }
        switch app {
        case .picSee: defaults.insert(format.id)
        case .preview: defaults.remove(format.id)
        }
    }
}
