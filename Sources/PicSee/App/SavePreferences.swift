import Foundation

enum SavePreferences {
    static let rememberFormatKey = "PicSee.RememberSaveFormat"
    static let rememberLocationKey = "PicSee.RememberSaveLocation"
    static let formatKey = "PicSee.LastSaveFormat"
    static let directoryKey = "PicSee.LastSaveDirectory"

    static func remembersFormat(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: rememberFormatKey) as? Bool ?? true
    }

    static func remembersLocation(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: rememberLocationKey) as? Bool ?? true
    }

    static func initialFormat(in defaults: UserDefaults = .standard) -> ImageExportFormat {
        if remembersFormat(in: defaults), defaults.string(forKey: formatKey) == "png" { return .png }
        return .jpeg(quality: 0.9)
    }

    static func initialDirectory(sourceURL: URL?, in defaults: UserDefaults = .standard) -> URL? {
        let files = FileManager.default
        if remembersLocation(in: defaults), let directory = defaults.url(forKey: directoryKey),
           directory.isFileURL, (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           files.isWritableFile(atPath: directory.path) {
            return directory
        }
        if let sourceURL, sourceURL.isFileURL { return sourceURL.deletingLastPathComponent() }
        return files.urls(for: .desktopDirectory, in: .userDomainMask).first
    }

    // Screenshot exports have a fixed format, so only update their destination.
    static func recordSave(to url: URL, format: ImageExportFormat? = nil, in defaults: UserDefaults = .standard) {
        if remembersLocation(in: defaults) {
            defaults.set(url.deletingLastPathComponent(), forKey: directoryKey)
        }
        if let format, remembersFormat(in: defaults) {
            defaults.set(format.pathExtension, forKey: formatKey)
        }
        if defaults === UserDefaults.standard { defaults.synchronize() }
    }
}
