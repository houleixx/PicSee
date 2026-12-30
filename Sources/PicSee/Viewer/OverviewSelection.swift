import Foundation

/// Shared by both presentations of a viewer's folder overview. An implicit
/// selection follows the displayed image; an explicit selection survives
/// switching between the window and sidebar.
struct OverviewSelection: Equatable {
    enum Gesture: Equatable { case single, toggle, range }

    private(set) var explicit: Set<URL>?
    private(set) var anchor: URL?
    private(set) var lead: URL?

    func selected(in urls: [URL], current: URL) -> Set<URL> {
        if let explicit { return explicit.intersection(urls) }
        let candidate = lead ?? current
        return urls.contains(candidate) ? [candidate] : []
    }

    mutating func click(_ url: URL, gesture: Gesture, visible urls: [URL], current: URL) {
        guard let index = urls.firstIndex(of: url) else { return }
        switch gesture {
        case .single:
            explicit = nil
            anchor = url
        case .toggle:
            var selection = selected(in: urls, current: current)
            if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
            explicit = selection
            anchor = url
        case .range:
            let start = (anchor ?? lead ?? current)
            let startIndex = urls.firstIndex(of: start) ?? index
            anchor = urls[startIndex]
            explicit = Set(urls[min(index, startIndex)...max(index, startIndex)])
        }
        lead = url
    }

    mutating func selectAll(_ urls: [URL], current: URL) {
        explicit = Set(urls)
        anchor = urls.contains(current) ? current : urls.first
        lead = anchor
    }

    mutating func replace(with selection: Set<URL>, visible urls: [URL]) {
        explicit = selection.intersection(urls)
        anchor = urls.first(where: { selection.contains($0) })
        lead = anchor
    }

    mutating func remap(_ map: [URL: URL]) {
        if let explicit { self.explicit = Set(explicit.map { map[$0] ?? $0 }) }
        if let anchor { self.anchor = map[anchor] ?? anchor }
        if let lead { self.lead = map[lead] ?? lead }
    }

    mutating func followCurrent(_ current: URL) {
        guard explicit == nil else { return }
        anchor = current
        lead = current
    }

    mutating func prune(_ urls: [URL]) {
        if let explicit { self.explicit = explicit.intersection(urls) }
        if let anchor, !urls.contains(anchor) { self.anchor = nil }
        if let lead, !urls.contains(lead) { self.lead = nil }
    }

    func dragURLs(from url: URL, visible urls: [URL], current: URL) -> [URL] {
        guard urls.contains(url) else { return [] }
        let selection = selected(in: urls, current: current)
        return selection.contains(url) ? urls.filter { selection.contains($0) } : [url]
    }
}
