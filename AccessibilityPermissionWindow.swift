import AppKit
import ApplicationServices

/// Shared setup UI for Modoki apps. The host owns what permission enables.
@MainActor
final class AccessibilityPermissionWindow: NSObject, NSWindowDelegate {
    private let appName: String
    private let purpose: String
    private let isGranted: () -> Bool
    private let onGranted: () -> Bool
    private let openSettings: () -> Bool
    private let revealInFinder: () -> Void
    private var window: NSWindow?
    private var statusLabel: NSTextField?
    private var detailLabel: NSTextField?
    private var stack: NSStackView?
    private var timer: Timer?
    private var ready = false
    private var closeToken: UUID?
    private let width: CGFloat = 360

    init(appName: String, purpose: String,
         isGranted: @escaping () -> Bool = { AXIsProcessTrusted() },
         onGranted: @escaping () -> Bool = { true },
         openSettings: @escaping () -> Bool = {
             guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return false }
             return NSWorkspace.shared.open(url)
         },
         revealInFinder: @escaping () -> Void = {
             NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
         }) {
        self.appName = appName
        self.purpose = purpose
        self.isGranted = isGranted
        self.onGranted = onGranted
        self.openSettings = openSettings
        self.revealInFinder = revealInFinder
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// Check without opening a window. A successful callback is not repeated until
    /// permission has been lost. A failed callback is retried while monitoring.
    @discardableResult
    func refresh() -> Bool {
        let granted = isGranted()
        if !granted {
            ready = false
            closeToken = nil
            setStatus("許可待ち")
        } else {
            if !ready { ready = onGranted() }
            setStatus(ready ? "許可済み" : "許可済み · 機能の開始を確認中")
        }
        if ready {
            stopMonitoring()
            scheduleClose()
        }
        return ready
    }

    /// Keep watching even when the user closes the help window and uses Settings.
    func startMonitoring() {
        if refresh() { return }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refresh()
            }
            if self == nil { timer.invalidate() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    var isShowing: Bool { window?.isVisible == true }

    /// Show the existing window if it was already created.
    func show() {
        let window = window ?? makeWindow()
        closeToken = nil
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        startMonitoring()
    }

    func close() {
        closeToken = nil
        window?.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    @objc private func didBecomeActive() {
        if timer != nil || isShowing { refresh() }
    }

    @objc private func open() {
        if !openSettings() {
            setDetail("システム設定を開き、上の手順でアクセシビリティを選んでください。")
        }
        startMonitoring()
    }

    @objc private func reveal() {
        revealInFinder()
        setDetail("Finder で選択されたアプリを設定の一覧に追加し、オンにしてください。")
        startMonitoring()
    }

    @objc private func later() { close() }

    private func scheduleClose() {
        guard isShowing, closeToken == nil else { return }
        let token = UUID()
        closeToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            guard let self, self.closeToken == token, self.ready else { return }
            self.close()
        }
    }

    private func setStatus(_ value: String) {
        guard let statusLabel, statusLabel.stringValue != value else { return }
        statusLabel.stringValue = value
        NSAccessibility.post(element: statusLabel, notification: .valueChanged)
        resizeToFit()
    }

    private func setDetail(_ text: String) {
        detailLabel?.stringValue = text
        resizeToFit()
    }

    private func resizeToFit() {
        guard let window, let stack else { return }
        stack.layoutSubtreeIfNeeded()
        window.setContentSize(stack.fittingSize)
    }

    private func wrappingLabel(_ text: String, font: NSFont, color: NSColor,
                               alignment: NSTextAlignment = .center) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.alignment = alignment
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 420, height: 390),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = appName
        window.isReleasedWhenClosed = false
        window.delegate = self

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        icon.setAccessibilityElement(false)

        let title = wrappingLabel("アクセシビリティの許可", font: .boldSystemFont(ofSize: 20), color: .labelColor)
        title.setAccessibilityLabel("アクセシビリティの許可")
        let intro = wrappingLabel(purpose, font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
        let instructions = wrappingLabel(
            "システム設定 > プライバシーとセキュリティ > アクセシビリティで\n\(appName) をオンにしてください。",
            font: .systemFont(ofSize: 13), color: .labelColor, alignment: .left)
        let status = wrappingLabel("許可待ち", font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor)
        statusLabel = status
        let open = NSButton(title: "アクセシビリティ設定を開く", target: self, action: #selector(open))
        open.bezelStyle = .rounded
        open.controlSize = .large
        open.keyEquivalent = "\r"
        open.widthAnchor.constraint(equalToConstant: width).isActive = true
        let reveal = NSButton(title: "一覧にない場合は Finder で表示", target: self, action: #selector(reveal))
        reveal.isBordered = false
        reveal.contentTintColor = .linkColor
        reveal.toolTip = "設定の一覧に追加するため、Finder でアプリを選択します。"
        let detail = wrappingLabel("許可を検出すると、自動で案内を閉じます。",
                                   font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        detailLabel = detail
        let later = NSButton(title: "あとで", target: self, action: #selector(later))
        later.bezelStyle = .rounded
        later.keyEquivalent = "\u{1b}"

        let stack = NSStackView(views: [icon, title, intro, instructions, status, open, reveal, detail, later])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: intro)
        stack.setCustomSpacing(16, after: instructions)
        stack.edgeInsets = .init(top: 24, left: 28, bottom: 22, right: 28)
        window.contentView = stack
        self.stack = stack
        self.window = window
        resizeToFit()
        window.center()
        return window
    }
}
