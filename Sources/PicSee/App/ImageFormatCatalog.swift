// Shared with Scripts/build-app.sh. Keep this list independent of Launch Services
// so browsing a folder never has to resolve default applications.
struct ImageFormatCatalog: Sendable {
    let label: String
    let contentType: String
    let suffixes: [String]
    let importedSuffixes: [String]

    private init(_ label: String, _ contentType: String, _ suffixes: [String], importing: [String] = []) {
        self.label = label
        self.contentType = contentType
        self.suffixes = suffixes + importing
        self.importedSuffixes = importing
    }

    static let netpbm = Self("Netpbm", "public.pbm", ["pbm", "pgm", "ppm", "pfm"])

    static let formats: [Self] = [
        .init("JPEG", "public.jpeg", ["jpg", "jpeg", "jpe"], importing: ["jfif"]),
        .init("PNG", "public.png", ["png"], importing: ["apng"]),
        .init("GIF", "com.compuserve.gif", ["gif"]),
        .init("HEIC", "public.heic", ["heic"]),
        .init("HEIF", "public.heif", ["heif", "hif"]),
        .init("TIFF", "public.tiff", ["tif", "tiff"]),
        .init("BMP", "com.microsoft.bmp", ["bmp", "dib"]),
        .init("WebP", "org.webmproject.webp", ["webp"]),
        .init("RAW", "public.camera-raw-image", [
            "dng", "cr2", "cr3", "raw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2",
            "rwl", "pef", "3fr", "fff", "iiq", "mos", "mrw", "x3f", "erf", "kdc", "dcr", "crw", "srw"
        ]),
        .init("AVIF", "public.avif", ["avif"]),
        .init("SVG", "public.svg-image", ["svg"]),
        .init("ICO", "com.microsoft.ico", ["ico"]),
        .init("ICNS", "com.apple.icns", ["icns"]),
        .init("JPEG 2000", "public.jpeg-2000", ["jp2", "j2k", "jpf", "jpx", "j2c"]),
        .init("Photoshop", "com.adobe.photoshop-image", ["psd", "psb"]),
        .init("TGA", "com.truevision.tga-image", ["tga"]),
        .init("DDS", "com.microsoft.dds", ["dds"]),
        .init("OpenEXR", "com.ilm.openexr-image", ["exr"]),
        .init("Radiance HDR", "public.radiance", ["hdr"]),
        .init("JPEG XL", "public.jpeg-xl", ["jxl"]),
        netpbm,
        .init("AI", "com.adobe.illustrator.ai-image", ["ai"]),
    ]

    // Some macOS versions only assign dynamic types to these extensions.
    // Declare them as subtypes so existing JPEG/PNG viewers remain eligible.
    var importedTypes: [[String: Any]] {
        importedSuffixes.map { suffix in
            ["UTTypeIdentifier": "local.picsee.\(suffix)",
             "UTTypeConformsTo": [contentType],
             "UTTypeTagSpecification": ["public.filename-extension": [suffix]]]
        }
    }

    static var documentType: [String: Any] {
        let identifiers = formats.map(\.contentType) + formats.flatMap(\.importedTypes).compactMap { $0["UTTypeIdentifier"] as? String }
        return ["CFBundleTypeName": "Image", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["public.image"] + identifiers,
                "CFBundleTypeExtensions": formats.flatMap(\.suffixes)]
    }
}
