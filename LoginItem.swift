import Cocoa
import ServiceManagement

/// Only the menu's explicit action can change the system-managed login item.
/// Inject the service operations to test the UI without touching login settings.
@MainActor struct LoginItem {
  let status: () -> SMAppService.Status
  let register: () throws -> Void
  let unregister: () throws -> Void
  let openSettings: () -> Void

  static func live() -> LoginItem {
    let service = SMAppService.mainApp
    return LoginItem(
      status: { service.status },
      register: { try service.register() },
      unregister: { try service.unregister() },
      openSettings: { SMAppService.openSystemSettingsLoginItems() })
  }

  func update(_ item: NSMenuItem) {
    let current = status()
    item.title = "Launch at Login"
    item.state = .off
    item.toolTip = nil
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
      item.title = "Launch at Login (Unavailable)"
      item.toolTip = "The login item is unavailable. Try opening the installed app."
    @unknown default:
      item.title = "Launch at Login (Unavailable)"
    }
  }

  func toggle(_ item: NSMenuItem, onError: (String) -> Void) {
    defer { update(item) }
    do {
      switch status() {
      case .enabled:
        try unregister()
      case .notRegistered:
        try register()
        if status() == .requiresApproval {
          openSettings()
        }
      case .requiresApproval:
        openSettings()
      case .notFound:
        onError("The login item is unavailable. Open the installed app and try again.")
      @unknown default:
        onError("macOS returned an unknown login item status.")
      }
    } catch {
      let settings = status() == .requiresApproval
        ? "\nAllow this app in System Settings > General > Login Items & Extensions."
        : ""
      onError(error.localizedDescription + settings)
    }
  }
}
