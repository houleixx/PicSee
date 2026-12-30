import SwiftUI
import AppKit

private struct OverviewTileFrames: PreferenceKey {
    static let defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

extension View {
    func overviewTileFrame(_ url: URL) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: OverviewTileFrames.self,
                    value: [url: geometry.frame(in: .named("overviewMarquee"))])
            }
        }
    }
}

/// The gesture starts on the grid's empty background, not on a thumbnail.
/// Native thumbnail mouse surfaces still own clicks and file drags.
struct OverviewMarquee: ViewModifier {
    let model: ImageViewerViewModel
    let focus: () -> Void
    @State private var frames: [URL: CGRect] = [:]
    @State private var rect: CGRect?
    @State private var baseline: Set<URL>?
    @State private var toggling = false

    static func selection(in rect: CGRect, frames: [URL: CGRect], baseline: Set<URL>, toggling: Bool) -> Set<URL> {
        let hits = Set(frames.compactMap { url, frame in rect.intersects(frame) ? url : nil })
        return toggling ? baseline.symmetricDifference(hits) : hits
    }

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture {
                        focus()
                        model.clearThumbnailSelection()
                    }
                    .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("overviewMarquee"))
                        .onChanged { value in
                            if baseline == nil {
                                // Defensive: never take over a file drag.
                                guard !frames.values.contains(where: { $0.contains(value.startLocation) }) else { return }
                                focus()
                                baseline = Set(model.overviewActionURLs())
                                toggling = NSEvent.modifierFlags.contains(.command)
                            }
                            guard let baseline else { return }
                            let selectionRect = CGRect(x: min(value.startLocation.x, value.location.x),
                                y: min(value.startLocation.y, value.location.y),
                                width: abs(value.location.x - value.startLocation.x),
                                height: abs(value.location.y - value.startLocation.y))
                            rect = selectionRect
                            model.setMarqueeSelection(Self.selection(in: selectionRect, frames: frames,
                                baseline: baseline, toggling: toggling))
                        }
                        .onEnded { _ in
                            baseline = nil
                            rect = nil
                        })
            }
            .overlay(alignment: .topLeading) {
                if let rect {
                    Rectangle().fill(Color.accentColor.opacity(0.15))
                        .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 1) }
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "overviewMarquee")
            .onPreferenceChange(OverviewTileFrames.self) { [binding = $frames] value in binding.wrappedValue = value }
    }
}
