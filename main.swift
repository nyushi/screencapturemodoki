import ApplicationServices
import Carbon
import Cocoa

func capture(_ args: [String]) async -> CGImage? {
  await Task.detached {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: file) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x"] + args + [file.path]
    do { try process.run() } catch { return nil }
    process.waitUntilExit()
    guard process.terminationStatus == 0, let data = try? Data(contentsOf: file),
      let src = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
  }.value
}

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
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  var previews = [UUID: Preview]()
  var panels = [NSPanel]()
  var busy = false, stopped = false
  private let defaults = UserDefaults.standard
  private lazy var accessibilityPermission = AccessibilityPermissionWindow(
    appName: "ScreenCaptureModoki",
    purpose: "スクロール撮影でウィンドウを自動スクロールするために必要です。矩形撮影だけなら不要です。",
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
    item.button?.image = NSImage(
      systemSymbolName: "camera.viewfinder", accessibilityDescription: "ScreenCaptureModoki")
    let menu = NSMenu()
    menu.addItem(withTitle: "矩形を撮影    ⌃⌥⌘A", action: #selector(snap), keyEquivalent: "").target =
      self
    menu.addItem(withTitle: "スクロール撮影…", action: #selector(pick), keyEquivalent: "").target = self
    menu.addItem(withTitle: "撮影を停止", action: #selector(stop), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.delegate = self
    menu.addItem(withTitle: "画面収録", action: #selector(openScreen), keyEquivalent: "").target = self
    menu.items.last?.tag = 101
    menu.addItem(withTitle: "アクセシビリティ", action: #selector(openAccessibility), keyEquivalent: "")
      .target = self
    menu.items.last?.tag = 102
    menu.addItem(withTitle: "このアプリをFinderに表示", action: #selector(reveal), keyEquivalent: "")
      .target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
      warn("⌃⌥⌘A を登録できません。ほかのアプリのショートカットを確認してください。")
    }
  }
  func warn(_ message: String) {
    NSApp.activate()
    let a = NSAlert()
    a.messageText = message
    a.runModal()
  }
  func begin() -> Bool {
    guard !busy else {
      NSSound.beep()
      return false
    }
    guard CGPreflightScreenCaptureAccess() else {
      if defaults.bool(forKey: "requestedScreenCapture") {
        openScreen()
      } else {
        defaults.set(true, forKey: "requestedScreenCapture")
        CGRequestScreenCaptureAccess()
      }
      return false
    }
    busy = true
    stopped = false
    for p in previews.values where !p.editing { p.window?.orderOut(nil) }
    return true
  }
  func finish(_ image: CGImage? = nil, _ note: String = "撮影しました", scale: CGFloat? = nil) {
    busy = false
    if let escape {
      UnregisterEventHotKey(escape)
      self.escape = nil
    }
    item.button?.title = ""
    for p in previews.values where !p.editing { p.window?.orderFrontRegardless() }
    guard let image else { return }
    let id = UUID()
    let p = Preview(
      image,
      scale: scale ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?
        .backingScaleFactor ?? 1, note: note)
    previews[id] = p
    p.closed = { [weak self] in self?.previews[id] = nil }
  }
  @objc func snap() {
    guard begin() else { return }
    Task {
      while NSEvent.modifierFlags.contains(.control) && !stopped {
        try? await Task.sleep(for: .milliseconds(30))
      }
      if stopped {
        finish()
        return
      }
      finish(await capture(["-i", "-s"]))
    }
  }
  @objc func stop() {
    stopped = true
    if !panels.isEmpty {
      dismiss()
      finish()
    }
  }
  func dismiss() {
    panels.forEach { $0.orderOut(nil) }
    panels.removeAll()
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.item(withTag: 101)?.title =
      "画面収録（" + (CGPreflightScreenCaptureAccess() ? "許可済み" : "未許可") + "）…"
    menu.item(withTag: 102)?.title =
      "アクセシビリティ（" + (CGPreflightPostEventAccess() ? "許可済み" : "未許可") + "）…"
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
    guard begin() else { return }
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
      let hint = NSTextField(labelWithString: "  スクロールする場所をクリック    •    Esc で終了  ")
      hint.font = .boldSystemFont(ofSize: 17)
      hint.textColor = .white
      hint.backgroundColor = .black
      hint.drawsBackground = true
      hint.sizeToFit()
      hint.setFrameOrigin(
        NSPoint(x: v.bounds.midX - hint.frame.width / 2, y: v.bounds.height - 100))
      v.addSubview(hint)
      v.choose = { [weak self] point in self?.select(point) }
      p.contentView = v
      panels.append(p)
      p.orderFrontRegardless()
    }
  }
  func select(_ point: CGPoint) {
    dismiss()
    guard
      let target = windows().first(where: {
        $0[kCGWindowLayer as String] as? Int == 0 && rect($0).contains(point)
      }),
      let id = target[kCGWindowNumber as String] as? Int
    else {
      finish()
      return
    }
    let frame = rect(target)
    if let pid = target[kCGWindowOwnerPID as String] as? Int32 {
      NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
    Task {
      try? await Task.sleep(for: .milliseconds(300))
      var strip = Strip()
      var scale: CGFloat = 1
      let step = max(1, min(320, Int(frame.height * 0.26)))
      var note = "スクロール撮影"
      func stillSelected() -> Bool {
        guard
          let front = windows().first(where: {
            $0[kCGWindowLayer as String] as? Int == 0 && rect($0).contains(point)
          })
        else { return false }
        return front[kCGWindowNumber as String] as? Int == id && rect(front) == frame
      }
      @MainActor func scroll(lines: Bool) async -> Bool {
        guard stillSelected(), CGPreflightPostEventAccess() else { return false }
        // Smaller deltas keep apps that accelerate large wheel events within the overlap.
        let count = lines ? 1 : 8
        for j in 0..<count {
          if stopped { break }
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
      while strip.pieces.count < 32 {
        item.button?.title = " \(strip.pieces.count+1)  Esc"
        guard let image = await capture(["-o", "-l", String(id)]) else {
          note = "撮影エラー"
          break
        }
        scale = CGFloat(image.width) / frame.width
        strip = await Task.detached { [strip, scale] in
          var copy = strip
          _ = copy.append(image, expected: Int(CGFloat(step) * scale))
          return copy
        }.value
        if stopped {
          note = "停止"
          break
        }
        if !strip.failure.isEmpty {
          note = strip.failure
          if retry == 0 && (note == "移動なし" || note == "重なりを検出できず") {
            retry = 1
            try? await Task.sleep(for: .milliseconds(500))
            continue
          }
          if retry == 1 && note == "移動なし" && !lines {
            retry = 2
            lines = true
          } else {
            if note == "移動なし" && strip.pieces.count > 1 { note = "末尾または移動なし" }
            break
          }
        } else {
          retry = 0
          if strip.pieces.count == 32 {
            note = "枚数上限"
            break
          }
        }
        guard await scroll(lines: lines) else {
          note = "対象または権限の変更"
          break
        }
        try? await Task.sleep(for: .milliseconds(550))
      }
      note += "・\(strip.pieces.count)枚"
      let result = await Task.detached { [strip] in strip.result() }.value
      finish(result, note, scale: scale)
      if result == nil { warn("ウィンドウを撮影できませんでした。") }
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
