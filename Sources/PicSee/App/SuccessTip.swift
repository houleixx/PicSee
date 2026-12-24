import AppKit
import SwiftUI

/// Shared by settings, updates and the image viewer.
struct ToastTip: View {
    enum Icon { case success, emptyClipboard }
    let message: String
    var icon: Icon = .success

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: icon == .success ? PhosphorImages.check : PhosphorImages.image(named: "clipboard-image"))
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: 40, height: 40)
                .foregroundStyle(icon == .success ? Color.green : .white)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .padding(.vertical, 28)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 12))
        .allowsHitTesting(false)
    }
}

@MainActor
final class SuccessTipPresenter {
    static func canPresent(in window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized
    }

    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(message: String, in window: NSWindow?, completion: @escaping @MainActor () -> Void = {}) {
        dismiss()
        let content = NSHostingView(rootView: ToastTip(message: message))
        let size = content.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = content
        let anchor = window.flatMap { Self.canPresent(in: $0) ? $0 : nil }
        let frame = anchor?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        if let anchor { anchor.addChildWindow(panel, ordered: .above) }
        else { panel.level = .floating }
        self.panel = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.dismiss()
            completion()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        if let panel { panel.parent?.removeChildWindow(panel) }
        panel?.orderOut(nil)
        panel = nil
    }
}
