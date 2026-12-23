import AppKit
import WxCore

/// Settings' panes, built from AppKit's own controls: General, Lists, Appearance and Notifications
/// (Account is in AccountPane.swift, Agents in AgentsPane.swift).
/// What they show is set in `SettingsWindowController.reload()`, from the store.
extension SettingsWindowController {
    static let inset: CGFloat = 36
    /// Every pane's width inside its margins (four theme cards).
    static let width = CGFloat(ThemePreview.mac.card.width * 4 + ThemePreview.gridGap * 3)

    func generalPane() -> NSView {
        let form = SettingsForm()
        // The add field is at the top, so new to-dos go there unless you say otherwise.
        form.row(String(localized: "New to-dos:"), popup("new_todo_position", SettingOptions.newTodos))
        form.row(nil, checkbox("smart_dates", String(localized: "Suggest dates as I type")))
        form.note(String(localized: "Try “Call Sam tomorrow at 5pm”."))
        form.row(String(localized: "Week starts on:"), popup("start_week", SettingOptions.weekStart), gap: true)

        // This Mac only: the keys that capture what's selected in the app you're in.
        let hotKey = Self.popup(GlobalHotKey.choices.map { ($0.title, $0.id) } + [(String(localized: "Off"), "off")])
        hotKey.selectItem(at: hotKey.itemArray.firstIndex { $0.representedObject as? String == GlobalHotKey.choiceID } ?? 0)
        hotKey.target = self
        hotKey.action = #selector(pickCaptureHotKey(_:))
        hotKey.identifier = .init("captureHotKey")
        form.row(String(localized: "Capture from any app:"), hotKey, gap: true)
        if !Capture.canReadSelections() {
            form.row(nil, NSButton(title: String(localized: "Allow Access to Selected Text…"), target: self, action: #selector(allowReadingSelections(_:))))
        }
        form.note(String(localized: "Create a to-do from a selected email, web page or text."))
        let snapshots = NSButton(checkboxWithTitle: String(localized: "Save snapshots of Safari pages"), target: self, action: #selector(toggleSnapshots(_:)))
        snapshots.state = SharedInbox.snapshotsOn ? .on : .off
        form.row(nil, snapshots)
        return Self.pane([form.grid()])
    }

    func listsPane() -> NSView {
        let rows = Store.SmartList.allCases.map { kind in
            let icon = NSImageView(image: NSImage.icon(kind.symbol, pointSize: 15, weight: .regular, smartList: true) ?? NSImage())
            icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            smartIcons.append(icon)
            let key = "smart_list.\(kind.rawValue)"
            let choices = popup(key, SettingOptions.smartList, width: nil)
            choices.isBordered = false
            choices.setAccessibilityLabel(kind.title)
            return SettingsGroup.row([icon, NSTextField(labelWithString: kind.title)], [choices])
        }
        return Self.pane([SettingsGroup.heading(String(localized: "Smart lists in the sidebar")), SettingsGroup(rows),
                          SettingsGroup.note(String(localized: "Automatic shows a list only when it has to-dos."))], spacing: 8)
    }

    func appearancePane() -> NSView {
        let top = SettingsForm()
        top.row(String(localized: "Appearance:"), popup("appearance", SettingOptions.appearance))
        let font = popup("font", SettingOptions.font)
        // The theme's own font, then the others.
        font.menu?.insertItem(.separator(), at: 1)
        top.row(String(localized: "Font:"), font)

        let bottom = SettingsForm()
        let play = NSButton(image: NSImage.icon("play.circle", String(localized: "Play the completion sound"), pointSize: 15) ?? NSImage(),
                            target: self, action: #selector(previewSound))
        play.isBordered = false
        play.contentTintColor = .controlAccentColor
        play.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        play.toolTip = String(localized: "Play the completion sound")
        let sound = NSStackView(views: [checkbox("sounds", String(localized: "Use theme sound")), play])
        sound.spacing = 6
        bottom.row(String(localized: "Completion sound:"), sound)
        return Self.pane([top.grid(), Self.divider(), themeGrid, Self.divider(), appIcons, Self.divider(), bottom.grid()], spacing: 18)
    }

    func notificationsPane() -> NSView {
        let form = SettingsForm()
        // Push notifications on this Mac: what it does now, and a button for what's left to do.
        pushStatus.lineBreakMode = .byTruncatingTail
        pushButton.target = self
        pushButton.action = #selector(pushButtonPressed)
        pushButton.bezelStyle = .rounded
        pushButton.identifier = .init("pushButton")
        let push = NSStackView(views: [pushStatus, pushButton])
        push.spacing = 12
        push.alignment = .firstBaseline
        form.row(String(localized: "Push notifications:"), push)
        form.row(String(localized: "Email:"), checkbox("email_notifications", String(localized: "Email me when I’m away")))
        form.note(String(localized: "Only when Wxnderlist is closed on all devices."))
        form.row(String(localized: "Notify me about:"), checkbox("notify_reminders", String(localized: "Reminders")), gap: true)
        form.row(nil, checkbox("notify_comments", String(localized: "Comments and mentions")))
        form.row(nil, checkbox("notify_activity", String(localized: "Shared list activity")))
        form.note(String(localized: "These choices apply to both push and email."))
        form.row(String(localized: "Dock badge:"), popup("badge", SettingOptions.badge), gap: true)
        form.row(String(localized: "Calendar:"), NSButton(title: String(localized: "Subscribe in Calendar…"), target: self, action: #selector(subscribeCalendar)), gap: true)
        form.note(String(localized: "To-dos with due dates appear as all-day events. Subscribing again replaces the previous link."))
        return Self.pane([form.grid()])
    }

    // MARK: A setting's control, drawn by `reload()` and written as it's changed

    func checkbox(_ key: String, _ title: String) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggled(_:)))
        box.identifier = .init(key)
        controls[key] = box
        return box
    }

    func popup(_ key: String, _ options: [SettingOptions.Option], width: CGFloat? = 207) -> SettingPopUp {
        let p = Self.popup(options.map { (String(localized: String.LocalizationValue($0.label)), $0.value) }, width: width, as: SettingPopUp())
        p.follow { [model] in (try? model.store.setting(key)) ?? "" }
        p.identifier = .init(key)
        p.target = self
        p.action = #selector(picked(_:))
        controls[key] = p
        return p
    }

    static func popup<PopUp: NSPopUpButton>(_ choices: [(title: String, value: String)], width: CGFloat? = 207, as p: PopUp = NSPopUpButton()) -> PopUp {
        for choice in choices {
            p.addItem(withTitle: choice.title)
            p.lastItem?.representedObject = choice.value
        }
        if let width { p.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return p
    }

    // MARK: A pane

    /// Views one under the other, each as wide as the pane.
    static func pane(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.edgeInsets = NSEdgeInsets(top: 24, left: inset, bottom: 24, right: inset)
        for view in views { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return stack
    }

    static func divider() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }
}

/// A setting's pop-up. Its choice and every item's checkmark come from the stored value: each time
/// Settings redraws, and just before the menu opens. Selecting the item that's already selected
/// leaves a checkmark on another one as it is, so each item's is set.
final class SettingPopUp: NSPopUpButton {
    private var stored: () -> String = { "" }

    func follow(_ stored: @escaping () -> String) {
        self.stored = stored
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSPopUpButton.willPopUpNotification, object: self)
    }

    /// A value that isn't one of the choices leaves the menu as it is.
    @objc func redraw() {
        let value = stored()
        guard let i = itemArray.firstIndex(where: { $0.representedObject as? String == value }) else { return }
        selectItem(at: i)
        for (j, item) in itemArray.enumerated() { item.state = j == i ? .on : .off }
    }
}

/// A settings form: labels on the right of their column, level with their controls; notes under them.
@MainActor final class SettingsForm {
    static let labels: CGFloat = 164
    static let spacing: CGFloat = 9
    static var controls: CGFloat { SettingsWindowController.width - labels - spacing }
    private var rows: [(cells: [NSView], gap: Bool)] = []

    /// `gap`: a group starts here.
    func row(_ label: String?, _ control: NSView, gap: Bool = false) {
        let words = label.map { NSTextField(labelWithString: $0) }
        if let words, let control = control as? NSControl { control.setAccessibilityTitleUIElement(words) }
        rows.append(([words ?? NSGridCell.emptyContentView, control], gap))
    }

    func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = Self.controls
        label.widthAnchor.constraint(equalToConstant: Self.controls).isActive = true
        rows.append(([NSGridCell.emptyContentView, label], false))
    }

    func grid() -> NSGridView {
        let grid = NSGridView(views: rows.map(\.cells))
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = Self.labels
        // A label sits on its control's line ("Week starts on:" level with "Monday"), not
        // at the top of a taller pop-up or button.
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = Self.spacing
        // Rows as tall as what's in them: in a pane with room to spare, none of them grows. Below
        // what a control asks for (750), so nothing is squeezed either.
        grid.setContentHuggingPriority(.init(600), for: .vertical)
        for (i, row) in rows.enumerated() where row.gap { grid.row(at: i).topPadding = 14 }
        return grid
    }
}

/// Rows in a box with lines between them, like System Settings' groups.
final class SettingsGroup: NSBox {
    nonisolated static let rowHeight: CGFloat = 38
    private let stack = NSStackView()

    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        boxType = .primary
        titlePosition = .noTitle
        contentViewMargins = .zero
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        contentView = content
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
        ])
        show(rows)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ rows: [NSView]) {
        let views = rows.enumerated().flatMap { i, row in i == 0 ? [row] : [SettingsWindowController.divider(), row] }
        stack.setViews(views, in: .top)
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    /// A row: what it's about on the left, its controls on the right.
    static func row(_ leading: [NSView], _ trailing: [NSView], height: CGFloat = rowHeight) -> NSStackView {
        let row = NSStackView()
        row.setViews(leading, in: .leading)
        row.setViews(trailing, in: .trailing)
        row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        return row
    }

    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return label
    }

    static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }
}
