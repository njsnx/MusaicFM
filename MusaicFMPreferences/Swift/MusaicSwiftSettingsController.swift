import AppKit
import SwiftUI

/// The Objective-C application delegate only owns this window boundary. SwiftUI
/// and the observable Swift model own the production companion interface.
@MainActor
@objc(MusaicSwiftSettingsController)
public final class MusaicSwiftSettingsController: NSWindowController, NSWindowDelegate {
    let model: MusaicSettingsModel
    private var hasCreatedWindow = false

    @objc public init() {
        model = MusaicSettingsModel()
        super.init(window: nil)
    }

    init(model: MusaicSettingsModel) {
        self.model = model
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use the programmatic settings window.") }

    public override func loadWindow() {
        // init(window: nil) can count as loaded to NSWindowController; own the
        // programmatic construction gate rather than its nib-loading state.
        guard !hasCreatedWindow else { return }
        hasCreatedWindow = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 730),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = String(localized: "MusaicFM Settings")
        window.contentMinSize = NSSize(width: 920, height: 700)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: MusaicSettingsView(model: model))
        self.window = window
        model.onSaved = { [weak self] in
            guard let window = self?.window else { return }
            if let parent = window.sheetParent { parent.endSheet(window, returnCode: .OK) }
            window.close()
        }
        model.onError = { [weak self] error in
            guard let window = self?.window, window.isVisible else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "MusaicFM could not finish that change")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
        model.open(in: window)
    }

    public override func showWindow(_ sender: Any?) {
        if !hasCreatedWindow { loadWindow() }
        else if model.isClosed, let window {
            model.reloadSettings()
            model.open(in: window)
        }
        super.showWindow(sender)
    }

    @objc public func reloadSettings() { model.reloadSettings() }

    public func windowWillClose(_ notification: Notification) { model.close() }
}
