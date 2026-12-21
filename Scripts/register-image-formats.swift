// Run together with ImageFormatCatalog.swift from build-app.sh, before signing.
import Foundation

let file = URL(fileURLWithPath: CommandLine.arguments[1])
var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
info["CFBundleDocumentTypes"] = [ImageFormatCatalog.documentType]
info["UTImportedTypeDeclarations"] = ImageFormatCatalog.formats.flatMap(\.importedTypes)
try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file, options: .atomic)
