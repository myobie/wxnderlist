import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Settings' forms (SettingsForm), as in Notifications: a group's checkboxes are evenly spaced,
/// also when the pane is taller than its rows, and when a button in it comes or goes.
@MainActor @Suite struct SettingsFormTests {
    private struct Pane {
        let view: NSStackView, boxes: [NSButton], button: NSButton
        /// The space between one checkbox's top and the next one's.
        var steps: [CGFloat] {
            view.layoutSubtreeIfNeeded()
            let tops = boxes.map { $0.convert($0.bounds, to: nil).maxY }
            return zip(tops, tops.dropFirst()).map { ($0 - $1).rounded() }
        }
    }

    private func pane() -> Pane {
        let form = SettingsForm()
        let button = NSButton(title: "System Settings…", target: nil, action: nil)
        button.bezelStyle = .rounded
        let push = NSStackView(views: [NSTextField(labelWithString: "On"), button])
        push.spacing = 12
        push.alignment = .firstBaseline
        form.row("Push notifications:", push)
        form.row("Email:", NSButton(checkboxWithTitle: "Email me when I’m away", target: nil, action: nil))
        form.note("Only when Wxnderlist is closed on all devices.")
        let boxes = ["Reminders", "Comments and mentions", "Shared list activity"].map { NSButton(checkboxWithTitle: $0, target: nil, action: nil) }
        for (i, box) in boxes.enumerated() { form.row(i == 0 ? "Notify me about:" : nil, box, gap: i == 0) }
        form.note("These choices apply to both push and email.")
        form.row("Calendar:", NSButton(title: "Subscribe in Calendar…", target: nil, action: nil), gap: true)
        return Pane(view: SettingsWindowController.pane([form.grid()]), boxes: boxes, button: button)
    }

    @Test(arguments: [0, 24, 60]) func aGroupsRowsAreEvenlySpaced(_ spare: CGFloat) {
        let pane = pane()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = pane.view
        for hidden in [false, true, false] {
            pane.button.isHidden = hidden
            let fitting = pane.view.fittingSize
            window.setContentSize(NSSize(width: fitting.width, height: fitting.height + spare))
            let steps = pane.steps
            #expect(steps[0] == steps[1])
            #expect(steps[0] < 30)
        }
    }

    /// Pop-ups one under the other keep their height, the space between them, and their labels' line.
    @Test(arguments: [0, 24]) func popUpsArentSqueezed(_ spare: CGFloat) {
        let form = SettingsForm()
        let popups = ["System", "Theme default"].map { SettingsWindowController.popup([(title: $0, value: $0)]) }
        for popup in popups { form.row("Label:", popup) }
        let grid = form.grid(), view = SettingsWindowController.pane([grid]), fitting = view.fittingSize
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        window.setContentSize(NSSize(width: fitting.width, height: fitting.height + spare))
        view.layoutSubtreeIfNeeded()
        let frames = popups.map { $0.alignmentRect(forFrame: $0.convert($0.bounds, to: nil)) }
        #expect(frames[0].minY - frames[1].maxY == 8)
        for (i, popup) in popups.enumerated() {
            #expect(popup.frame.height >= popup.intrinsicContentSize.height)
            let label = grid.cell(atColumnIndex: 0, rowIndex: i).contentView!
            func baseline(_ v: NSView) -> CGFloat { v.convert(NSPoint(x: 0, y: v.isFlipped ? v.firstBaselineOffsetFromTop : v.bounds.height - v.firstBaselineOffsetFromTop), to: nil).y }
            #expect(abs(baseline(label) - baseline(popup)) <= 1)
        }
    }
}

/// A setting's pop-up has one checkmark, on the stored value, whatever was checked before.
@MainActor @Suite struct SettingPopUpTests {
    private final class Setting { var value = "grotesk" }

    private func fontMenu(_ setting: Setting) -> SettingPopUp {
        let popup = SettingsWindowController.popup(SettingOptions.font.map { (title: $0.label, value: $0.value) }, as: SettingPopUp())
        popup.menu?.insertItem(.separator(), at: 1)
        popup.follow { setting.value }
        popup.redraw()
        return popup
    }

    private func checked(_ popup: NSPopUpButton) -> [String] { popup.itemArray.filter { $0.state == .on }.map(\.title) }

    @Test func aLeftoverCheckmarkIsClearedOnRedraw() {
        let setting = Setting(), popup = fontMenu(setting)
        #expect(checked(popup) == ["Grotesk"])
        setting.value = "mono"
        popup.redraw()
        popup.item(withTitle: "Grotesk")?.state = .on
        popup.redraw()
        #expect(checked(popup) == ["Mono"])
        #expect(popup.titleOfSelectedItem == "Mono")
    }

    @Test func aLeftoverCheckmarkIsClearedAsTheMenuOpens() {
        let setting = Setting(), popup = fontMenu(setting)
        setting.value = "mono"
        popup.redraw()
        popup.item(withTitle: "Grotesk")?.state = .on
        // What AppKit posts just before the menu shows.
        NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: popup)
        #expect(checked(popup) == ["Mono"])
    }

    @Test func anUnknownValueLeavesTheChoice() {
        let setting = Setting(), popup = fontMenu(setting)
        setting.value = "no such font"
        popup.redraw()
        #expect(checked(popup) == ["Grotesk"])
    }
}

/// Settings' window: no field is being typed in until it's clicked, and a click beside it, Return
/// or Escape leave it.
@MainActor @Suite struct SettingsFocusTests {
    private func window() -> (window: NSWindow, tabs: SettingsTabs, field: NSTextField) {
        let tabs = SettingsTabs(), field = NSTextField(string: "Ann Avery")
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for view in [NSTextField(labelWithString: "General"), field] {
            let controller = NSViewController()
            controller.view = SettingsWindowController.pane([view])
            controller.preferredContentSize = controller.view.fittingSize
            tabs.addTabViewItem(NSTabViewItem(viewController: controller))
        }
        return (NSWindow(contentViewController: tabs), tabs, field)
    }

    @Test func aPaneOpensWithNoFieldChosen() {
        let (window, tabs, field) = window()
        defer { window.close() }
        tabs.selectedTabViewItemIndex = 1
        window.makeKeyAndOrderFront(nil)
        #expect(field.currentEditor() == nil)
        // Chosen while the window shows, too.
        tabs.selectedTabViewItemIndex = 0
        tabs.selectedTabViewItemIndex = 1
        #expect(field.currentEditor() == nil)
    }

    @Test func aClickBesideTheFieldLeavesIt() throws {
        let (window, tabs, field) = window()
        defer { window.close() }
        tabs.selectedTabViewItemIndex = 1
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        #expect(field.currentEditor() != nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        // On the pane itself: it goes up to the tabs.
        field.superview?.mouseDown(with: click)
        #expect(field.currentEditor() == nil)
    }
}
