import Cocoa

/// A native, non-interactive hint: clicks pass through to the window picker.
final class PickerHint: NSVisualEffectView {
  init() {
    super.init(frame: .zero)
    material = .popover
    blendingMode = .withinWindow
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.masksToBounds = true
    let title = NSTextField(labelWithString: "Choose a scrollable window")
    title.font = .systemFont(ofSize: 13, weight: .semibold)
    let cancel = NSTextField(labelWithString: "Esc to cancel")
    cancel.font = .systemFont(ofSize: 12)
    cancel.textColor = .secondaryLabelColor
    let stack = NSStackView(views: [title, cancel])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 16
    stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
    addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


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
  static let maxMarks = 2_048
  static let maxTextBytes = 16_384
  var marks = [Mark]()
  var draft: Mark?
  private(set) var revision = 0
  let tools = NSSegmentedControl(
    labels: ["Line", "Arrow", "Text"], trackingMode: .selectOne, target: nil, action: nil)
  let ink = NSColorWell()
  init(_ image: CGImage, scale: CGFloat) {
    source = image
    let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    picture = NSImage(cgImage: image, size: size)
    super.init(frame: CGRect(origin: .zero, size: size))
    tools.selectedSegment = 1
    tools.setAccessibilityLabel("Annotation tool")
    tools.setToolTip("Draw a line", forSegment: 0)
    tools.setToolTip("Draw an arrow", forSegment: 1)
    tools.setToolTip("Add text", forSegment: 2)
    ink.toolTip = "Annotation color"
    ink.setAccessibilityLabel("Annotation color")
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
      alert.messageText = "Add Text"
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
      alert.accessoryView = field
      alert.addButton(withTitle: "Add")
      alert.addButton(withTitle: "Cancel")
      alert.window.initialFirstResponder = field
      if alert.runModal() == .alertFirstButtonReturn && !field.stringValue.isEmpty {
        m.text = field.stringValue
        if !appendMark(m) {
          let limit = NSAlert()
          limit.messageText = "Annotation Limit"
          limit.informativeText = "Undo an annotation or use shorter text before adding another."
          limit.runModal()
        }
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
    if m.from != m.to && !appendMark(m) { NSSound.beep() }
    draft = nil
    needsDisplay = true
  }
  @discardableResult
  func appendMark(_ mark: Mark) -> Bool {
    guard marks.count < Self.maxMarks, mark.text.utf8.count <= Self.maxTextBytes else { return false }
    marks.append(mark)
    revision &+= 1
    needsDisplay = true
    return true
  }
  @objc func undoMark() {
    if marks.popLast() != nil { revision &+= 1 }
    needsDisplay = true
  }
  func rendered() -> CGImage? {
    if marks.isEmpty { return source }
    guard CaptureBudget.bytes(source) != nil, bounds.width > 0, bounds.height > 0,
      let c = bitmap(source.width, source.height)
    else { return nil }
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
  let estimatedBytes: Int
  private let workGate: WorkGate
  private var didClose = false
  var editing = false
  var closed: (() -> Void)?
  private let present: Bool
  init(_ image: CGImage, scale: CGFloat, note: String, present: Bool = true,
       estimatedBytes: Int? = nil, workGate: WorkGate? = nil) {
    self.present = present
    self.estimatedBytes = estimatedBytes ?? CaptureBudget.previewBytes(image) ?? Int.max
    self.workGate = workGate ?? WorkGate()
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
    let copy = button("Copy", "doc.on.doc", self, #selector(copyImage))
    copy.keyEquivalent = "\r"
    copy.toolTip = "Copy to Clipboard (Return)"
    let edit = button("Edit", "pencil.tip", self, #selector(editImage))
    edit.toolTip = "Annotate Screenshot"
    let dimensions = NSTextField(labelWithString: "\(image.width) × \(image.height)")
    dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    dimensions.textColor = .secondaryLabelColor
    dimensions.toolTip = "Image size in pixels"
    dimensions.setAccessibilityLabel("Image size in pixels: \(image.width) by \(image.height)")
    layout(thumb, leading: [dimensions], trailing: [edit, copy])
    let cursor = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main!
    w.setFrameOrigin(
      previewOrigin(cursor: cursor, size: w.frame.size, visibleFrame: screen.visibleFrame))
    if present { w.orderFrontRegardless() }
  }
  required init?(coder: NSCoder) { fatalError() }
  func windowWillClose(_ notification: Notification) {
    didClose = true
    closed?()
  }
  func layout(_ view: NSView, leading: [NSView], trailing: [NSView], toolbarAtTop: Bool = false) {
    let root = NSView()
    window!.contentView = root
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
    let bar = NSStackView(views: leading + [spacer] + trailing)
    bar.orientation = .horizontal
    bar.alignment = .centerY
    bar.spacing = 8
    for v in [view, bar] {
      root.addSubview(v)
      v.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
    ])
    if toolbarAtTop {
      let separator = NSBox()
      separator.boxType = .separator
      root.addSubview(separator)
      separator.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 9),
        separator.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 9),
        separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        view.topAnchor.constraint(equalTo: separator.bottomAnchor),
        view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])
    } else {
      NSLayoutConstraint.activate([
        bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        view.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
        view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
        view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        view.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -10),
      ])
    }
  }
  @objc func editImage() {
    guard let w = window else { return }
    editing = true
    w.styleMask.insert(.resizable)
    w.level = .normal
    w.title = "Edit Screenshot"
    w.contentMinSize = NSSize(width: 460, height: 240)
    let area = w.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
    w.setContentSize(
      NSSize(
        width: min(area.width * 0.88, max(620, canvas.frame.width + 44)),
        height: min(area.height * 0.85, max(340, canvas.frame.height + 92))))
    w.center()
    let scroll = NSScrollView()
    scroll.borderType = .noBorder
    scroll.backgroundColor = .underPageBackgroundColor
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = canvas
    scroll.allowsMagnification = true
    scroll.minMagnification = 0.05
    scroll.maxMagnification = 8
    let undo = button("Undo", "arrow.uturn.backward", canvas, #selector(Canvas.undoMark))
    undo.keyEquivalent = "z"
    undo.toolTip = "Undo Annotation (⌘Z)"
    let copy = button("Copy", "doc.on.doc", self, #selector(copyImage))
    copy.keyEquivalent = "c"
    copy.toolTip = "Copy Annotated Screenshot (⌘C)"
    layout(scroll, leading: [canvas.tools, canvas.ink], trailing: [undo, copy], toolbarAtTop: true)
    w.contentView?.layoutSubtreeIfNeeded()
    scroll.magnification = min(1, scroll.contentSize.width / canvas.frame.width)
    canvas.scroll(NSPoint(x: 0, y: max(0, canvas.frame.height - scroll.documentVisibleRect.height)))
    if present {
      NSApp.activate()
      w.makeKeyAndOrderFront(nil)
    }
  }
  @objc func copyImage() {
    // Only one large capture or encoding operation may overlap the retained previews.
    guard workGate.acquire() else { NSSound.beep(); return }
    guard let image = canvas.rendered() else {
      workGate.release()
      NSSound.beep()
      return
    }
    let gate = workGate
    let revision = canvas.revision
    let wasEditing = editing
    Task { [weak self, gate, image] in
      defer { gate.release() }
      let png = await Task.detached { encodePNG(image) }.value
      // Closing an editor while encoding must not later overwrite the clipboard.
      guard let self, !self.didClose else { return }
      // A late encode result must not discard new edits or a newly opened editor.
      guard self.canvas.revision == revision, self.canvas.draft == nil,
        self.editing == wasEditing
      else {
        let alert = NSAlert()
        alert.messageText = "Screenshot Changed"
        alert.informativeText = "Copy again to include your latest edits. The screenshot remains open."
        alert.runModal()
        return
      }
      guard let png else {
        let alert = NSAlert()
        alert.messageText = "Copy Failed"
        alert.informativeText = "The image could not be encoded within the memory limit. The screenshot remains open."
        alert.runModal()
        return
      }
      let board = NSPasteboard.general
      board.clearContents()
      if board.setData(png, forType: .png) { self.close() } else { NSSound.beep() }
    }
  }
}
