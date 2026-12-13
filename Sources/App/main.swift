import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)  // Dockに出さない（Info.plist の LSUIElement と同じ意味）
app.run()
