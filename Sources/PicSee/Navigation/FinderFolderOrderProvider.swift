import AppKit
import CoreServices
import Foundation
import OSLog

protocol FinderFolderOrderProviding: Sendable {
    var isOrderingAvailableImmediately: Bool { get }
    func orderedURLs(for folderURL: URL) async -> [URL]?
    func ordering(for folderURL: URL) async -> FolderOrderingResult
}

extension FinderFolderOrderProviding {
    var isOrderingAvailableImmediately: Bool { false }
    func ordering(for folderURL: URL) async -> FolderOrderingResult {
        let urls = await orderedURLs(for: folderURL)
        return FolderOrderingResult(urls: urls, status: urls == nil ? FolderOrderingResult.unavailable.status : L10n.text("跟随 Finder"))
    }
}

struct FilenameFolderOrderProvider: FinderFolderOrderProviding {
    var isOrderingAvailableImmediately: Bool { true }

    func orderedURLs(for folderURL: URL) async -> [URL]? {
        nil
    }
}

private enum FinderOrderInstruction: Equatable {
    case icons(ImageSortOrder?)
    case gallery
    case storedList
    case exact([URL])
    case positions([PositionedURL])
    case rule(ImageSortOrder)
    case column
    case savedList(ascending: Bool)
}

struct FinderFolderOrderProvider: FinderFolderOrderProviding {
    typealias ScriptRunner = @Sendable (String) -> String?
    typealias DirectoryReader = @Sendable (URL) -> [URL]?
    typealias PermissionRequester = @Sendable () async -> Bool

    private let scriptRunner: ScriptRunner
    // One Finder event fetches every entry, including non-media files.
    // Keep live coordinates for small folders and bound IPC for larger ones.
    static let liveIconLimit = 512
    private let directoryReader: @Sendable (URL) -> FolderImageNavigator.DirectorySnapshot?
    private let permissionRequester: PermissionRequester
    private let settingsReader: @Sendable (URL) -> FinderStoredViewSettings
    private static let logger = Logger(subsystem: "local.picsee.viewer", category: "FinderOrder")

    var isOrderingAvailableImmediately: Bool { false }

    init(
        _ scriptRunner: ScriptRunner? = nil,
        directoryReader: DirectoryReader? = nil,
        permissionRequester: PermissionRequester? = nil,
        settingsReader: @escaping @Sendable (URL) -> FinderStoredViewSettings = { FinderStoredViewSettings(folder: $0) },
        onAuthorizationPromptWillBegin: @escaping @MainActor @Sendable () -> Void = {},
        onAuthorizationPromptFinished: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.scriptRunner = scriptRunner ?? Self.execute
        self.directoryReader = { folder in
            if let directoryReader {
                return directoryReader(folder).map { .init(urls: $0, itemCount: $0.count) }
            }
            return try? FolderImageNavigator.scan(folder)
        }
        self.settingsReader = settingsReader
        self.permissionRequester = permissionRequester ?? {
            await Self.requestPermission(
                onPromptWillBegin: onAuthorizationPromptWillBegin,
                onPromptFinished: onAuthorizationPromptFinished
            )
        }
    }

    func orderedURLs(for folderURL: URL) async -> [URL]? {
        await ordering(for: folderURL).urls
    }

    func ordering(for folderURL: URL) async -> FolderOrderingResult {
        guard !Task.isCancelled, await permissionRequester(), !Task.isCancelled else {
            return .unavailable
        }
        // AppleScript/file metadata are blocking. A dedicated serial queue also
        // prevents simultaneous viewer windows from issuing competing scripts.
        return await withCheckedContinuation { continuation in
            Self.readQueue.async {
                continuation.resume(returning: self.readOrdering(for: folderURL))
            }
        }
    }

    private static let readQueue = DispatchQueue(label: "PicSee.FinderOrder", qos: .userInitiated)

    private func readOrdering(for folderURL: URL) -> FolderOrderingResult {
        guard let output = scriptRunner(Self.scriptSource(folderURL: folderURL)),
              let instruction = Self.parseInstruction(output) else {
            Self.logger.notice("Finder sorting rule unavailable")
            return .unavailable
        }
        guard let directory = directoryReader(folderURL) else { return .unavailable }
        var result = order(instruction, in: folderURL, directory: directory)
        result.navigationSnapshot = result.urls ?? FolderImageNavigator.filenameOrder(directory.urls)
        return result
    }

    private func order(_ instruction: FinderOrderInstruction, in folderURL: URL,
                       directory: FolderImageNavigator.DirectorySnapshot) -> FolderOrderingResult {
        let directoryURLs = directory.urls
        guard !directoryURLs.isEmpty else { return .unavailable }
        let urls: [URL]?
        let status: String
        let settings = settingsReader(folderURL)
        var instruction = instruction
        var liveIconRule: ImageSortOrder?
        if case .icons(let rule) = instruction {
            liveIconRule = rule
            if !settings.hasGrouping, directory.itemCount <= Self.liveIconLimit,
               let output = scriptRunner(Self.scriptSource(folderURL: folderURL, readPositions: true)),
               case let .positions(positions) = Self.parseInstruction(output) {
                instruction = .positions(positions)
            }
        }
        switch instruction {
        case .icons, .positions:
            // Finder may return partial or placeholder coordinates during layout.
            // Only a complete live order should supersede the saved arrangement.
            if case .positions(let positioned) = instruction, !settings.hasGrouping,
               let live = Self.liveIconOrder(positioned, folderURL: folderURL, directoryURLs: directoryURLs) {
                urls = live
                status = L10n.text("按 Finder 图标位置")
            } else if let rule = settings.iconOrder {
                urls = settings.sorted(directoryURLs, by: rule)
                status = L10n.text("按 Finder 保存的排列：") + rule.title
            } else if let rule = liveIconRule {
                urls = settings.sorted(directoryURLs, by: rule)
                status = L10n.text("跟随 Finder：") + rule.title
            } else {
                guard !settings.hasGrouping else { return .unavailable }
                let icons = directoryURLs.compactMap { url -> PositionedURL? in
                    guard let point = settings.iconPosition(for: url.lastPathComponent) else { return nil }
                    return PositionedURL(url: url, x: point.x, y: point.y)
                }
                guard icons.count == directoryURLs.count else { return .unavailable }
                urls = Self.iconOrder(icons)
                status = L10n.text("按 Finder 图标位置")
            }
        case .rule(let liveRule):
            guard settings.supportsGrouping else {
                return FolderOrderingResult(urls: nil, status: L10n.text("暂不支持此分组组合，当前按名称升序"))
            }
            let saved = liveRule.field == .name ? settings.savedAddedDateOrder : nil
            let rule = saved ?? liveRule
            urls = settings.sorted(directoryURLs, by: rule)
            status = (saved == nil ? L10n.text("跟随 Finder：") : L10n.text("按 Finder 保存的排列：")) + rule.title
        case .storedList:
            guard let rule = settings.savedListOrder else { return .unavailable }
            urls = settings.sorted(directoryURLs, by: rule)
            status = L10n.text("按 Finder 保存的排列：") + rule.title
        case .savedList(let ascending):
            guard let rule = settings.listOrder(ascending: ascending) else { return .unavailable }
            urls = settings.sorted(directoryURLs, by: rule)
            status = L10n.text("按 Finder 保存的排列：") + rule.title
        case .gallery:
            guard let rule = settings.galleryOrder else { return .unavailable }
            urls = rule.sorted(directoryURLs)
            status = L10n.text("按 Finder 保存的排列：") + rule.title
        case .column:
            guard let rule = settings.columnOrder else { return .unavailable }
            urls = settings.sorted(directoryURLs, by: rule)
            status = L10n.text("按 Finder 保存的排列：") + rule.title
        case .exact(let ordered):
            guard !settings.hasGrouping || settings.mediaGroup != nil else { return .unavailable }
            let normalize = Self.folderMapper(folderURL)
            guard let valid = Self.validatedImageOrder(ordered.map(normalize), directoryURLs: directoryURLs)
            else { return .unavailable }
            if let group = settings.mediaGroup { urls = group.partition(valid) }
            else { urls = valid }
            status = L10n.text("跟随 Finder")
        }
        return urls.map { FolderOrderingResult(urls: $0, status: status) } ?? .unavailable
    }

    private static func liveIconOrder(_ positioned: [PositionedURL], folderURL: URL,
                                      directoryURLs: [URL]) -> [URL]? {
        // Unrelated files must not anchor a row or invalidate the media layout.
        let media = Set(directoryURLs.map { $0.standardizedFileURL })
        let normalize = Self.folderMapper(folderURL)
        let visible = positioned.compactMap { icon -> PositionedURL? in
            let url = normalize(icon.url)
            return media.contains(url) ? PositionedURL(url: url, x: icon.x, y: icon.y) : nil
        }
        guard let ordered = iconOrder(visible) else { return nil }
        return validatedImageOrder(ordered, directoryURLs: directoryURLs)
    }

    static func parseOutput(_ output: String) -> [URL]? {
        guard let instruction = parseInstruction(output) else { return nil }
        switch instruction {
        case .rule, .column, .savedList, .storedList, .icons, .gallery: return nil
        case let .exact(urls):
            return urls
        case let .positions(positionedURLs):
            return iconOrder(positionedURLs)
        }
    }

    private static func iconOrder(_ icons: [PositionedURL]) -> [URL]? {
        guard !icons.isEmpty, !icons.contains(where: { $0.x == -1 && $0.y == -1 }) else { return nil }
        let sorted = icons.sorted { $0.y < $1.y }
        var result: [URL] = []
        var start = 0
        while start < sorted.count {
            // Anchor each row at its topmost icon. Pairwise tolerance in a sort
            // comparator would be non-transitive and could merge successive rows.
            var end = start + 1
            while end < sorted.count, sorted[end].y - sorted[start].y <= 6 { end += 1 }
            let row = sorted[start..<end].sorted {
                if $0.x != $1.x { return $0.x < $1.x }
                if $0.y != $1.y { return $0.y < $1.y }
                return nameComesBefore($0.url, $1.url)
            }
            // Automatically arranged icons cannot overlap. Finder may return
            // identical placeholder coordinates until a window has laid out.
            if zip(row, row.dropFirst()).contains(where: { $0.x == $1.x && $0.y == $1.y }) { return nil }
            result.append(contentsOf: row.map(\.url))
            start = end
        }
        return result
    }

    // Foundation can shorten /private/tmp to /tmp while Finder reports the
    // physical path. Resolve only the requested folder on the worker queue.
    private static func physicalFolder(_ folder: URL) -> URL? {
        guard let path = realpath(folder.path, nil) else { return nil }
        defer { free(path) }
        return URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
    }

    private static func folderMapper(_ folder: URL) -> (URL) -> URL {
        let requested = folder.standardizedFileURL
        guard let physical = physicalFolder(folder)?.standardizedFileURL, physical != requested else { return { $0 } }
        return { url in
            guard url.deletingLastPathComponent() == physical else { return url }
            return requested.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        }
    }

    static func scriptSource(folderURL: URL, readPositions: Bool = false) -> String {
        let folder = folderURL.standardizedFileURL
        let folderLiteral = appleScriptLiteral(folder.absoluteString)
        let iconQuery = readPositions ? "return my encodePositions(target of finderWindow)" : """
        try
            set arrangementRule to arrangement of icon view options of finderWindow
            if arrangementRule is arranged by size then return "ICON" & tab & "size"
            if arrangementRule is arranged by modification date then return "ICON" & tab & "modificationDate"
            if arrangementRule is arranged by creation date then return "ICON" & tab & "creationDate"
            if arrangementRule is arranged by kind then return "ICON" & tab & "kind"
        end try
        return "ICON"
        """
        let physicalLiteral = appleScriptLiteral((physicalFolder(folder) ?? folder).absoluteString)
        return """
        on reversedItems(itemsToReverse)
            set reversedResult to {}
            repeat with itemIndex from (count itemsToReverse) to 1 by -1
                set end of reversedResult to item itemIndex of itemsToReverse
            end repeat
            return reversedResult
        end reversedItems

        on encodeOrdered(folderItems)
            set outputText to "ORDERED"
            tell application "Finder"
                repeat with folderItem in folderItems
                    set outputText to outputText & linefeed & (URL of folderItem)
                end repeat
            end tell
            return outputText
        end encodeOrdered

        on encodePositions(folderTarget)
            tell application "Finder"
                set itemURLs to URL of every item of folderTarget
                set itemPositions to position of every item of folderTarget
                if (count itemURLs) is not (count itemPositions) then return ""
                if itemURLs is not equal to (URL of every item of folderTarget) then return ""
            end tell
            set rows to {"POSITION"}
            repeat with i from 1 to count itemURLs
                set xy to item i of itemPositions
                if class of xy is list and (count xy) is 2 then
                    set end of rows to (item i of itemURLs) & tab & (item 1 of xy as text) & tab & (item 2 of xy as text)
                end if
            end repeat
            set previousDelimiters to AppleScript's text item delimiters
            set AppleScript's text item delimiters to linefeed
            set outputText to rows as text
            set AppleScript's text item delimiters to previousDelimiters
            return outputText
        end encodePositions

        set requestedFolderURL to "\(folderLiteral)"
        set physicalFolderURL to "\(physicalLiteral)"
        with timeout of 3 seconds
            tell application "Finder"
                set finderWindowCount to count of Finder windows
                set finderWindow to missing value
                repeat with finderWindowIndex from 1 to finderWindowCount
                    try
                        set candidateWindow to Finder window finderWindowIndex
                        set candidateURL to URL of target of candidateWindow
                        considering case
                            if candidateURL does not end with "/" then set candidateURL to candidateURL & "/"
                            set matchesFolder to candidateURL is requestedFolderURL or candidateURL is physicalFolderURL
                        end considering
                        if matchesFolder then
                            if finderWindow is missing value then set finderWindow to candidateWindow
                            if not (collapsed of candidateWindow) then
                                set finderWindow to candidateWindow
                                exit repeat
                            end if
                        end if
                    end try
                end repeat
                if finderWindow is missing value then return "NO_MATCHING_WINDOW"
                try
                    set viewMode to current view of finderWindow
                    if viewMode is list view then
                        try
                            set activeColumn to sort column of list view options of finderWindow
                            set activeColumnName to name of activeColumn
                            set directionName to "ASC"
                            if (sort direction of activeColumn) is reversed then set directionName to "DESC"
                        on error
                            return "STORED_LIST"
                        end try
                        if activeColumnName is name column then
                            return "RULE" & tab & "name" & tab & directionName
                        else if activeColumnName is modification date column then
                            return "RULE" & tab & "modificationDate" & tab & directionName
                        else if activeColumnName is creation date column then
                            return "RULE" & tab & "creationDate" & tab & directionName
                        else if activeColumnName is size column then
                            return "RULE" & tab & "size" & tab & directionName
                        else if activeColumnName is kind column then
                            return "RULE" & tab & "kind" & tab & directionName
                        else if activeColumnName is label column then
                            set orderedItems to sort (every item of target of finderWindow) by label index
                        else if activeColumnName is version column then
                            set orderedItems to sort (every item of target of finderWindow) by version
                        else if activeColumnName is comment column then
                            set orderedItems to sort (every item of target of finderWindow) by comment
                        else
                            return "LIST_SAVED" & tab & directionName
                        end if
                        if (sort direction of activeColumn) is reversed then
                            set orderedItems to my reversedItems(orderedItems)
                        end if
                        return my encodeOrdered(orderedItems)
                    else if viewMode is icon view then
                        \(iconQuery)
                    else if viewMode is column view then
                        return "COLUMN"
                    else if viewMode is group view then
                        return "GALLERY"
                    else
                        return ""
                    end if
                on error errorMessage number errorNumber
                    return "SCRIPT_ERROR" & tab & errorNumber & tab & errorMessage
                end try
            end tell
        end timeout
        """
    }

    private static func parseInstruction(_ output: String) -> FinderOrderInstruction? {
        let lines = output.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard let firstLine = lines.first else { return nil }
        let header = firstLine.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let mode = header.first else { return nil }

        switch mode {
        case "RULE":
            guard header.count == 3, let field = ImageSortOrder.Field(rawValue: header[1]),
                  ["ASC", "DESC"].contains(header[2]) else { return nil }
            return .rule(ImageSortOrder(field: field, ascending: header[2] == "ASC"))
        case "LIST_SAVED":
            guard header.count == 2, ["ASC", "DESC"].contains(header[1]) else { return nil }
            return .savedList(ascending: header[1] == "ASC")
        case "STORED_LIST": return .storedList
        case "ICON":
            if header.count == 1 { return .icons(nil) }
            guard header.count == 2, let field = ImageSortOrder.Field(rawValue: header[1]) else { return nil }
            return .icons(ImageSortOrder(field: field, ascending: !field.isDate && field != .size))
        case "COLUMN": return .column
        case "GALLERY": return .gallery
        case "ORDERED":
            let urls = lines.dropFirst().compactMap(fileURL)
            guard urls.count == lines.count - 1, !urls.isEmpty else { return nil }
            return .exact(urls)
        case "POSITION":
            let positionedURLs = lines.dropFirst().compactMap { line -> PositionedURL? in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard
                    fields.count == 3,
                    let url = fileURL(String(fields[0])),
                    let x = Double(fields[1]), x.isFinite,
                    let y = Double(fields[2]), y.isFinite
                else {
                    return nil
                }
                return PositionedURL(url: url, x: x, y: y)
            }
            guard positionedURLs.count == lines.count - 1, !positionedURLs.isEmpty else { return nil }
            return .positions(positionedURLs)
        default:
            return nil
        }
    }

    private static func validatedImageOrder(
        _ urls: [URL],
        directoryURLs: [URL]
    ) -> [URL]? {
        let expected = Set(directoryURLs.map { $0.standardizedFileURL })
        var seen: Set<URL> = []
        var images: [URL] = []
        for url in urls {
            let standardizedURL = url.standardizedFileURL
            guard expected.contains(standardizedURL) else { continue }
            guard seen.insert(standardizedURL).inserted else {
                return nil
            }
            images.append(standardizedURL)
        }
        guard images.count == expected.count, Set(images) == expected else { return nil }
        return images
    }

    private static func nameComesBefore(_ lhs: URL, _ rhs: URL) -> Bool {
        let comparison = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.absoluteString < rhs.absoluteString
    }

    typealias AuthorizationCheck = @Sendable (_ askUser: Bool) async -> OSStatus

    static func requestPermission(
        check: AuthorizationCheck = checkPermission,
        onPromptWillBegin: @MainActor @Sendable () -> Void = {},
        onPromptFinished: @MainActor @Sendable () -> Void = {}
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let status = await check(false)
        guard !Task.isCancelled else { return false }
        guard status == errAEEventWouldRequireUserConsent else { return status == noErr }

        await onPromptWillBegin()
        guard !Task.isCancelled else { return false }
        let response = await check(true)
        guard !Task.isCancelled else { return false }
        // A preflight with no decision was followed by an interactive response.
        // Return focus for both Allow and Don't Allow, never for ordinary checks.
        if response == noErr || response == errAEEventNotPermitted {
            await onPromptFinished()
        }
        return response == noErr
    }

    private static func checkPermission(askUser: Bool) async -> OSStatus {
        // This synchronous system API can wait indefinitely for user consent.
        // Keep it off both the main thread and Swift's cooperative executor.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                logger.notice("Checking Finder automation authorization: askUser=\(askUser)")
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
                let status = AEDeterminePermissionToAutomateTarget(
                    target.aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), askUser
                )
                logger.notice("Finder automation authorization completed: status=\(status)")
                continuation.resume(returning: status)
            }
        }
    }

    private static func execute(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            logger.error("Finder order script failed: code=\(code)")
            return nil
        }
        return result.stringValue
    }

    private static func fileURL(_ string: String) -> URL? {
        guard let url = URL(string: string), url.isFileURL else { return nil }
        return url.standardizedFileURL
    }

    private static func appleScriptLiteral(_ string: String) -> String {
        string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private struct PositionedURL: Equatable {
    let url: URL
    let x: Double
    let y: Double
}
