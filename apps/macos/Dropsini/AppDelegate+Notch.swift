import AppKit
@preconcurrency import UsageTrayCore

extension AppDelegate {
    /// The notch is the app's home (`docs/roadmap/v1-notch.md`). Switched
    /// off, the notch falls back to what it was in 5.0: a drop target that
    /// opens a shelf.
    func startNotch() {
        tray.onMoveToNewShelf = { [weak self] items in
            guard let self else { return }
            let shelf = shelfManager.createShelf()
            for item in items {
                shelf.store.add(item)
            }
            shelfManager.markActive(shelf)
            shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
        NotchDropTarget.shared.onDrop = { [weak self] items, anchor in
            self?.presentDroppedItems(items, at: anchor)
        }
        NotchDropTarget.shared.start()
        if NotchPreferences.isEnabled {
            notch.start()
        }
    }

    /// Usage reaches the notch (the Usage tab, the closed warning) and the
    /// menu bar icon, which shows the lowest percentage left.
    func startUsage() {
        usage.onChange = { [weak self] in
            self?.notch.usageChanged()
            self?.updateStatusItemUsage()
        }
        usage.start()
        // As the Rust app's `--window`: open straight onto a window, for
        // checking one by eye (with `--demo`, on demo data).
        if CommandLine.arguments.contains("--report") {
            UsageReportWindow.show(usage: usage)
        }
        if CommandLine.arguments.contains("--settings") {
            openSettings()
        }
    }

    func updateStatusItemUsage() {
        guard let button = statusItem?.button else { return }
        guard let lowest = usage.state?.lowest else {
            button.title = ""
            button.imagePosition = .imageOnly
            return
        }
        button.imagePosition = .imageLeading
        button.attributedTitle = NSAttributedString(
            string: " " + percentText(lowest.percentLeft),
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)]
        )
        button.toolTip = String(localized: "\(lowest.account): \(percentText(lowest.percentLeft)) of \(lowest.window) left")
    }

    /// From the menu bar: the notch on the main display, open on Usage.
    @objc func openUsage() {
        notch.open(tab: .usage)
    }

    @objc func openUsageReport() {
        UsageReportWindow.show(usage: usage)
    }

    @objc func refreshUsage() {
        usage.refresh()
    }
}
