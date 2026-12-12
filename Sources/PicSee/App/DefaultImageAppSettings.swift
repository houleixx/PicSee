import AppKit
import Foundation
import UniformTypeIdentifiers

struct DefaultImageFormat: Equatable, Identifiable {
    let id: String
    let label: String
    let contentType: String
    let extensions: String
    let contentTypes: [String]

    init(label: String, contentType: String, extensions: String) {
        self.id = contentType
        self.label = label
        self.contentType = contentType
        self.extensions = extensions

        // Resolve one specific image type per extension. Avoid catch-all document handlers.
        let suffixes = extensions.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var types = [contentType]
        for suffix in suffixes {
            guard let type = UTType(filenameExtension: suffix, conformingTo: .image),
                  type.isDeclared, !types.contains(type.identifier),
                  let preferred = type.preferredFilenameExtension, suffixes.contains(preferred),
                  type.tags[.filenameExtension]?.allSatisfy({ suffixes.contains($0.lowercased()) }) == true
            else { continue }
            types.append(type.identifier)
        }
        self.contentTypes = types
    }
}

enum DefaultImageAppSettings {
    static let formats: [DefaultImageFormat] = [
        DefaultImageFormat(label: "JPEG", contentType: "public.jpeg", extensions: "jpg, jpeg"),
        DefaultImageFormat(label: "PNG", contentType: "public.png", extensions: "png"),
        DefaultImageFormat(label: "GIF", contentType: "com.compuserve.gif", extensions: "gif"),
        DefaultImageFormat(label: "HEIC", contentType: "public.heic", extensions: "heic"),
        DefaultImageFormat(label: "TIFF", contentType: "public.tiff", extensions: "tif, tiff"),
        DefaultImageFormat(label: "BMP", contentType: "com.microsoft.bmp", extensions: "bmp"),
        DefaultImageFormat(label: "WebP", contentType: "org.webmproject.webp", extensions: "webp"),
        DefaultImageFormat(label: "RAW", contentType: "public.camera-raw-image", extensions: "dng, cr2, cr3, nef, arw, raf, rw2"),
        DefaultImageFormat(label: "AVIF", contentType: "public.avif", extensions: "avif"),
        DefaultImageFormat(label: "SVG", contentType: "public.svg-image", extensions: "svg"),
        DefaultImageFormat(label: "ICO", contentType: "com.microsoft.ico", extensions: "ico"),
        DefaultImageFormat(label: "ICNS", contentType: "com.apple.icns", extensions: "icns"),
        DefaultImageFormat(label: "JPEG 2000", contentType: "public.jpeg-2000", extensions: "jp2, j2k, jpf, jpx"),
        DefaultImageFormat(label: "Photoshop", contentType: "com.adobe.photoshop-image", extensions: "psd, psb"),
        DefaultImageFormat(label: "TGA", contentType: "com.truevision.tga-image", extensions: "tga"),
        DefaultImageFormat(label: "DDS", contentType: "com.microsoft.dds", extensions: "dds"),
        DefaultImageFormat(label: "OpenEXR", contentType: "com.ilm.openexr-image", extensions: "exr"),
        DefaultImageFormat(label: "Radiance HDR", contentType: "public.radiance", extensions: "hdr"),
        DefaultImageFormat(label: "JPEG XL", contentType: "public.jpeg-xl", extensions: "jxl")
    ]

    static var fallbackInstructions: String { L10n.text("其他格式可在 Finder 的“显示简介”→“打开方式”中选择 PicSee，并点“全部更改…”。") }

    static func shouldShowSettingsWindowAfterLaunch(didReceiveOpenRequest: Bool, hasOpenViewer: Bool) -> Bool {
        !didReceiveOpenRequest && !hasOpenViewer
    }

    @MainActor
    static func apply(
        _ selected: [DefaultImageFormat],
        deselected: [DefaultImageFormat],
        using handler: any DefaultImageAppHandling
    ) async -> DefaultImageAppApplyResult {
        var completed: [DefaultImageFormat] = []
        var failures: [DefaultImageAppApplyResult.Failure] = []
        var states: [String: AssociationState] = [:]
        let requests = selected.map { ($0, DefaultImageApp.picSee) } + deselected.map { ($0, DefaultImageApp.preview) }
        for (format, target) in requests {
            let before = format.contentTypes.map { handler.defaultApp(for: $0) }
            let changes = zip(format.contentTypes, before).filter { _, current in
                target == .picSee ? current != .picSee : current == .picSee
            }
            guard !changes.isEmpty else {
                states[format.id] = AssociationState(before)
                if target == .picSee { completed.append(format) }
                continue
            }

            var errors: [Error] = []
            // Set specific types before their parent so inheritance cannot hide a change.
            for (type, _) in changes.reversed() {
                do {
                    try await handler.setDefaultApp(for: type, to: target)
                } catch {
                    errors.append(error)
                }
            }
            let after = format.contentTypes.map { handler.defaultApp(for: $0) }
            states[format.id] = AssociationState(after)
            let mismatches = zip(format.contentTypes, after).compactMap { type, actual in
                let expected = target == .picSee || changes.contains(where: { $0.0 == type })
                return expected && actual != target ? type : nil
            }
            if !mismatches.isEmpty && errors.isEmpty {
                errors.append(DefaultImageAppError.unverified(mismatches))
            }
            if errors.isEmpty {
                completed.append(format)
            } else {
                failures.append(.init(format: format, errors: errors))
            }
        }
        return DefaultImageAppApplyResult(completed: completed, failures: failures, states: states)
    }
}

enum AssociationState {
    case none, partial, all

    init(_ apps: [DefaultImageApp]) {
        if apps.allSatisfy({ $0 == .picSee }) { self = .all }
        else if apps.contains(.picSee) { self = .partial }
        else { self = .none }
    }
}

struct DefaultImageAppApplyResult {
    struct Failure {
        let format: DefaultImageFormat
        let errors: [Error]
        var message: String { errors.map(L10n.errorDescription).joined(separator: "\n") }
    }

    let completed: [DefaultImageFormat]
    let failures: [Failure]
    let states: [String: AssociationState]

    var statusMessage: String {
        if failures.isEmpty {
            return L10n.text("默认打开方式设置完成")
        }
        return L10n.text("已完成 %1$@ 种，%2$@ 种失败。", String(describing: completed.count), String(describing: failures.count))
    }

    var failureDetails: String {
        failures.map { "\($0.format.label)：\($0.message)" }.joined(separator: "\n")
    }
}

enum DefaultImageApp {
    case picSee
    case preview
    case other
}

@MainActor
protocol DefaultImageAppHandling {
    func defaultApp(for contentType: String) -> DefaultImageApp
    func setDefaultApp(for contentType: String, to app: DefaultImageApp) async throws
}

enum DefaultImageAppError: LocalizedError {
    case missingBundleIdentifier
    case launchServicesFailed(Int, String)
    case unverified([String])

    var errorDescription: String? {
        switch self {
        case let .unverified(types):
            return L10n.text("系统未确认默认打开方式更改（%1$@）。", types.joined(separator: ", "))
        case .missingBundleIdentifier:
            return L10n.text("无法读取当前应用的 Bundle ID。")
        case let .launchServicesFailed(status, contentType):
            return L10n.text("设置 %1$@ 默认打开方式失败，错误码 %2$@。", String(describing: contentType), String(describing: status))
        }
    }
}

struct LaunchServicesDefaultImageAppHandler: DefaultImageAppHandling {
    private let bundleIdentifier: String
    private static let previewID = "com.apple.Preview"

    init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) throws {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw DefaultImageAppError.missingBundleIdentifier
        }
        self.bundleIdentifier = bundleIdentifier
    }

    func defaultApp(for contentType: String) -> DefaultImageApp {
        guard let type = UTType(contentType),
              let url = NSWorkspace.shared.urlForApplication(toOpen: type),
              let id = Bundle(url: url)?.bundleIdentifier else { return .other }
        if id == bundleIdentifier { return .picSee }
        return id == Self.previewID ? .preview : .other
    }

    func setDefaultApp(for contentType: String, to app: DefaultImageApp) async throws {
        let url: URL?
        switch app {
        case .picSee: url = Bundle.main.bundleURL
        case .preview: url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.previewID)
        case .other: url = nil
        }
        guard let url, let type = UTType(contentType) else {
            throw DefaultImageAppError.unverified([contentType])
        }
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: url, toOpen: type)
        } catch {
            throw DefaultImageAppError.launchServicesFailed((error as NSError).code, contentType)
        }
    }
}
