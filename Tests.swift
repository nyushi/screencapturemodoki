import Cocoa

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
  @MainActor static func main() {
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
  }
}
