import XCTest

final class MinimumSystemVersionTests: XCTestCase {
    func testSwiftPackageDeclaresMacOS14Minimum() throws {
        let package = try repositoryFile("Package.swift")
        XCTAssertTrue(package.contains(".macOS(.v14)"))
    }

    func testBuildScriptDeclaresMacOS14Minimum() throws {
        let script = try repositoryFile("Scripts/build-app.sh")
        XCTAssertTrue(script.contains("<key>LSMinimumSystemVersion</key>\n    <string>14.0</string>"))
    }

    func testBuildScriptHidesDockIcon() throws {
        let script = try repositoryFile("Scripts/build-app.sh")
        XCTAssertTrue(script.contains("<key>LSUIElement</key>\n    <true/>"))
    }

    func testBuildScriptDeclaresChineseLocalizationForSystemPanels() throws {
        let script = try repositoryFile("Scripts/build-app.sh")
        let localizedInfoPlist = try repositoryFile("Resources/zh-Hans.lproj/InfoPlist.strings")

        XCTAssertTrue(script.contains("<key>CFBundleDevelopmentRegion</key>\n    <string>zh-Hans</string>"))
        XCTAssertTrue(script.contains("<key>CFBundleLocalizations</key>"))
        XCTAssertTrue(script.contains("<string>zh-Hans</string>"))
        XCTAssertTrue(script.contains("Resources/*.lproj"))
        XCTAssertTrue(localizedInfoPlist.contains("\"CFBundleDisplayName\" = \"PicSee\";"))
    }

    func testBuildScriptSupportsDeveloperIDSigningIdentityFromEnvironment() throws {
        let script = try repositoryFile("Scripts/build-app.sh")

        XCTAssertTrue(script.contains("CODESIGN_IDENTITY=\"${PICSEE_CODESIGN_IDENTITY:--}\""))
        XCTAssertTrue(script.contains("codesign --force --deep --sign \"$CODESIGN_IDENTITY\""))
        XCTAssertTrue(script.contains("CODESIGN_TIMESTAMP_ARGS=(--timestamp)"))
    }

    func testBuildScriptDeclaresFinderAutomationUsageForOrderFallback() throws {
        let script = try repositoryFile("Scripts/build-app.sh")

        XCTAssertTrue(script.contains("<key>NSAppleEventsUsageDescription</key>"))
        XCTAssertTrue(script.contains("读取 Finder 当前窗口的图片顺序"))
    }

    func testBuildScriptSignsWithFinderAutomationEntitlement() throws {
        let script = try repositoryFile("Scripts/build-app.sh")
        let entitlements = try repositoryFile("Resources/PicSee.entitlements")

        XCTAssertTrue(script.contains("--entitlements \"$ENTITLEMENTS_FILE\""))
        XCTAssertTrue(entitlements.contains("<key>com.apple.security.automation.apple-events</key>"))
    }

    func testAppDoesNotRequestAccessibilityPermission() throws {
        let delegate = try repositoryFile("Sources/PicSee/App/AppDelegate.swift")
        let settingsWindow = try repositoryFile(
            "Sources/PicSee/App/DefaultImageAppSettingsViewController.swift"
        )
        let finderProvider = try repositoryFile(
            "Sources/PicSee/Navigation/FinderFolderOrderProvider.swift"
        )

        let combined = delegate + settingsWindow + finderProvider
        XCTAssertFalse(combined.contains("AXIsProcessTrusted"))
        XCTAssertFalse(combined.contains("Privacy_Accessibility"))
        XCTAssertFalse(combined.contains("AccessibilityPermission"))
    }

    func testReleaseWorkflowImportsCertificateAndNotarizesDmg() throws {
        let workflow = try repositoryFile(".github/workflows/release.yml")

        XCTAssertTrue(workflow.contains("MACOS_CERTIFICATE_BASE64"))
        XCTAssertTrue(workflow.contains("PICSEE_CODESIGN_IDENTITY"))
        XCTAssertTrue(workflow.contains("xcrun notarytool submit"))
        XCTAssertTrue(workflow.contains("::error::$name secret is empty"))
        XCTAssertTrue(workflow.contains("--output-format json"))
        XCTAssertTrue(workflow.contains("xcrun stapler staple"))
        XCTAssertTrue(workflow.contains("--context context:primary-signature"))
    }

    func testDmgBuildSignsDmgWhenDeveloperIDIdentityIsProvided() throws {
        let script = try repositoryFile("Scripts/build-dmg.sh")

        XCTAssertTrue(script.contains("CODESIGN_IDENTITY=\"${PICSEE_CODESIGN_IDENTITY:--}\""))
        XCTAssertTrue(script.contains("codesign --force --sign \"$CODESIGN_IDENTITY\" --timestamp \"$DMG_PATH\""))
        XCTAssertTrue(script.contains("if [ \"$CODESIGN_IDENTITY\" != \"-\" ]; then"))
    }

    func testBuildScriptRegistersImageTypesWithoutPDF() throws {
        let script = try repositoryFile("Scripts/build-app.sh")
        let catalog = "Sources/PicSee/App/ImageFormatCatalog.swift"
        let generator = "Scripts/register-image-formats.swift"
        XCTAssertTrue(script.contains("cat \(catalog) \(generator) | swift -"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plist = folder.appendingPathComponent("Info.plist")
        let source = folder.appendingPathComponent("main.swift")
        try (repositoryFile(catalog) + repositoryFile(generator)).write(to: source, atomically: true, encoding: .utf8)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "1"], format: .xml, options: 0).write(to: plist)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = [source.path, plist.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleVersion"] as? String, "1")
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let types = try XCTUnwrap(documents.first?["LSItemContentTypes"] as? [String])
        let extensions = try XCTUnwrap(documents.first?["CFBundleTypeExtensions"] as? [String])
        XCTAssertTrue(types.contains("public.camera-raw-image"))
        XCTAssertTrue(types.contains("public.heif"))
        XCTAssertTrue(types.contains("public.pbm"))
        XCTAssertFalse(types.contains("com.adobe.pdf"))
        XCTAssertFalse(extensions.contains("pdf"))
        for suffix in ["dng", "cr3", "nef", "arw", "raf", "rw2", "avif", "svg", "ico", "icns",
                       "jp2", "psd", "psb", "tga", "dds", "exr", "hdr", "jxl", "heif", "hif",
                       "jfif", "jpe", "apng", "dib", "j2c", "crw", "srw", "pbm", "pgm", "ppm", "pfm"] {
            XCTAssertTrue(extensions.contains(suffix), "Missing \(suffix)")
        }
        let imports = try XCTUnwrap(info["UTImportedTypeDeclarations"] as? [[String: Any]])
        for suffix in ["jfif", "apng"] {
            XCTAssertTrue(types.contains("local.picsee.\(suffix)"))
            XCTAssertTrue(imports.contains { $0["UTTypeIdentifier"] as? String == "local.picsee.\(suffix)" })
        }
    }

    func testResourceBundleLookupUsesPackagedAppBundleBeforeSwiftPMBundleModule() throws {
        let source = try repositoryFile("Sources/PicSee/Viewer/ImageViewerView.swift")

        let packagedBundleIndex = try XCTUnwrap(
            source.range(of: "Bundle.main.resourceURL?")?.lowerBound
        )
        let earlyReturnIndex = try XCTUnwrap(
            source.range(of: "if !bundles.isEmpty { return bundles }")?.lowerBound
        )
        let bundleModuleIndex = try XCTUnwrap(
            source.range(of: "bundles.append(.module)")?.lowerBound
        )

        XCTAssertLessThan(packagedBundleIndex, earlyReturnIndex)
        XCTAssertLessThan(earlyReturnIndex, bundleModuleIndex)
    }

    func testReadmeDeclaresMacOS14Minimum() throws {
        let readme = try repositoryFile("README.md")
        XCTAssertTrue(readme.contains("macOS 14 及以上"))
    }

    private func repositoryFile(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
