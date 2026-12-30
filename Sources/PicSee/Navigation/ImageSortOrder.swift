import Foundation

struct ImageSortOrder: Equatable, Sendable {
    enum Field: String, Sendable {
        case name, creationDate, modificationDate, addedDate, size, kind, tags

        var title: String {
            switch self {
            case .name: L10n.text("名称")
            case .creationDate: L10n.text("创建日期")
            case .modificationDate: L10n.text("修改日期")
            case .addedDate: L10n.text("添加日期")
            case .size: L10n.text("文件大小")
            case .kind: L10n.text("种类")
            case .tags: L10n.text("标签")
            }
        }

        var isDate: Bool { [.creationDate, .modificationDate, .addedDate].contains(self) }
    }

    var field: Field
    var ascending: Bool
    var title: String { L10n.text("%1$@%2$@", String(describing: field.title), String(describing: ascending ? L10n.text("升序") : L10n.text("降序"))) }
    static let filename = Self(field: .name, ascending: true)

    // Finder orders date sections newest first, independently of the column
    // direction inside each section. Keep the simple path for matching dates.
    func sorted(_ urls: [URL], groupedBy group: Field?, now: Date = Date(),
                calendar: Calendar = .current) -> [URL]? {
        guard let group, !(group == field && !ascending) else { return sorted(urls) }
        let key: URLResourceKey
        let dateValue: KeyPath<URLResourceValues, Date?>
        switch group {
        case .creationDate: (key, dateValue) = (.creationDateKey, \.creationDate)
        case .modificationDate: (key, dateValue) = (.contentModificationDateKey, \.contentModificationDate)
        case .addedDate: (key, dateValue) = (.addedToDirectoryDateKey, \.addedToDirectoryDate)
        default: return nil
        }
        // Finder's sections are consecutive: today, yesterday, the preceding
        // seven days, then the preceding thirty. Use local days across DST.
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let week = calendar.date(byAdding: .day, value: -7, to: yesterday),
              let month = calendar.date(byAdding: .day, value: -30, to: week) else { return nil }
        let boundaries = [today, yesterday, week, month]
        var sections: [Date: [URL]] = [:]
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [key]),
                  let date = values[keyPath: dateValue] else { return nil }
            let unit: Calendar.Component = calendar.isDate(date, equalTo: today, toGranularity: .year) ? .month : .year
            guard let section = boundaries.first(where: { date >= $0 }) ??
                    calendar.dateInterval(of: unit, for: date)?.start else { return nil }
            sections[section, default: []].append(url)
        }
        var result: [URL] = []
        for section in sections.keys.sorted(by: >) {
            guard let entries = sections[section], let items = sorted(entries) else { return nil }
            result.append(contentsOf: items)
        }
        return result
    }

    // Materialize metadata once, rather than performing file I/O inside the comparator.
    func sorted(_ urls: [URL]) -> [URL]? {
        let keys: Set<URLResourceKey>
        switch field {
        case .name: keys = []
        case .creationDate: keys = [.creationDateKey]
        case .modificationDate: keys = [.contentModificationDateKey]
        case .addedDate: keys = [.addedToDirectoryDateKey]
        case .size: keys = [.fileSizeKey]
        case .tags:
            guard let names = Self.filename.sorted(urls) else { return nil }
            return FinderMediaGrouping.tags.partition(names, ascendingTags: ascending)
        case .kind: keys = [.localizedTypeDescriptionKey]
        }
        var entries: [(url: URL, number: Double, text: String)] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            let number: Double?
            var text = url.lastPathComponent
            switch field {
            case .tags: return nil // Handled before reading metadata.
            case .name: number = 0
            case .creationDate: number = values.creationDate?.timeIntervalSince1970
            case .modificationDate: number = values.contentModificationDate?.timeIntervalSince1970
            case .addedDate: number = values.addedToDirectoryDate?.timeIntervalSince1970
            case .size: number = values.fileSize.map(Double.init)
            case .kind:
                guard let kind = values.localizedTypeDescription else { return nil }
                text = kind
                number = 0
            }
            // Missing metadata must not masquerade as a correct Finder ordering.
            guard let number else { return nil }
            entries.append((url, number, text))
        }
        return entries.sorted { lhs, rhs in
            let comparison: ComparisonResult
            if field == .name || field == .kind {
                comparison = lhs.text.localizedStandardCompare(rhs.text)
            } else {
                comparison = lhs.number == rhs.number ? .orderedSame : (lhs.number < rhs.number ? .orderedAscending : .orderedDescending)
            }
            if comparison != .orderedSame {
                return comparison == (ascending ? .orderedAscending : .orderedDescending)
            }
            let tie = lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent)
            if tie != .orderedSame { return tie == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }.map(\.url)
    }
}

struct FolderOrderingResult: Sendable {
    let urls: [URL]?
    let status: String
    // Only a provider that has scanned the directory can supply a complete
    // navigation snapshot. A fallback order must not masquerade as Finder data.
    var navigationSnapshot: [URL]? = nil
    static var unavailable: Self { Self(urls: nil, status: L10n.text("未能读取 Finder 顺序，当前按名称升序")) }
}
