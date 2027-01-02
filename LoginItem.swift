import Cocoa
import ServiceManagement

/// Only the menu's explicit action can change the system-managed login item.
/// Inject the service operations to test the UI without touching login settings.
@MainActor struct LoginItem {
  let status: () -> SMAppService.Status
  let register: () throws -> Void
  let unregister: () throws -> Void
  let openSettings: () -> Void

  var installationIssue: String? = nil

  static func installationIssue(for bundle: URL, installed: URL?) -> String? {
    if bundle.pathComponents.contains("AppTranslocation") {
      return "Move ScreenCaptureModoki to Applications and open it there before enabling Launch at Login."
    }
    guard let installed, installed.resolvingSymlinksInPath() != bundle.resolvingSymlinksInPath()
    else { return nil }
    return "Another copy is installed. Quit this copy and open " + installed.path + " to configure Launch at Login."
  }

  static func live() -> LoginItem {
    let installed = ["/Applications", NSHomeDirectory() + "/Applications"]
      .map { URL(fileURLWithPath: $0).appendingPathComponent("ScreenCaptureModoki.app", isDirectory: true) }
      .first { Bundle(url: $0)?.bundleIdentifier == Bundle.main.bundleIdentifier }
    return LoginItem(
      status: { SMAppService.mainApp.status },
      register: { try SMAppService.mainApp.register() },
      unregister: { try SMAppService.mainApp.unregister() },
      openSettings: { SMAppService.openSystemSettingsLoginItems() },
      installationIssue: installationIssue(for: Bundle.main.bundleURL, installed: installed))
  }

  func update(_ item: NSMenuItem) {
    let current = status()
    item.title = "Launch at Login"
    item.state = .off
    item.toolTip = nil
    if let installationIssue {
      item.title = "Launch at Login (Open Installed App)…"
      item.toolTip = installationIssue
      return
    }
    switch current {
    case .enabled:
      item.state = .on
    case .notRegistered:
      break
    case .requiresApproval:
      item.title = "Launch at Login (Approval Required)…"
      item.state = .mixed
      item.toolTip = "Open System Settings > General > Login Items & Extensions to allow this app."
    case .notFound:
      item.title = "Launch at Login (Retry)…"
    @unknown default:
      item.title = "Launch at Login (Unavailable)"
    }
  }

  func toggle(_ item: NSMenuItem, repair: Bool = false, onError: (String) -> Void) {
    defer { update(item) }
    if let installationIssue { onError(installationIssue); return }
    do {
      let current = status()
      // A stale menu must never turn a disabled item back on via Repair.
      if repair && current != .enabled {
        if current == .requiresApproval { openSettings() }
        return
      }
      switch current {
      case .enabled:
        try unregister()
        guard status() != .enabled else {
          onError("macOS has not removed the previous login item. Check Login Items in System Settings.")
          return
        }
        if !repair { return }
      case .notRegistered, .notFound:
        break
      case .requiresApproval:
        openSettings()
        return
      @unknown default:
        onError("macOS returned an unknown login item status.")
        return
      }
      if status() == .requiresApproval { openSettings(); return }
      try register()
      switch status() {
      case .enabled: break
      case .requiresApproval: openSettings()
      default:
        onError("macOS did not enable this login item. Open the installed copy in Applications and retry Launch at Login.")
      }
    } catch {
      if status() == .requiresApproval { openSettings(); return }
      onError(error.localizedDescription + "\nCheck Login Items in System Settings and retry Launch at Login.")
    }
  }
}
