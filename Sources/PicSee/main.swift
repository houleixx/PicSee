import AppKit

let application = NSApplication.shared
SidebarWindowPreference(defaults: .standard).registerDefaults()
let delegate = AppDelegate()

application.delegate = delegate
delegate.configureDockIcon(for: application)
application.run()
