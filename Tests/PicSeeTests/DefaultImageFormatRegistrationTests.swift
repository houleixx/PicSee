import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PicSee

struct DefaultImageFormatRegistrationTests {
    @Test func ddsUsesTheSystemsRegisteredContentType() throws {
        let format = try #require(DefaultImageAppSettings.formats.first { $0.label == "DDS" })
        let systemType = try #require(UTType(filenameExtension: "dds"))

        #expect(format.contentType == systemType.identifier)
        #expect(UTType(format.contentType) != nil)
    }

    @Test func registrationSettingsAndNavigationUseTheSameFormats() throws {
        let document = ImageFormatCatalog.documentType
        let types = try #require(document["LSItemContentTypes"] as? [String])
        let suffixes = try #require(document["CFBundleTypeExtensions"] as? [String])
        let settings = DefaultImageAppSettings.formats
        #expect(document["LSHandlerRank"] as? String == "Alternate")
        #expect(Set(suffixes).count == suffixes.count)
        #expect(Set(suffixes) == FolderImageNavigator.supportedExtensions)
        #expect(settings.flatMap { $0.extensions.components(separatedBy: ", ") } == suffixes)
        #expect(settings.allSatisfy { types.contains($0.contentType) })
        #expect(settings.map(\.id).count == Set(settings.map(\.id)).count)
        for format in ImageFormatCatalog.formats {
            for declaration in format.importedTypes {
                let id = try #require(declaration["UTTypeIdentifier"] as? String)
                #expect(types.contains(id))
                #expect(declaration["UTTypeConformsTo"] as? [String] == [format.contentType])
            }
        }
    }
}
