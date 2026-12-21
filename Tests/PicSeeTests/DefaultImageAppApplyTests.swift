import AppKit
import Testing
@testable import PicSee

@MainActor
struct DefaultImageAppApplyTests {
    @Test func failureDoesNotPreventLaterFormatsFromBeingSet() async throws {
        let png = try format("PNG")
        let dds = try format("DDS")
        let exr = try format("OpenEXR")
        let hdr = try format("Radiance HDR")
        let jxl = try format("JPEG XL")
        let handler = RecordingDefaultHandler(defaults: Set(png.contentTypes), failures: [dds.id: -50])

        let result = await DefaultImageAppSettings.apply([png, dds, exr, hdr, jxl], deselected: [], using: handler)

        #expect(handler.attempted == [dds.id, exr.id, hdr.id, jxl.id])
        #expect(result.completed == [png, exr, hdr, jxl])
        #expect(result.failures.map(\.format) == [dds])
        #expect(result.failureDetails.contains("DDS"))
        #expect(result.failureDetails.contains("-50"))
        #expect(result.statusMessage == L10n.text("已完成 %1$@ 种，%2$@ 种失败。", "4", "1"))
    }

    @Test func successfulBatchUsesFixedConfirmation() async throws {
        let formats = [try format("DDS"), try format("OpenEXR")]
        let handler = RecordingDefaultHandler(defaults: [formats[0].id])

        let result = await DefaultImageAppSettings.apply(formats, deselected: [], using: handler)

        #expect(result.completed == formats)
        #expect(result.failures.isEmpty)
        #expect(result.statusMessage == L10n.text("默认打开方式设置完成"))
        #expect(formats.allSatisfy { handler.defaultApp(for: $0.id) == .picSee })
    }

    @Test func appliesPreviewOnlyToDeselectedFormatsCurrentlyUsingPicSee() async throws {
        let png = try format("PNG")
        let jpeg = try format("JPEG")
        let gif = try format("GIF")
        let tiff = try format("TIFF")
        let handler = RecordingDefaultHandler(defaults: Set(png.contentTypes + jpeg.contentTypes + tiff.contentTypes))

        let result = await DefaultImageAppSettings.apply([jpeg], deselected: [png, gif], using: handler)

        #expect(handler.attempted.isEmpty)
        #expect(handler.previewAttempts == Array(png.contentTypes.reversed()))
        #expect(handler.defaultApp(for: tiff.id) == .picSee)
        #expect(result.completed == [jpeg, png])
        #expect(result.failures.isEmpty)
    }

    @Test @MainActor func errorAlertPreservesFormatAndErrorCode() async throws {
        let dds = try format("DDS")
        let handler = RecordingDefaultHandler(failures: [dds.id: -50])
        let result = await DefaultImageAppSettings.apply([dds], deselected: [], using: handler)

        let alert = DefaultImageAppSettingsViewController.makeFailureAlert(for: result)

        #expect(alert.messageText == L10n.text("设置默认打开方式失败"))
        #expect(alert.informativeText.contains("DDS"))
        #expect(alert.informativeText.contains("-50"))
        #expect(alert.informativeText.contains(L10n.languageCode == "en" ? "Change All" : "全部更改"))
    }

    @Test func successfulCallWithoutAssociationChangeFailsVerification() async throws {
        let webp = try format("WebP")
        let handler = RecordingDefaultHandler()
        handler.ignored = [webp.id]
        let result = await DefaultImageAppSettings.apply([webp], deselected: [], using: handler)
        #expect(result.completed.isEmpty)
        #expect(result.failures.map(\.format) == [webp])
        #expect(result.failureDetails.contains(webp.id))
        #expect(result.states[webp.id] == AssociationState.none)
    }

    @Test func failedPreviewRestoreKeepsPicSeeChecked() async throws {
        let png = try format("PNG")
        let handler = RecordingDefaultHandler(defaults: Set(png.contentTypes))
        handler.ignored = Set(png.contentTypes)
        let result = await DefaultImageAppSettings.apply([], deselected: [png], using: handler)
        #expect(result.completed.isEmpty)
        #expect(result.failures.map(\.format) == [png])
        #expect(result.states[png.id] == .all)
    }

    @Test func groupedFormatsVerifySubtypesAndOnlyRestoreOwnedTypes() async throws {
        let photoshop = try format("Photoshop")
        let psb = "com.adobe.photoshop-large-image"
        try #require(photoshop.contentTypes.contains(psb))
        let handler = RecordingDefaultHandler(defaults: [photoshop.id])
        handler.ignored = [psb]
        let result = await DefaultImageAppSettings.apply([photoshop], deselected: [], using: handler)
        #expect(handler.attempted == [psb])
        #expect(result.states[photoshop.id] == .partial)
        #expect(result.failureDetails.contains(psb))
        let cleared = await DefaultImageAppSettings.apply([], deselected: [photoshop], using: handler)
        #expect(handler.previewAttempts == [photoshop.id])
        #expect(handler.defaultApp(for: psb) == .other)
        #expect(cleared.states[photoshop.id] == AssociationState.none)
        #expect(cleared.failures.isEmpty)
    }

    @Test func rawResolvesSpecificTypesAndAliasesAreDeduplicated() throws {
        let raw = try format("RAW")
        #expect(raw.contentTypes.contains("com.adobe.raw-image"))
        #expect(raw.contentTypes.contains("com.canon.cr2-raw-image"))
        #expect(raw.contentTypes.contains("com.canon.crw-raw-image"))
        #expect(raw.contentTypes.contains("com.samsung.raw-image"))
        #expect(Set(raw.contentTypes).count == raw.contentTypes.count)
        #expect(!raw.contentTypes.contains("public.image"))
        let jpeg = try format("JPEG")
        #expect(jpeg.contentTypes.first == "public.jpeg")
        #expect(Set(jpeg.contentTypes).count == jpeg.contentTypes.count)
        let heif = try format("HEIF")
        #expect(heif.contentTypes == ["public.heif"])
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

    var ignored: Set<String> = []
    private var preview: Set<String> = []

    func defaultApp(for contentType: String) -> DefaultImageApp {
        if defaults.contains(contentType) { return .picSee }
        return preview.contains(contentType) ? .preview : .other
    }

    func setDefaultApp(for contentType: String, to app: DefaultImageApp) throws {
        switch app {
        case .picSee: attempted.append(contentType)
        case .preview: previewAttempts.append(contentType)
        case .other: Issue.record("Unexpected target")
        }
        if let status = failures[contentType] {
            throw DefaultImageAppError.launchServicesFailed(Int(status), contentType)
        }
        guard !ignored.contains(contentType) else { return }
        if app == .picSee {
            defaults.insert(contentType)
        } else {
            defaults.remove(contentType)
            preview.insert(contentType)
        }
    }
}
