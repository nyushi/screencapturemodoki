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
    private let now: () -> ContinuousClock.Instant
    private var monitorUntil: ContinuousClock.Instant?
    private var ready = false
    private var closeToken: UUID?
    private let width: CGFloat = 320

    init(appName: String, purpose: String,
         isGranted: @escaping () -> Bool = { AXIsProcessTrusted() },
         onGranted: @escaping () -> Bool = { true },
         openSettings: @escaping () -> Bool = {
             guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return false }
             return NSWorkspace.shared.open(url)
         },
         revealInFinder: @escaping () -> Void = {
             NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
         },
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.appName = appName
        self.purpose = purpose
        self.isGranted = isGranted
        self.onGranted = onGranted
        self.openSettings = openSettings
        self.revealInFinder = revealInFinder
        self.now = now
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
            setStatus("Access Required")
        } else {
            if !ready { ready = onGranted() }
            setStatus(ready ? "Access Granted" : "Access Granted · Starting…")
        }
        if ready {
            stopMonitoring()
            scheduleClose()
        }
        return ready
    }

    /// Watch briefly while the user uses Settings; do not poll forever after dismissal.
    func startMonitoring() {
        if refresh() { return }
        monitorUntil = now().advanced(by: .seconds(120))
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                self?.monitoringTick()
            }
            if self == nil { timer.invalidate() }
        }
        timer.tolerance = 0.2
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func monitoringTick() {
        guard let monitorUntil else { return }
        if now() >= monitorUntil {
            stopMonitoring()
            return
        }
        refresh()
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        monitorUntil = nil
    }

    var isMonitoring: Bool { timer != nil }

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
        stopMonitoring()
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
            setDetail("Open System Settings manually to grant access.")
        }
        startMonitoring()
    }

    @objc private func reveal() {
        revealInFinder()
        setDetail("Add the selected app to Accessibility and turn it on.")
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
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 368, height: 280),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = appName
        window.isReleasedWhenClosed = false
        window.delegate = self

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        icon.setAccessibilityElement(false)

        let title = wrappingLabel("Accessibility", font: .systemFont(ofSize: 19, weight: .semibold), color: .labelColor)
        title.setAccessibilityLabel("Accessibility")
        let intro = wrappingLabel(purpose, font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
        let instructions = wrappingLabel(
            "In System Settings > Privacy & Security > Accessibility, enable \(appName).",
            font: .systemFont(ofSize: 13), color: .labelColor)
        let status = wrappingLabel("Access Required", font: .systemFont(ofSize: 12, weight: .medium), color: .secondaryLabelColor)
        statusLabel = status
        let open = NSButton(title: "Open System Settings", target: self, action: #selector(open))
        open.bezelStyle = .rounded
        open.keyEquivalent = "\r"
        let reveal = NSButton(title: "Show in Finder", target: self, action: #selector(reveal))
        reveal.isBordered = false
        reveal.contentTintColor = .linkColor
        reveal.toolTip = "If the app is not listed in Accessibility, add it from Finder."
        let detail = wrappingLabel("If the app is missing from the list:",
                                   font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        detailLabel = detail
        let later = NSButton(title: "Not Now", target: self, action: #selector(later))
        later.bezelStyle = .rounded
        later.keyEquivalent = "\u{1b}"

        let buttons = NSStackView(views: [later, open])
        buttons.orientation = .horizontal
        buttons.distribution = .fillProportionally
        buttons.spacing = 8
        buttons.widthAnchor.constraint(equalToConstant: width).isActive = true

        let stack = NSStackView(views: [icon, title, intro, instructions, status, buttons, detail, reveal])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: intro)
        stack.setCustomSpacing(12, after: instructions)
        stack.setCustomSpacing(14, after: buttons)
        stack.setCustomSpacing(3, after: detail)
        stack.edgeInsets = .init(top: 22, left: 24, bottom: 18, right: 24)
        window.contentView = stack
        self.stack = stack
        self.window = window
        resizeToFit()
        window.center()
        return window
    }
}
