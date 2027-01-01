import Cocoa

func button(_ title: String, _ icon: String, _ target: AnyObject, _ action: Selector) -> NSButton {
  let b = NSButton(title: title, target: target, action: action)
  b.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
  b.imagePosition = .imageLeading
  b.bezelStyle = .rounded
  return b
}

struct Mark {
  let tool: Int, from: CGPoint, color: NSColor
  var to: CGPoint
  var text = ""
  func draw() {
    color.set()
    if tool == 2 {
      text.draw(
        at: from,
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 24), .foregroundColor: color])
      return
    }
    let p = NSBezierPath()
    p.lineWidth = 4
    p.lineCapStyle = .round
    p.move(to: from)
    p.line(to: to)
    if tool == 1 {
      let angle = atan2(to.y - from.y, to.x - from.x)
      let length = min(19, hypot(to.x - from.x, to.y - from.y) * 0.5)
      for a in [angle - 0.48, angle + 0.48] {
        p.move(to: to)
        p.line(to: CGPoint(x: to.x - length * cos(a), y: to.y - length * sin(a)))
      }
    }
    p.stroke()
  }
}

final class Canvas: NSView {
  let source: CGImage
  let picture: NSImage
  var marks = [Mark]()
  var draft: Mark?
  let tools = NSSegmentedControl(
    labels: ["直線", "矢印", "文字"], trackingMode: .selectOne, target: nil, action: nil)
  let ink = NSColorWell()
  init(_ image: CGImage, scale: CGFloat) {
    source = image
    let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    picture = NSImage(cgImage: image, size: size)
    super.init(frame: CGRect(origin: .zero, size: size))
    tools.selectedSegment = 1
    ink.color = .systemRed
    ink.widthAnchor.constraint(equalToConstant: 44).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    picture.draw(in: bounds)
    marks.forEach { $0.draw() }
    draft?.draw()
  }
  override func mouseDown(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    var m = Mark(tool: tools.selectedSegment, from: pt, color: ink.color, to: pt)
    if m.tool == 2 {
      let alert = NSAlert()
      alert.messageText = "文字を追加"
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
      alert.accessoryView = field
      alert.addButton(withTitle: "追加")
      alert.addButton(withTitle: "キャンセル")
      alert.window.initialFirstResponder = field
      if alert.runModal() == .alertFirstButtonReturn && !field.stringValue.isEmpty {
        m.text = field.stringValue
        marks.append(m)
        needsDisplay = true
      }
    } else {
      draft = m
    }
  }
  override func mouseDragged(with event: NSEvent) {
    draft?.to = convert(event.locationInWindow, from: nil)
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    guard var m = draft else { return }
    m.to = convert(event.locationInWindow, from: nil)
    if m.from != m.to { marks.append(m) }
    draft = nil
    needsDisplay = true
  }
  @objc func undoMark() {
    _ = marks.popLast()
    needsDisplay = true
  }
  func rendered() -> CGImage? {
    if marks.isEmpty { return source }
    guard let c = bitmap(source.width, source.height) else { return nil }
    c.scaleBy(x: CGFloat(source.width) / bounds.width, y: CGFloat(source.height) / bounds.height)
    c.draw(source, in: bounds)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    marks.forEach { $0.draw() }
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()
  }
}

func previewOrigin(cursor: CGPoint, size: CGSize, visibleFrame: CGRect) -> CGPoint {
  let area = visibleFrame.insetBy(dx: 8, dy: 8)
  let gap: CGFloat = 16
  // Prefer placing the bottom toolbar near the pointer.
  let x = cursor.x + gap + size.width <= area.maxX ? cursor.x + gap : cursor.x - gap - size.width
  let y = cursor.y + gap + size.height <= area.maxY ? cursor.y + gap : cursor.y - gap - size.height
  return CGPoint(
    x: max(area.minX, min(x, area.maxX - size.width)),
    y: max(area.minY, min(y, area.maxY - size.height)))
}

final class PreviewPanel: NSPanel {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if (windowController as? Preview)?.editing == true,
      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "w"
    {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

final class Preview: NSWindowController, NSWindowDelegate {
  let canvas: Canvas
  var editing = false
  var closed: (() -> Void)?
  init(_ image: CGImage, scale: CGFloat, note: String) {
    canvas = Canvas(image, scale: scale)
    let w = PreviewPanel(
      contentRect: NSRect(x: 0, y: 0, width: 330, height: 234), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    super.init(window: w)
    w.delegate = self
    w.hidesOnDeactivate = false
    w.level = .floating
    w.title = note
    let thumb = NSImageView(image: canvas.picture)
    thumb.imageScaling = .scaleProportionallyUpOrDown
    thumb.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    thumb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let copy = button("コピー", "doc.on.doc", self, #selector(copyImage))
    copy.keyEquivalent = "\r"
    layout(thumb, [button("編集", "pencil.tip", self, #selector(editImage)), copy])
    let cursor = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main!
    w.setFrameOrigin(
      previewOrigin(cursor: cursor, size: w.frame.size, visibleFrame: screen.visibleFrame))
    w.orderFrontRegardless()
  }
  required init?(coder: NSCoder) { fatalError() }
  func windowWillClose(_ notification: Notification) { closed?() }
  func layout(_ view: NSView, _ controls: [NSView]) {
    let root = NSView()
    window!.contentView = root
    let bar = NSStackView(views: controls)
    for v in [view, bar] {
      root.addSubview(v)
      v.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      bar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
      view.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
      view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      view.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -10),
    ])
  }
  @objc func editImage() {
    guard let w = window else { return }
    editing = true
    w.styleMask.insert(.resizable)
    w.level = .normal
    w.title = "スクリーンショットを編集"
    w.contentMinSize = NSSize(width: 570, height: 240)
    let area = w.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
    w.setContentSize(
      NSSize(
        width: min(area.width * 0.88, max(620, canvas.frame.width + 44)),
        height: min(area.height * 0.85, max(340, canvas.frame.height + 92))))
    w.center()
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = canvas
    scroll.allowsMagnification = true
    scroll.minMagnification = 0.05
    scroll.maxMagnification = 8
    let undo = button("元に戻す", "arrow.uturn.backward", canvas, #selector(Canvas.undoMark))
    undo.keyEquivalent = "z"
    let copy = button("編集結果をコピー", "doc.on.doc", self, #selector(copyImage))
    copy.keyEquivalent = "c"
    layout(scroll, [canvas.tools, canvas.ink, undo, copy])
    w.contentView?.layoutSubtreeIfNeeded()
    scroll.magnification = min(1, scroll.contentSize.width / canvas.frame.width)
    canvas.scroll(NSPoint(x: 0, y: max(0, canvas.frame.height - scroll.documentVisibleRect.height)))
    NSApp.activate()
    w.makeKeyAndOrderFront(nil)
  }
  @objc func copyImage() {
    guard let image = canvas.rendered(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else {
      NSSound.beep()
      return
    }
    let board = NSPasteboard.general
    board.clearContents()
    if board.setData(png, forType: .png) { close() } else { NSSound.beep() }
  }
}
