import AppKit

extension NSWindowController {
    /// Only for an explicit request to open settings or the editor.
    func presentInForeground() {
        guard let window else { return }
        window.collectionBehavior.insert(.moveToActiveSpace)
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)

        guard #available(macOS 14, *) else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let app = NSRunningApplication.current
        guard !app.isActive, !app.activate(options: []), Bundle.main.bundleURL.pathExtension == "app" else { return }

        // Cooperative activation can be declined when leaving accessory mode.
        // Ask Launch Services to activate this instance. Its default reopen
        // event would also open settings when the user requested the editor.
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        config.allowsRunningApplicationSubstitution = false
        config.addsToRecentItems = false
        config.appleEvent = NSAppleEventDescriptor(eventClass: AEEventClass(kAEMiscStandards),
            eventID: AEEventID(kAEActivate), targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
    }
}
