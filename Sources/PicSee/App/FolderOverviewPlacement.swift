import Foundation

/// Geometry only: the overview must never move or resize its owning viewer.
enum FolderOverviewPlacement {
    static let preferredSize = CGSize(width: 900, height: 650)
    static let minimumSize = CGSize(width: 360, height: 280)
    static let separation: CGFloat = 16

    /// visibleFrames is ordered with the viewer's display first.
    /// A valid non-overlapping saved frame takes precedence over automatic placement.
    static func frame(viewer: CGRect, visibleFrames: [CGRect], saved: CGRect? = nil) -> CGRect {
        let screens = visibleFrames.filter { valid($0) }
        guard !screens.isEmpty else {
            return CGRect(origin: viewer.origin, size: preferredSize)
        }
        let saved = saved.flatMap { valid($0) ? $0 : nil }
        if let saved, saved.width >= minimumSize.width, saved.height >= minimumSize.height,
           screens.contains(where: { $0.contains(saved) }), overlap(saved, viewer) == 0 {
            return saved
        }

        let desired = CGSize(width: max(minimumSize.width, saved?.width ?? preferredSize.width),
                             height: max(minimumSize.height, saved?.height ?? preferredSize.height))

        // Preserve the saved size even if avoiding the viewer would require shrinking it.
        let fittingScreens = screens.filter { $0.width >= desired.width && $0.height >= desired.height }
        let preserveSize = saved != nil && !fittingScreens.isEmpty
        let availableScreens = preserveSize ? fittingScreens : screens

        // Compare all four sides on all displays. Larger usable grids win;
        // equal-sized candidates keep screen and side preference (right, left, below, above).
        // If a 16-point gap cannot fit, try touching edges before allowing overlap.
        for gap in [separation, 0] {
            var best: CGRect?
            for screen in availableScreens {
                let right = min(screen.maxX, max(screen.minX, viewer.maxX + gap))
                let left = min(screen.maxX, max(screen.minX, viewer.minX - gap))
                let bottom = min(screen.maxY, max(screen.minY, viewer.minY - gap))
                let top = min(screen.maxY, max(screen.minY, viewer.maxY + gap))
                let regions = [
                    CGRect(x: right, y: screen.minY, width: screen.maxX - right, height: screen.height),
                    CGRect(x: screen.minX, y: screen.minY, width: left - screen.minX, height: screen.height),
                    CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: bottom - screen.minY),
                    CGRect(x: screen.minX, y: top, width: screen.width, height: screen.maxY - top)
                ]
                for region in regions {
                    guard region.width >= min(minimumSize.width, screen.width),
                          region.height >= min(minimumSize.height, screen.height) else { continue }
                    if preserveSize && (region.width < desired.width || region.height < desired.height) { continue }
                    let candidate = fitted(size: desired, around: viewer, inside: region)
                    guard overlap(candidate, viewer) == 0 else { continue }
                    if best.map({ area(candidate) > area($0) }) ?? true {
                        best = candidate
                    }
                }
            }
            if let best { return best }
        }

        // A maximized viewer or cramped screen may leave no region big enough.
        // Keep the grid at its desired usable size and choose the least-obstructing
        // screen corner, preferring a saved position if it is equally good.
        var best: CGRect?
        for screen in availableScreens {
            let size = CGSize(width: min(desired.width, screen.width), height: min(desired.height, screen.height))
            let xs = [screen.maxX - size.width, screen.minX]
            let ys = [screen.maxY - size.height, screen.minY]
            var candidates: [CGRect] = []
            if let saved {
                candidates.append(fitted(size: size, around: saved, inside: screen))
            }
            for x in xs {
                for y in ys {
                    candidates.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
                }
            }
            for candidate in candidates {
                if let existing = best {
                    let currentOverlap = overlap(existing, viewer)
                    let candidateOverlap = overlap(candidate, viewer)
                    if candidateOverlap < currentOverlap ||
                        (candidateOverlap == currentOverlap && area(candidate) > area(existing)) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
        }
        return best ?? fitted(size: desired, around: viewer, inside: screens[0])
    }

    private static func fitted(size: CGSize, around anchor: CGRect, inside region: CGRect) -> CGRect {
        let width = min(size.width, region.width)
        let height = min(size.height, region.height)
        return CGRect(x: min(region.maxX - width, max(region.minX, anchor.midX - width / 2)),
                      y: min(region.maxY - height, max(region.minY, anchor.midY - height / 2)),
                      width: width, height: height)
    }

    private static func valid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width.isFinite && frame.height.isFinite
            && frame.width > 0 && frame.height > 0
    }

    private static func area(_ frame: CGRect) -> CGFloat {
        frame.isNull || frame.isEmpty ? 0 : frame.width * frame.height
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        area(lhs.intersection(rhs))
    }
}
