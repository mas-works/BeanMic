import AppKit

final class HintPanel {
    private var current: NSPanel?
    private var serial = 0

    func show(_ text: String, color: NSColor = .secondaryLabelColor, temporary: Bool = false) {
        hide()
        guard
            let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            )
                ?? NSScreen.main
        else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = color
        label.alignment = .center
        let width = min(screen.visibleFrame.width - 32, max(190, label.fittingSize.width + 40))
        let rect = NSRect(
            x: screen.visibleFrame.midX - width / 2, y: screen.visibleFrame.maxY - 76, width: width, height: 44)
        let panel = NSPanel(
            contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true
        label.frame = NSRect(x: 10, y: 12, width: width - 20, height: 20)
        label.lineBreakMode = .byTruncatingTail
        bg.addSubview(label)
        panel.contentView = bg
        panel.orderFrontRegardless()
        current = panel
        if temporary {
            let ticket = serial
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if self?.serial == ticket { self?.hide() }
            }
        }
    }
    func hide() {
        serial += 1
        current?.orderOut(nil)
        current = nil
    }
}
