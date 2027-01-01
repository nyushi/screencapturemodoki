import AppKit

/// Native monochrome status glyph, matching the Modoki menu-bar family.
enum StatusIcon {
  static let symbol = "camera.viewfinder"
  static let accessibilityLabel = "ScreenCaptureModoki"

  static func image() -> NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
    let symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabel)
      ?? NSImage(systemSymbolName: "camera", accessibilityDescription: accessibilityLabel)
    let image = symbol?.withSymbolConfiguration(configuration)
    image?.isTemplate = true
    return image
  }

  @MainActor static func configure(_ button: NSButton?) {
    button?.image = image()
    button?.imagePosition = .imageOnly
    button?.toolTip = accessibilityLabel
    button?.setAccessibilityLabel(accessibilityLabel)
  }
}
