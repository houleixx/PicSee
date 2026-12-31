import AppKit

enum WindowPlacement {
    static let minimumWindowSize = NSSize(width: 320, height: 220)
    static let minimumAutomaticContentSize = NSSize(width: 480, height: 320)

    static func cascaded(_ frame: NSRect, after frames: [NSRect], in screen: NSRect,
                         fixed: Bool = false) -> NSRect {
        let viewers = frames.filter { screen.contains(NSPoint(x: $0.midX, y: $0.midY)) }
        guard let front = viewers.first else { return frame }
        let step: CGFloat = 28
        let anchor: NSRect
        if fixed {
            // Fixed windows reuse the earliest vacant slot, independent of focus order.
            anchor = frame
        } else if abs(front.width - frame.width) <= 2 * step,
                  abs(front.height - frame.height) <= 2 * step {
            anchor = front
        } else {
            // Center dissimilar windows independently of any already-cascaded placeholder.
            // Leave room for the first step even when the image spans the display width.
            anchor = NSRect(x: min(screen.midX - frame.width / 2, screen.maxX - frame.width - step),
                            y: screen.midY - frame.height / 2, width: frame.width, height: frame.height)
        }
        // Extend only the bottom edge, keeping the title bar and both sides accessible.
        let overflow = min(300, floor(frame.height * 0.35))
        let bounds = NSRect(x: screen.minX, y: screen.minY - overflow,
                            width: screen.width, height: screen.height + overflow)
        func available(_ x: CGFloat, _ top: CGFloat) -> NSRect? {
            let candidate = NSRect(x: x, y: top - frame.height, width: frame.width, height: frame.height)
            guard bounds.contains(candidate), !viewers.contains(where: {
                abs($0.minX - x) < step && abs($0.maxY - top) < step
            }) else { return nil }
            return candidate
        }

        if fixed, available(frame.minX, frame.maxY) != nil { return frame }

        // AppKit's y axis points up. Align title bars even when image sizes differ.
        var x = anchor.minX + step
        var top = anchor.maxY - step
        while x + frame.width <= screen.maxX && top - frame.height >= bounds.minY {
            if let candidate = available(x, top) { return candidate }
            x += step
            top -= step
        }
        // Only diagonal steps may overflow. Start each new stack fully on screen.
        for y in stride(from: screen.maxY, through: screen.minY + frame.height, by: -step) {
            for left in stride(from: screen.minX, through: screen.maxX - frame.width, by: step) {
                if let candidate = available(left, y) { return candidate }
            }
        }
        return frame
    }

    static func videoContentSize(for size: NSSize, in available: NSSize) -> NSSize? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              available.width > 0, available.height > 0 else { return nil }
        // Keep the same playback size across different resolutions of the same aspect ratio.
        let preferred = size.width >= size.height ? 960 / size.width : 800 / size.height
        let scale = min(preferred, available.width * 0.9 / size.width, available.height * 0.9 / size.height)
        return NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    static func automaticFrame(
        for imageSize: NSSize,
        in screenFrame: NSRect,
        backingScale: CGFloat = 1,
        displayMode: ImageDisplayMode = .fitWindow,
        proportionalMinimum: NSSize? = nil
    ) -> NSRect? {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0,
              screenFrame.width > 0, screenFrame.height > 0 else { return nil }

        let screenScale = backingScale.isFinite && backingScale > 0 ? backingScale : 1
        let nativeSize = NSSize(width: imageSize.width / screenScale, height: imageSize.height / screenScale)
        let maximumSize = NSSize(width: screenFrame.width * 0.9, height: screenFrame.height * 0.9)
        if let minimum = proportionalMinimum {
            // Keep the reading width when possible, but never sacrifice the bottom of the image.
            let preferredWidth = displayMode == .fitWidth ? max(800, nativeSize.width) : nativeSize.width
            let scale = min(preferredWidth / nativeSize.width, maximumSize.width / nativeSize.width,
                            maximumSize.height / nativeSize.height)
            let width = min(screenFrame.width, max(minimum.width, ceil((nativeSize.width * scale).nextDown)))
            let height = min(screenFrame.height, max(minimum.height, ceil((nativeSize.height * scale).nextDown)))
            return NSRect(x: screenFrame.midX - width / 2, y: screenFrame.midY - height / 2,
                          width: width, height: height)
        }
        let preferredSize: NSSize
        switch displayMode {
        case .fitWindow:
            let fit = min(1, maximumSize.width / nativeSize.width, maximumSize.height / nativeSize.height)
            preferredSize = NSSize(width: nativeSize.width * fit, height: nativeSize.height * fit)
        case .actualSize:
            // Cap each dimension independently: a tall image must not shrink
            // the window width while its pixels are still displayed at 100%.
            preferredSize = NSSize(width: min(maximumSize.width, nativeSize.width),
                                   height: min(maximumSize.height, nativeSize.height))
        case .fitWidth:
            let width = min(maximumSize.width, max(800, nativeSize.width))
            preferredSize = NSSize(width: width,
                                   height: min(maximumSize.height, width * nativeSize.height / nativeSize.width))
        }
        let width = min(screenFrame.width, max(minimumAutomaticContentSize.width, preferredSize.width))
        let height = min(screenFrame.height, max(minimumAutomaticContentSize.height, preferredSize.height))
        return NSRect(x: screenFrame.midX - width / 2, y: screenFrame.midY - height / 2,
                      width: width, height: height)
    }

    /// Image dimensions are physical pixels; window dimensions are screen points.
    static func frame(for imageSize: NSSize?, in screenFrame: NSRect, backingScale: CGFloat = 1) -> NSRect {
        let maximumWidth = min(screenFrame.width, max(800, screenFrame.width * 0.8))
        let maximumHeight = min(screenFrame.height, max(600, screenFrame.height * 0.8))
        let screenScale = backingScale.isFinite && backingScale > 0 ? backingScale : 1
        let fittedSize: NSSize
        if let imageSize, imageSize.width.isFinite, imageSize.height.isFinite,
           imageSize.width > 0, imageSize.height > 0 {
            let nativeSize = NSSize(width: imageSize.width / screenScale, height: imageSize.height / screenScale)
            let fit = min(1, maximumWidth / nativeSize.width, maximumHeight / nativeSize.height)
            fittedSize = NSSize(width: nativeSize.width * fit, height: nativeSize.height * fit)
        } else {
            fittedSize = NSSize(width: min(maximumWidth, maximumHeight * 4 / 3), height: maximumHeight)
        }
        let width = min(maximumWidth, max(800, fittedSize.width))
        let height = min(maximumHeight, max(600, fittedSize.height))
        return NSRect(x: screenFrame.midX - width / 2, y: screenFrame.midY - height / 2,
                      width: width, height: height)
    }
}
