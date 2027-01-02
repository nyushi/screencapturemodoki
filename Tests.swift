import Cocoa
import ServiceManagement

@main struct Tests {
  static func frame(_ offset: Int, _ height: Int = 480) -> CGImage {
    let c = bitmap(128, height)!
    for y in 0..<height {
      let i = y < 56 || y >= height - 28 ? 0 : y + offset
      c.setFillColor(
        red: CGFloat((i * 71) % 253) / 255, green: CGFloat((i * i) % 251) / 255, blue: 0, alpha: 1)
      c.fill(CGRect(x: 0, y: height - y - 1, width: 128, height: 1))
    }
    return c.makeImage()!
  }
  static func sidebar(_ offset: Int) -> CGImage {
    let c = bitmap(128, 480)!
    c.draw(frame(offset), in: CGRect(x: 0, y: 0, width: 128, height: 480))
    c.draw(frame(0), in: CGRect(x: 0, y: 0, width: 56, height: 480))
    return c.makeImage()!
  }
  static func article(_ offset: Int) -> CGImage {
    let c = bitmap(900, 620)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 900, height: 620))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    for i in 0..<24 {
      "固定メニュー  \(i)".draw(
        at: CGPoint(x: 10, y: i * 25), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
    }
    c.clip(to: CGRect(x: 240, y: 40, width: 650, height: 520))
    for i in 0..<80 {
      let body = String(repeating: "本文のスクロール", count: 1 + i * 7 % 4)
      "\(i)  \(body)".draw(
        at: CGPoint(x: 250, y: 530 + offset - i * 31),
        withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
    }
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()!
  }
  static func checkCaptureLifetime() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    let original = frame(121)
    try encodePNG(original)!.write(to: file, options: .withoutOverwriting)
    let result = await Task.detached { readCapture(file, previewAllowance: nil) }.value
    try FileManager.default.removeItem(at: file)
    let loaded = try result.get()
    let expected = Rows(original)!.pixels
    precondition(Rows(loaded.image)!.pixels == expected)
    let png = await Task.detached { encodePNG(loaded.image) }.value
    guard let png, let source = CGImageSourceCreateWithData(png as CFData, nil),
      let copy = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { preconditionFailure("Could not encode screenshot after temporary file removal") }
    precondition(Rows(copy)!.pixels == expected)
    print("OK: screenshot and copied PNG survive temporary file removal")
  }
  @MainActor static func main() async throws {
    try await checkCaptureLifetime()
    // Inject permission state; never request real macOS permissions in tests.
    var granted = false, callbackCount = 0
    var ready = false
    let permission = AccessibilityPermissionWindow(
      appName: "ScreenCaptureModoki", purpose: "Test", isGranted: { granted },
      onGranted: { callbackCount += 1; return ready },
      openSettings: { false }, revealInFinder: {})
    precondition(!permission.refresh() && callbackCount == 0)
    granted = true
    precondition(!permission.refresh() && callbackCount == 1)
    ready = true
    precondition(permission.refresh() && callbackCount == 2)
    precondition(permission.refresh() && callbackCount == 2)
    granted = false
    precondition(!permission.refresh() && callbackCount == 2)
    granted = true
    precondition(permission.refresh() && callbackCount == 3)
    print("OK: accessibility permission state and retry without TCC")
    var mockNow = ContinuousClock.now
    var mockGranted = false
    let monitor = AccessibilityPermissionWindow(
      appName: "Test", purpose: "Test", isGranted: { mockGranted },
      openSettings: { false }, revealInFinder: {}, now: { mockNow })
    monitor.startMonitoring()
    precondition(monitor.isMonitoring)
    monitor.close()
    precondition(!monitor.isMonitoring)
    monitor.startMonitoring()
    precondition(monitor.isMonitoring)
    mockNow = mockNow.advanced(by: .seconds(121))
    monitor.monitoringTick()
    precondition(!monitor.isMonitoring)
    monitor.startMonitoring()
    mockGranted = true
    precondition(monitor.refresh() && !monitor.isMonitoring)
    print("OK: permission monitor stops on dismissal, timeout and success")

    // Harmless local subprocesses test the actual async wait/stop path; no capture, TCC or login actions.
    let sleepURL = URL(fileURLWithPath: "/bin/sleep")
    let cancelledSession = CaptureSession()
    let runner = Task { await cancelledSession.run(sleepURL, arguments: ["10"], timeout: .seconds(3)) }
    try? await Task.sleep(for: .milliseconds(100))
    let started = ContinuousClock.now
    cancelledSession.stop(.user)
    let cancelledResult = await runner.value
    precondition(!cancelledResult && cancelledSession.cancellation.reason == .user)
    precondition(started.duration(to: .now) < .seconds(3))
    let timeoutSession = CaptureSession()
    let timedOut = await timeoutSession.run(sleepURL, arguments: ["10"], timeout: .milliseconds(100))
    precondition(!timedOut && timeoutSession.cancellation.reason == .timedOut)
    let missing = CaptureSession()
    let missingResult = await missing.run(URL(fileURLWithPath: "/nonexistent-modoki-process"),
                                          arguments: [], timeout: .seconds(1))
    precondition(!missingResult)
    print("OK: asynchronous subprocess cancellation, timeout and launch failure")

    for display in [
      CGRect(x: 0, y: 70, width: 1440, height: 800),
      CGRect(x: -1280, y: -300, width: 1280, height: 720),
    ] {
      let size = CGSize(width: 330, height: 262)
      for x in [display.minX, display.midX, display.maxX - 1] {
        for y in [display.minY, display.midY, display.maxY - 1] {
          let cursor = CGPoint(x: x, y: y)
          let origin = previewOrigin(cursor: cursor, size: size, visibleFrame: display)
          let frame = CGRect(origin: origin, size: size)
          precondition(display.contains(frame) && !frame.contains(cursor))
        }
      }
    }
    print("OK: popup placement")
    if CommandLine.arguments.contains("--window-test") {
      _ = NSApplication.shared
      // Login item tests use injected operations; never touch the user's system settings.
      var loginStatus: SMAppService.Status = .notRegistered
      var statusAfterRegister: SMAppService.Status = .enabled
      var registerCount = 0, unregisterCount = 0, openSettingsCount = 0
      var registerError = false, unregisterError = false
      var errors = [String]()
      struct MockError: LocalizedError {
        var errorDescription: String? { "Mock change failed" }
      }
      let login = LoginItem(
        status: { loginStatus },
        register: {
          registerCount += 1
          if registerError { throw MockError() }
          loginStatus = statusAfterRegister
        },
        unregister: {
          unregisterCount += 1
          if unregisterError { throw MockError() }
          loginStatus = .notRegistered
        },
        openSettings: { openSettingsCount += 1 })
      let loginMenu = NSMenuItem(title: "", action: nil, keyEquivalent: "")
      login.update(loginMenu)
      precondition(loginMenu.title == "Launch at Login" && loginMenu.state == .off)
      precondition(registerCount == 0 && unregisterCount == 0 && openSettingsCount == 0)
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .on && registerCount == 1 && errors.isEmpty)
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .off && unregisterCount == 1 && errors.isEmpty)
      statusAfterRegister = .requiresApproval
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .mixed && loginMenu.title.contains("Approval Required"))
      precondition(registerCount == 2 && openSettingsCount == 1 && errors.isEmpty)
      login.toggle(loginMenu) { errors.append($0) }
      precondition(registerCount == 2 && unregisterCount == 1 && openSettingsCount == 2)
      // External changes are reflected on the next menu refresh without changing the service.
      loginStatus = .enabled
      login.update(loginMenu)
      precondition(loginMenu.state == .on && loginMenu.title == "Launch at Login")
      unregisterError = true
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .on && unregisterCount == 2 && errors.count == 1)
      precondition(errors.last?.contains("Mock change failed") == true)
      loginStatus = .notRegistered
      registerError = true
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .off && registerCount == 3 && errors.count == 2)
      loginStatus = .notFound
      login.update(loginMenu)
      precondition(loginMenu.state == .off && loginMenu.title.contains("Retry"))
      login.toggle(loginMenu) { errors.append($0) }
      precondition(registerCount == 4 && unregisterCount == 2 && openSettingsCount == 2)
      precondition(errors.count == 3)
      registerError = false
      unregisterError = false
      statusAfterRegister = .enabled
      login.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.state == .on && registerCount == 5)
      login.toggle(loginMenu, repair: true) { errors.append($0) }
      precondition(loginMenu.state == .on && unregisterCount == 3 && registerCount == 6)
      loginStatus = .notRegistered
      login.toggle(loginMenu, repair: true) { errors.append($0) }
      precondition(registerCount == 6 && unregisterCount == 3)
      statusAfterRegister = .notRegistered
      login.toggle(loginMenu) { errors.append($0) }
      precondition(errors.count == 4 && loginMenu.state == .off)
      let installed = URL(fileURLWithPath: "/Applications/ScreenCaptureModoki.app", isDirectory: true)
      precondition(LoginItem.installationIssue(for: installed, installed: installed) == nil)
      var duplicate = login
      duplicate.installationIssue = LoginItem.installationIssue(
        for: URL(fileURLWithPath: "/tmp/ScreenCaptureModoki.app"), installed: installed)
      duplicate.toggle(loginMenu) { errors.append($0) }
      precondition(loginMenu.title.contains("Open Installed App") && registerCount == 7 && errors.count == 5)
      precondition(LoginItem.installationIssue(for: URL(fileURLWithPath: "/tmp/AppTranslocation/a.app"), installed: nil) != nil)
      print("OK: login repair, duplicate copy, stale menu, retry and silent registration failure")
      print("OK: login item opt-in, state refresh, approval, unavailable and error paths without system changes")
      let icon = StatusIcon.image()!
      precondition(NSImage(systemSymbolName: StatusIcon.symbol, accessibilityDescription: nil) != nil)
      precondition(icon.isTemplate && icon.size.width > 0 && icon.size.width <= 24)
      let statusButton = NSButton()
      StatusIcon.configure(statusButton)
      precondition(statusButton.image?.isTemplate == true && statusButton.imagePosition == .imageOnly)
      precondition(statusButton.toolTip == StatusIcon.accessibilityLabel)
      precondition(statusButton.accessibilityLabel() == StatusIcon.accessibilityLabel)
      print("OK: native monochrome menu-bar icon and accessibility label")
      let preview = Preview(frame(0), scale: 1, note: "Screenshot", present: false)
      var closed = false
      preview.closed = { closed = true }
      let panel = preview.window!
      func assertToolbarFits(_ expectedTitles: [String]) {
        let root = panel.contentView!
        root.layoutSubtreeIfNeeded()
        let bar = root.subviews.compactMap { $0 as? NSStackView }.first!
        bar.layoutSubtreeIfNeeded()
        let buttons = bar.arrangedSubviews.compactMap { $0 as? NSButton }
        precondition(buttons.map(\.title) == expectedTitles)
        for control in bar.arrangedSubviews where control is NSControl {
          let frame = bar.convert(control.alignmentRect(forFrame: control.frame), from: control.superview)
          precondition(bar.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(type(of: control)) \(frame) outside toolbar \(bar.bounds)")
          precondition(control.frame.width + 1 >= control.fittingSize.width, "\(type(of: control)) \(control.frame.width) < \(control.fittingSize.width)")
        }
        precondition(!root.hasAmbiguousLayout)
      }
      for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
        panel.appearance = NSAppearance(named: appearanceName)
        assertToolbarFits(["Edit", "Copy"])
      }
      preview.editImage()
      panel.setContentSize(panel.contentMinSize)
      for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
        panel.appearance = NSAppearance(named: appearanceName)
        assertToolbarFits(["Undo", "Copy"])
      }
      print("OK: native preview and editor controls fit in light/dark at minimum size")
      let overlay = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 600))
      let hint = PickerHint()
      overlay.addSubview(hint)
      hint.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        hint.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
        hint.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 56),
      ])
      for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
        overlay.appearance = NSAppearance(named: appearanceName)
        overlay.layoutSubtreeIfNeeded()
        let stack = hint.subviews.compactMap { $0 as? NSStackView }.first!
        precondition(hint.frame.width > 100 && hint.frame.height > 20)
        precondition(overlay.bounds.contains(hint.frame))
        precondition(hint.hitTest(CGPoint(x: hint.frame.midX, y: hint.frame.midY)) == nil)
        precondition(!stack.hasAmbiguousLayout && !hint.hasAmbiguousLayout)
      }
      print("OK: native picker hint fits and passes through clicks")
      let key = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!
      precondition(panel.performKeyEquivalent(with: key) && closed && !panel.isVisible)
      print("OK: Cmd-W")
    }
    var page = Strip()
    for offset in [0, 161, 322, 379] {
      let accepted = page.append(article(offset), expected: 161)
      print(offset, accepted, page.height, page.failure)
      precondition(accepted && page.height == 620 + offset)
    }

    let motion = Rows(sidebar(0))!.motion(to: Rows(sidebar(130))!, expected: 130)
    precondition(motion?.shift == 130)
    print("OK: fixed sidebar")

    var strip = Strip()
    for offset in [0, 170, 340, 377] {
      precondition(strip.append(frame(offset), expected: 170))
    }
    precondition(!strip.append(frame(377), expected: 170))
    precondition(strip.failure == "No Movement")
    let result = strip.result()!
    precondition(result.height == 857)
    precondition(Rows(result)!.pixels == Rows(frame(0, 857))!.pixels)
    let canvas = Canvas(result, scale: 2)
    for tool in 0...2 {
      canvas.marks.append(
        Mark(
          tool: tool, from: CGPoint(x: 4, y: 30 + tool * 50), color: .red,
          to: CGPoint(x: 55, y: 50 + tool * 50), text: "文字"))
      let rendered = canvas.rendered()!
      precondition(rendered.width == 128 && rendered.height == 857)
      precondition(Rows(rendered)!.pixels != Rows(result)!.pixels)
      canvas.undoMark()
      precondition(canvas.marks.isEmpty)
    }
    print("OK: annotations, undo, resolution")
    print("OK: fixed header/footer, partial scroll, duplicate frame, pixel comparison")

    precondition(CaptureBudget.bytes(width: 3840, height: 2160) == 33_177_600)
    precondition(CaptureBudget.bytes(width: Int.max, height: 2) == nil)
    precondition(CaptureBudget.bytes(width: 32769, height: 1) == nil)
    precondition(CaptureBudget.bytes(width: 8192, height: 8192) == nil)
    precondition(CaptureBudget.remainingPreviewBytes(Array(repeating: 1, count: 8)) == nil)
    precondition(CaptureBudget.remainingPreviewBytes([CaptureBudget.maxPreviewBytes]) == nil)
    precondition(CaptureBudget.remainingPreviewBytes([100]) == CaptureBudget.maxPreviewBytes - 100)
    let gate = WorkGate()
    precondition(gate.acquire() && !gate.acquire())
    gate.release()
    precondition(gate.acquire())
    gate.release()

    let source = frame(0)
    let raw = CaptureBudget.bytes(source)!
    var limited = Strip(previewAllowance: raw * 2 - 1)
    precondition(!limited.append(source, expected: 100) && limited.pieces.isEmpty)
    var partial = Strip(previewAllowance: raw * 2 + 100)
    precondition(partial.append(source, expected: 170))
    precondition(!partial.append(frame(170), expected: 170))
    precondition(partial.failure == "Image Size Limit" && partial.height == source.height && partial.pieces.count == 1)
    precondition(!partial.append(frame(170), expected: 170, cancelled: { true }))
    precondition(partial.failure == "Stopped" && partial.pieces.count == 1)
    var checks = 0
    let cancelledMotion = Rows(source)!.motion(to: Rows(frame(170))!, expected: 170, cancelled: {
      checks += 1
      return checks > 100
    })
    precondition(cancelledMotion == nil && checks > 100)
    let crop = CaptureBudget.independentCopy(source, cropping: CGRect(x: 0, y: 0, width: 128, height: 12))!
    precondition(crop.width == 128 && crop.height == 12 && crop.bytesPerRow == 512)
    precondition(CFDataGetLength(crop.dataProvider!.data!) == 128 * 12 * 4)
    print("OK: image and preview budgets, partial result, independent crop backing and motion cancellation")

    let png = encodePNG(source)!
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    try! png.write(to: temporary)
    defer { try? FileManager.default.removeItem(at: temporary) }
    guard case .success(let loaded) = readCapture(temporary, previewAllowance: nil) else {
      preconditionFailure("PNG decode failed")
    }
    precondition(loaded.image.width == source.width && loaded.image.height == source.height)
    precondition(Rows(loaded.image)!.pixels == Rows(source)!.pixels)
    guard case .failure(.memoryLimit) = readCapture(temporary, previewAllowance: 1) else {
      preconditionFailure("Oversized preview must be rejected before decode")
    }
    let note = Mark(tool: 0, from: .zero, color: .red, to: CGPoint(x: 1, y: 1))
    let annotationCanvas = Canvas(source, scale: 1)
    for _ in 0..<Canvas.maxMarks { precondition(annotationCanvas.appendMark(note)) }
    let originalRevision = annotationCanvas.revision
    precondition(!annotationCanvas.appendMark(note) && annotationCanvas.revision == originalRevision)
    annotationCanvas.undoMark()
    precondition(annotationCanvas.revision != originalRevision)
    var long = note
    long.text = String(repeating: "x", count: Canvas.maxTextBytes + 1)
    precondition(!annotationCanvas.appendMark(long))
    print("OK: PNG encode/decode, before-decode budget, annotation bounds and work serialization")
  }
}
