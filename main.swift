import ApplicationServices
import Carbon
import Cocoa

func windows() -> [[String: Any]] {
  CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
}
func rect(_ w: [String: Any]) -> CGRect {
  guard let dict = w[kCGWindowBounds as String] as? NSDictionary else { return .zero }
  return CGRect(dictionaryRepresentation: dict) ?? .zero
}

final class Picker: NSView {
  var choose: ((CGPoint) -> Void)?
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    if let point = event.cgEvent?.location { choose?(point) }
  }
  override func rightMouseDown(with event: NSEvent) { app.stop() }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  var previews = [UUID: Preview]()
  var panels = [NSPanel]()
  private var activeSession: CaptureSession?
  private var deadlineTask: Task<Void, Never>?
  private let workGate = WorkGate()
  var busy: Bool { activeSession != nil }
  private let defaults = UserDefaults.standard
  private let loginItem = NSMenuItem(
    title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
  private let repairItem = NSMenuItem(
    title: "Repair Launch at Login", action: #selector(repairLogin), keyEquivalent: "")
  private var loginService: LoginItem { LoginItem.live() }
  private lazy var accessibilityPermission = AccessibilityPermissionWindow(
    appName: "ScreenCaptureModoki",
    purpose: "Required to scroll a window during capture. Region capture works without it.",
    isGranted: { CGPreflightPostEventAccess() },
    openSettings: { [weak self] in
      guard let self else { return false }
      // Register the process only when the user explicitly asks to open the settings.
      if !CGPreflightPostEventAccess() && !self.defaults.bool(forKey: "requestedAccessibility") {
        self.defaults.set(true, forKey: "requestedAccessibility")
        _ = CGRequestPostEventAccess()
      }
      guard let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      else { return false }
      return NSWorkspace.shared.open(url)
    })
  var shortcut: EventHotKeyRef?
  var escape: EventHotKeyRef?
  func applicationDidFinishLaunching(_ notification: Notification) {
    StatusIcon.configure(item.button)
    let menu = NSMenu()
    let region = menu.addItem(withTitle: "Capture Region…", action: #selector(snap), keyEquivalent: "a")
    region.keyEquivalentModifierMask = [.control, .option, .command]
    region.target = self
    menu.addItem(withTitle: "Capture Scrolling Window…", action: #selector(pick), keyEquivalent: "")
      .target = self
    menu.addItem(withTitle: "Stop Capture", action: #selector(stop), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.delegate = self
    menu.addItem(withTitle: "Screen Recording", action: #selector(openScreen), keyEquivalent: "").target = self
    menu.items.last?.tag = 101
    menu.addItem(withTitle: "Accessibility", action: #selector(openAccessibility), keyEquivalent: "")
      .target = self
    menu.items.last?.tag = 102
    loginItem.target = self
    menu.addItem(loginItem)
    repairItem.target = self
    repairItem.isHidden = true
    menu.addItem(repairItem)
    menu.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "")
      .target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Quit ScreenCaptureModoki", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.menu = menu
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var key = EventHotKeyID()
        GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &key)
        let id = key.id
        DispatchQueue.main.async { if id == 1 { app.snap() } else { app.stop() } }
        return noErr
      }, 1, &spec, nil, nil)
    if RegisterEventHotKey(
      UInt32(kVK_ANSI_A), UInt32(cmdKey | optionKey | controlKey),
      EventHotKeyID(signature: 123456, id: 1), GetApplicationEventTarget(), 0, &shortcut) != noErr
    {
      warn("Shortcut Unavailable", detail: "Could not register ⌃⌥⌘A. Use Capture Region from the menu.")
    }
  }
  func warn(_ message: String, detail: String = "") {
    NSApp.activate()
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = message
    a.informativeText = detail
    a.runModal()
  }
  func begin(timeout: Duration) -> CaptureSession? {
    guard !busy, !workGate.isBusy else {
      NSSound.beep()
      return nil
    }
    // Do not discard screenshots or edits behind the user's back.
    guard let allowance = CaptureBudget.remainingPreviewBytes(previews.values.map(\.estimatedBytes))
    else {
      warn("Screenshot Storage Limit", detail: "Copy or close an existing screenshot before capturing another.")
      return nil
    }
    guard CGPreflightScreenCaptureAccess() else {
      if defaults.bool(forKey: "requestedScreenCapture") {
        openScreen()
      } else {
        defaults.set(true, forKey: "requestedScreenCapture")
        CGRequestScreenCaptureAccess()
      }
      return nil
    }
    guard workGate.acquire() else { return nil }
    let session = CaptureSession(previewAllowance: allowance)
    activeSession = session
    deadlineTask = Task { [weak self, weak session] in
      do { try await Task.sleep(for: timeout) } catch { return }
      guard let self, let session else { return }
      self.cancel(session, reason: .timedOut)
    }
    for p in previews.values where !p.editing { p.window?.orderOut(nil) }
    return session
  }

  private func finish(_ session: CaptureSession, _ frame: CaptureFrame? = nil,
                      _ note: String = "Screenshot", scale: CGFloat? = nil) {
    // A completion from an older capture cannot clear or populate a new one.
    guard activeSession === session else { return }
    deadlineTask?.cancel()
    deadlineTask = nil
    activeSession = nil
    workGate.release()
    dismiss()
    if let escape {
      UnregisterEventHotKey(escape)
      self.escape = nil
    }
    item.button?.title = ""
    for p in previews.values where !p.editing { p.window?.orderFrontRegardless() }
    guard let frame else {
      if session.cancellation.reason == .timedOut {
        warn("Capture Timed Out", detail: "Start a new capture when you are ready.")
      }
      return
    }
    guard let remaining = CaptureBudget.remainingPreviewBytes(previews.values.map(\.estimatedBytes)),
      let cost = frame.previewBytes, cost <= remaining
    else {
      warn("Screenshot Storage Limit", detail: "The new screenshot would exceed the storage limit. Copy or close an existing screenshot, then try again.")
      return
    }
    let id = UUID()
    let p = Preview(
      frame.image,
      scale: scale ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?
        .backingScaleFactor ?? 1, note: note, estimatedBytes: cost, workGate: workGate)
    previews[id] = p
    p.closed = { [weak self] in self?.previews[id] = nil }
  }

  @objc func snap() {
    guard let session = begin(timeout: .seconds(120)) else { return }
    Task {
      while NSEvent.modifierFlags.contains(.control) && !session.stopped {
        try? await Task.sleep(for: .milliseconds(30))
      }
      guard !session.stopped else { finish(session); return }
      let result = await capture(["-i", "-s"], session: session, timeout: .seconds(120),
                                 previewAllowance: session.previewAllowance)
      switch result {
      case .success(let frame):
        // A stop during selection or decoding must not create a late preview.
        finish(session, session.stopped ? nil : frame)
      case .failure(let error):
        finish(session)
        if error == .memoryLimit {
          warn("Screenshot Storage Limit", detail: "The selected image exceeds the capture limit or remaining preview storage. Select a smaller area or close an existing screenshot.")
        } else if error == .readFailed {
          warn("Capture Failed", detail: "The screenshot could not be read.")
        }
      }
    }
  }

  private func cancel(_ session: CaptureSession, reason: CaptureStop) {
    guard activeSession === session else { return }
    session.stop(reason)
    if !panels.isEmpty {
      dismiss()
      finish(session)
    }
  }
  @objc func stop() {
    if let session = activeSession { cancel(session, reason: .user) }
  }
  func dismiss() {
    panels.forEach { $0.close() }
    panels.removeAll()
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    loginService.update(loginItem)
    repairItem.isHidden = loginItem.state != .on
    menu.item(withTag: 101)?.title =
      "Screen Recording (" + (CGPreflightScreenCaptureAccess() ? "Granted" : "Not Granted") + ")…"
    menu.item(withTag: 102)?.title =
      "Accessibility (" + (CGPreflightPostEventAccess() ? "Granted" : "Not Granted") + ")…"
  }
  @objc private func repairLogin() {
    loginService.toggle(loginItem, repair: true) { detail in
      warn("Could Not Repair Launch at Login", detail: detail)
    }
  }
  @objc private func toggleLogin() {
    loginService.toggle(loginItem) { detail in
      warn("Could Not Change Login Settings", detail: detail)
    }
  }
  @objc func reveal() {
    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
  }
  @objc func openScreen() {
    let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    NSWorkspace.shared.open(url)
  }
  @objc func openAccessibility() {
    accessibilityPermission.show()
  }
  @objc func pick() {
    guard !busy else { return }
    guard CGPreflightPostEventAccess() else {
      openAccessibility()
      return
    }
    guard let session = begin(timeout: .seconds(180)) else { return }
    RegisterEventHotKey(
      UInt32(kVK_Escape), 0, EventHotKeyID(signature: 123456, id: 2), GetApplicationEventTarget(),
      0, &escape)
    for screen in NSScreen.screens {
      let p = NSPanel(
        contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      p.level = .screenSaver
      p.isOpaque = false
      p.backgroundColor = NSColor.black.withAlphaComponent(0.15)
      p.hidesOnDeactivate = false
      let v = Picker(frame: NSRect(origin: .zero, size: screen.frame.size))
      let hint = PickerHint()
      v.addSubview(hint)
      hint.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        hint.centerXAnchor.constraint(equalTo: v.centerXAnchor),
        hint.topAnchor.constraint(equalTo: v.topAnchor, constant: 56),
      ])
      v.choose = { [weak self, weak session] point in
        if let session { self?.select(point, session: session) }
      }
      p.contentView = v
      panels.append(p)
      p.orderFrontRegardless()
    }
  }
  func select(_ point: CGPoint, session: CaptureSession) {
    guard activeSession === session, !session.stopped, !panels.isEmpty else { return }
    dismiss()
    guard
      let target = windows().first(where: {
        $0[kCGWindowLayer as String] as? Int == 0 && rect($0).contains(point)
      }),
      let id = target[kCGWindowNumber as String] as? Int
    else {
      finish(session)
      return
    }
    let frame = rect(target)
    if let pid = target[kCGWindowOwnerPID as String] as? Int32 {
      NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
    Task {
      try? await Task.sleep(for: .milliseconds(300))
      var strip = Strip(previewAllowance: session.previewAllowance)
      var scale: CGFloat = 1
      let step = max(1, min(320, Int(frame.height * 0.26)))
      var note = "Scroll Capture"
      func stillSelected() -> Bool {
        guard
          let front = windows().first(where: {
            $0[kCGWindowLayer as String] as? Int == 0 && rect($0).contains(point)
          })
        else { return false }
        return front[kCGWindowNumber as String] as? Int == id && rect(front) == frame
      }
      @MainActor func scroll(lines: Bool) async -> Bool {
        guard !session.stopped, stillSelected(), CGPreflightPostEventAccess() else { return false }
        // Smaller deltas keep apps that accelerate large wheel events within the overlap.
        let count = lines ? 1 : 8
        for j in 0..<count {
          if session.stopped { break }
          let delta = lines ? min(4, max(1, step / 50)) : step * (j + 1) / count - step * j / count
          guard
            let event = CGEvent(
              scrollWheelEvent2Source: nil, units: lines ? .line : .pixel,
              wheelCount: 1, wheel1: -Int32(delta), wheel2: 0, wheel3: 0)
          else { return false }
          event.location = point
          event.post(tap: .cghidEventTap)
          try? await Task.sleep(for: .milliseconds(18))
        }
        return true
      }
      var retry = 0
      var lines = false
      while strip.pieces.count < 32 && !session.stopped {
        item.button?.title = " \(strip.pieces.count + 1) · Esc"
        if !strip.pieces.isEmpty && !stillSelected() {
          note = "Target or Permission Changed"
          break
        }
        let result = await capture(["-o", "-l", String(id)], session: session, timeout: .seconds(30))
        guard case .success(let captured) = result else {
          if case .failure(.memoryLimit) = result { note = "Image Memory Limit" }
          else { note = "Capture Failed" }
          break
        }
        scale = CGFloat(captured.image.width) / frame.width
        let cancellation = session.cancellation
        strip = await Task.detached { [strip, scale, captured, cancellation] in
          var copy = strip
          _ = copy.append(captured.image, expected: Int(CGFloat(step) * scale),
                          encodedBytes: captured.encodedBytes, cancelled: { cancellation.reason != nil })
          return copy
        }.value
        if session.stopped {
          note = "Stopped"
          break
        }
        if !strip.failure.isEmpty {
          note = strip.failure
          if retry == 0 && (note == "No Movement" || note == "No Overlap") {
            retry = 1
            try? await Task.sleep(for: .milliseconds(500))
            continue
          }
          if retry == 1 && note == "No Movement" && !lines {
            retry = 2
            lines = true
          } else {
            if note == "No Movement" && strip.pieces.count > 1 { note = "No Further Movement" }
            break
          }
        } else {
          retry = 0
          if strip.pieces.count == 32 {
            note = "Frame Limit"
            break
          }
        }
        guard await scroll(lines: lines) else {
          note = "Target or Permission Changed"
          break
        }
        try? await Task.sleep(for: .milliseconds(550))
      }
      if session.cancellation.reason == .timedOut { note = "Time Limit" }
      else if session.stopped { note = "Stopped" }
      let explanation = note
      note += " · \(strip.pieces.count) \(strip.pieces.count == 1 ? "frame" : "frames")"
      let result = await Task.detached { [strip] in strip.result() }.value
      let combined = result.map { CaptureFrame(image: $0, encodedBytes: strip.firstEncodedBytes) }
      // Stop preserves the successfully stitched portion; a late frame is never added.
      finish(session, combined, note, scale: scale)
      if result == nil && !session.stopped {
        warn("Capture Failed", detail: explanation + ". The window could not be captured.")
      }
    }
  }
}
if CommandLine.arguments.contains("--check-permissions") {
  print(
    "screen=\(CGPreflightScreenCaptureAccess()) post=\(CGPreflightPostEventAccess()) ax=\(AXIsProcessTrusted())"
  )
  exit(0)
}
let application = NSApplication.shared
let app = MainActor.assumeIsolated { App() }
application.delegate = app
application.run()
