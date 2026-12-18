import AppKit

// 本机听写测试的空白输入框。无发送操作，不保存文字，仅输出固定校验词是否出现。
final class FieldPad: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var window: NSWindow!
    private var editor: NSTextView!
    private var result: NSTextField!
    private var last = ""
    private func text(_ value: String, _ size: CGFloat, _ y: CGFloat, _ bold: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        label.textColor = bold ? .labelColor : .secondaryLabelColor
        label.frame = NSRect(x: 26, y: y, width: 570, height: size + 12)
        window.contentView!.addSubview(label)
        return label
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 328),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "BeanMic · 语音输入测试"
        window.isReleasedWhenClosed = false
        _ = text("轻点左 Option，等“可以说话”出现后再开口。", 15, 275, true)
        _ = text("蓝天，今天测试录音豆，西瓜。", 23, 228, true)
        _ = text("说完停半秒，再按一次左 Option。看下面是否出现完整文字。", 14, 196)
        let scroll = NSScrollView(frame: NSRect(x: 26, y: 70, width: 568, height: 114))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let editor = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        editor.isRichText = false
        editor.textContainerInset = NSSize(width: 10, height: 12)
        editor.font = .systemFont(ofSize: 19)
        editor.delegate = self
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        window.contentView!.addSubview(scroll)
        self.editor = editor
        result = text("等待输入", 13, 38)
        _ = text("仅供测试。这个窗口不保存、不发送文字。请勿说工作内容。", 12, 10)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(editor)
        print("已打开空白听写测试框")
        fflush(stdout)
    }
    func textDidChange(_ notification: Notification) {
        let s = editor.string.filter { $0.isLetter || $0.isNumber }
        let info =
            "字数 \(s.count)   开头 \(s.hasPrefix("蓝天") ? "✓" : "–")   中间 \(s.contains("录音豆") ? "✓" : "–")   结尾 \(s.hasSuffix("西瓜") ? "✓" : "–")"
        result.stringValue = info
        if info != last {
            print(info)
            fflush(stdout)
            last = info
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
let delegate = FieldPad()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
