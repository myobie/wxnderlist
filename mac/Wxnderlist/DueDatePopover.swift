import AppKit
import UserNotifications
import WxCore

/// The to-do's When: a transient popover 268 wide on the
/// theme's surface colour, 10 in. A header (the calendar icon, "When", "Due Today", "Due Mon, Dec 14"
/// or "Reminder", Clear All at the right); a card with the month; a card with Remind Me: a switch,
/// and when it's on, a line with the day menu (Same day, days before, Custom…) and the day it fires
/// at its right (a button with a calendar for Custom… and for an undated to-do's Date), then Time as
/// the Mac's stepper field; a card with Repeat (a menu at its right). Everything saves as it's picked
/// and the popover stays open; browsing months writes nothing. It draws only from the store and its
/// own place (the month shown), so any change redraws it.
final class DueDatePopover: NSViewController, NSPopoverDelegate {
    let model: AppModel
    let taskID: String
    /// The chip it opened from: focus goes back there when it closes.
    weak var chip: NSView?

    /// The month shown ("yyyy-MM-01"; nil: the due month, or this one).
    var shownMonth: String?
    /// The last reminder save found notifications turned off for the app.
    var notificationsDenied = false
    /// A refused pick (a time that has passed), said under the fields until the next change.
    var problem: String?

    static var shown: NSPopover?
    static let width: CGFloat = 268
    static let inset: CGFloat = 10
    static let rowHeight: CGFloat = 34
    static let lineHeight: CGFloat = 32
    /// Where a card's titles start: the icon 12 in, 17 wide, then 8.
    static let textInset: CGFloat = 37
    /// Custom…'s weekday circles: seven fit between the labels' inset and the row's right at the least spacing.
    static let weekdaySize: CGFloat = 24
    /// Inter's 550 and 650, between the system's medium/semibold and semibold/bold.
    static let w550 = NSFont.Weight(rawValue: 0.27)
    static let w650 = NSFont.Weight(rawValue: 0.36)

    // Header
    private let headerIcon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private lazy var headingBaseline = heading.firstBaselineAnchor.constraint(equalTo: headerIcon.centerYAnchor)
    private let clearAll = NSButton(title: String(localized: "Clear All"), target: nil, action: nil)

    // Card 1: the month.
    private let monthCard = WhenCard()
    private let monthTitle = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    let month = MonthGrid()

    // Card 2: Remind Me.
    private let remindCard = WhenCard()
    /// Its switch: on makes a reminder (When.switchOn), off removes mine.
    let remindRow = WhenRow(symbol: "bell", title: String(localized: "Remind Me"))
    /// The reminder's day on a dated to-do: Same day, 1 or 2 days before, 1 week before, Custom….
    let dayMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    /// An undated to-do's line says Date where the menu would be.
    private let dateLabel = NSTextField(labelWithString: String(localized: "Date"))
    /// The day it fires, at the line's right (relative reminders).
    private let dayValue = NSTextField(labelWithString: "")
    /// Custom… and undated: the day as a button with a calendar; a click opens the month under it.
    let dayButton = PaddedButton()
    private let timeLabel = NSTextField(labelWithString: String(localized: "Time"))
    let timePicker = NSDatePicker()
    private var dayLine: NSStackView!
    private let dayRule = NSBox()
    private let timeRule = NSBox()
    /// "New York time · 00:00 in Berlin": a reminder set in another zone than this Mac's.
    private let zoneIcon = NSImageView()
    let zoneNote = NSTextField(labelWithString: "")
    let zoneLine = NSStackView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let openSettings = NSButton(title: String(localized: "Open Notification Settings"), target: nil, action: nil)
    private let noteLine = NSStackView()
    private let remindEditor = NSStackView()

    // Card 3: Repeat.
    private let repeatCard = WhenCard()
    private let repeatIcon = NSImageView()
    private let repeatLabel = NSTextField(labelWithString: String(localized: "Repeat"))
    /// Repeat's menu at the row's right: the choice and ⌃⌄; a pick saves.
    let repeatMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    /// What the menu says ("Never", "Every 2 weeks", "Custom").
    private(set) var repeatValue = ""
    /// Custom… was picked: its editor shows under Repeat (a repeat the menu can't show opens it on its own).
    private(set) var customRepeat = false
    /// Custom…'s editor: Every [n] [unit], a weekly repeat's days, the repeat in words.
    let repeatEditor = NSStackView()
    let everyLabel = NSTextField(labelWithString: String(localized: "Every"))
    let everyField = NSTextField()
    let everyStepper = NSStepper()
    let unitMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private let everyRule = NSBox()
    private(set) var dayButtons: [NSButton] = []
    let daysLine = NSStackView()
    let repeatResult = NSTextField(labelWithString: "")
    /// What a repeat counts from (its due date, or the day it's completed): a menu as Repeat's, shown once it repeats.
    private let fromLabel = NSTextField(labelWithString: When.countsFrom)
    let fromMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private let fromRule = NSBox()
    private(set) var fromLine: NSStackView!

    /// The calendar Custom…'s day button opens.
    private(set) var dayPopover: NSPopover?
    private var stack: NSStackView!

    static func show(relativeTo view: NSView, model: AppModel, taskID: String) {
        let controller = DueDatePopover(model: model, taskID: taskID)
        controller.chip = view
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = controller
        popover.appearance = NSAppearance(named: model.palette.dark ? .darkAqua : .aqua)
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        shown = popover
    }

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    var task: TaskRecord? { model.task(taskID) }
    var reminder: ReminderRecord? { (try? model.store.reminder(forTask: taskID)) ?? nil }
    var today: String { Store.localDate() }

    // MARK: Layout

    /// A card's line under its title row: content from the title's inset, a hairline above it.
    private func line(_ views: [NSView], rule: NSBox) -> NSStackView {
        let row = NSStackView(views: views)
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: Self.textInset, bottom: 0, right: 10)
        row.heightAnchor.constraint(equalToConstant: Self.lineHeight).isActive = true
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.topAnchor.constraint(equalTo: row.topAnchor), rule.heightAnchor.constraint(equalToConstant: 1),
            rule.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Self.textInset), rule.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        ])
        return row
    }

    override func loadView() {
        let inner = Self.width - 2 * Self.inset

        headerIcon.image = NSImage.icon("calendar")
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clearAll.isBordered = false
        clearAll.target = self
        clearAll.action = #selector(clearEverything)
        let header = NSView()
        for v in [headerIcon, heading, clearAll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 38),
            headerIcon.widthAnchor.constraint(equalToConstant: 20), headerIcon.heightAnchor.constraint(equalToConstant: 20),
            headerIcon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 4),
            headerIcon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            heading.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 6),
            // The capitals sit on the icon's middle, as in the sidebar.
            headingBaseline,
            clearAll.firstBaselineAnchor.constraint(equalTo: heading.firstBaselineAnchor),
            clearAll.leadingAnchor.constraint(greaterThanOrEqualTo: heading.trailingAnchor, constant: 8),
            clearAll.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -4),
        ])

        // Card 1: 34 for the month's name, 22 for the weekdays, 27 a week.
        for (button, symbol, label, action) in [(previous, "chevron.left", String(localized: "Previous month"), #selector(showPrevious)),
                                                (next, "chevron.right", String(localized: "Next month"), #selector(showNext))] {
            button.image = NSImage.icon(symbol, label, pointSize: 11, weight: .semibold)
            button.isBordered = false
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let monthHeader = NSStackView(views: [monthTitle, NSView(), previous, next])
        monthHeader.spacing = 2
        monthHeader.edgeInsets = NSEdgeInsets(top: 2, left: 11, bottom: 0, right: 6)
        monthHeader.heightAnchor.constraint(equalToConstant: 34).isActive = true
        month.onPick = { [weak self] day in self?.pickDay(day) }
        month.onBrowse = { [weak self] first in self?.browse(to: first) }
        let monthStack = NSStackView(views: [monthHeader, month])
        monthStack.orientation = .vertical
        monthStack.spacing = 0
        monthStack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        monthHeader.widthAnchor.constraint(equalTo: monthStack.widthAnchor).isActive = true
        month.widthAnchor.constraint(equalTo: monthStack.widthAnchor, constant: -12).isActive = true
        monthCard.embed(monthStack)

        // Card 2: Remind Me and its switch; on, the day line and the time line.
        remindRow.target = self
        remindRow.action = #selector(toggleRemind)
        dayMenu.isBordered = false
        dayMenu.target = self
        dayMenu.action = #selector(pickDay(fromMenu:))
        dayMenu.autoenablesItems = false
        (dayMenu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        dayMenu.setAccessibilityLabel(String(localized: "Remind me on"))
        dayMenu.setContentHuggingPriority(.required, for: .horizontal)
        dayValue.alignment = .right
        dayButton.isBordered = false
        dayButton.wantsLayer = true
        dayButton.layer?.cornerRadius = 6
        dayButton.imagePosition = .imageTrailing
        dayButton.target = self
        dayButton.action = #selector(showDayPicker(_:))
        dayButton.setAccessibilityLabel(String(localized: "Reminder date"))
        dayButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        timePicker.datePickerStyle = .textFieldAndStepper
        timePicker.datePickerElements = .hourMinute
        timePicker.target = self
        timePicker.action = #selector(pickTime(_:))
        timePicker.setAccessibilityLabel(String(localized: "Reminder time"))
        dayLine = line([dayMenu, dateLabel, NSView(), dayValue, dayButton], rule: dayRule)
        let timeLine = line([timeLabel, NSView(), timePicker], rule: timeRule)
        zoneIcon.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        zoneNote.font = .systemFont(ofSize: 11)
        zoneLine.setViews([zoneIcon, zoneNote], in: .leading)
        zoneLine.spacing = 5
        note.font = .systemFont(ofSize: 11)
        note.preferredMaxLayoutWidth = inner - Self.textInset - 10
        openSettings.isBordered = false
        openSettings.target = self
        openSettings.action = #selector(openNotificationSettings)
        noteLine.setViews([note, openSettings], in: .leading)
        noteLine.orientation = .vertical
        noteLine.alignment = .leading
        noteLine.spacing = 2
        let notes = NSStackView(views: [zoneLine, noteLine])
        notes.orientation = .vertical
        notes.alignment = .leading
        notes.spacing = 4
        notes.edgeInsets = NSEdgeInsets(top: 0, left: Self.textInset, bottom: 8, right: 10)
        remindEditor.setViews([dayLine, timeLine, notes], in: .top)
        remindEditor.orientation = .vertical
        remindEditor.alignment = .leading
        remindEditor.spacing = 0
        for v in [dayLine, timeLine, notes] as [NSView] { v.widthAnchor.constraint(equalTo: remindEditor.widthAnchor).isActive = true }
        let remindStack = NSStackView(views: [remindRow, remindEditor])
        remindStack.orientation = .vertical
        remindStack.spacing = 0
        for v in [remindRow, remindEditor] as [NSView] { v.widthAnchor.constraint(equalTo: remindStack.widthAnchor).isActive = true }
        remindCard.embed(remindStack)

        // Card 3: Repeat.
        repeatIcon.image = NSImage.icon("repeat", pointSize: 12, weight: .medium)
        repeatIcon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        repeatIcon.widthAnchor.constraint(equalToConstant: 17).isActive = true
        repeatMenu.isBordered = false
        repeatMenu.target = self
        repeatMenu.action = #selector(pickRepeat(_:))
        (repeatMenu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        repeatMenu.setAccessibilityLabel(String(localized: "Repeat"))
        repeatMenu.setContentHuggingPriority(.required, for: .horizontal)
        let repeatLine = NSStackView(views: [repeatIcon, repeatLabel, NSView(), repeatMenu])
        repeatLine.spacing = 2
        repeatLine.setCustomSpacing(Self.textInset - 12 - 17, after: repeatIcon)
        repeatLine.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 6)
        repeatLine.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        // Custom…'s editor.
        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = NSNumber(value: When.Repeat.maxInterval)
        formatter.allowsFloats = false
        everyField.formatter = formatter
        everyField.alignment = .center
        everyField.target = self
        everyField.action = #selector(pickEvery(_:))
        everyField.setAccessibilityLabel(String(localized: "Every"))
        everyField.widthAnchor.constraint(equalToConstant: 40).isActive = true
        everyStepper.minValue = 1
        everyStepper.maxValue = Double(When.Repeat.maxInterval)
        everyStepper.target = self
        everyStepper.action = #selector(pickEvery(_:))
        everyStepper.setAccessibilityLabel(String(localized: "Every"))
        // As Time's row: the label whole at the left, the controls at the right; the unit a menu
        // drawn as the Repeat and day menus are (borderless, its words and a chevron).
        everyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        everyLabel.setContentHuggingPriority(.required, for: .horizontal)
        everyStepper.controlSize = .small
        unitMenu.isBordered = false
        (unitMenu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        unitMenu.target = self
        unitMenu.action = #selector(pickUnit(_:))
        unitMenu.setAccessibilityLabel(String(localized: "Unit"))
        unitMenu.setContentHuggingPriority(.required, for: .horizontal)
        let everyLine = line([everyLabel, NSView(), everyField, everyStepper, unitMenu], rule: everyRule)
        everyLine.setCustomSpacing(2, after: everyField)
        for day in 1...7 {
            let button = NSButton(title: String(When.weekdayShort[day - 1].prefix(1)), target: self, action: #selector(pickWeekday(_:)))
            button.tag = day
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = Self.weekdaySize / 2
            button.layer?.borderWidth = 1
            button.setButtonType(.toggle)
            button.setAccessibilityLabel(When.weekdayShort[day - 1])
            button.widthAnchor.constraint(equalToConstant: Self.weekdaySize).isActive = true
            button.heightAnchor.constraint(equalToConstant: Self.weekdaySize).isActive = true
            dayButtons.append(button)
        }
        // From the labels' inset to the row's right: seven circles with the room between them shared
        // out (equal spacing's minimum is `spacing`, so they have to fit at it).
        daysLine.setViews(dayButtons, in: .leading)
        daysLine.distribution = .equalSpacing
        daysLine.spacing = 2
        daysLine.edgeInsets = NSEdgeInsets(top: 4, left: Self.textInset, bottom: 4, right: 10)
        repeatResult.font = .systemFont(ofSize: 11)
        let resultLine = NSStackView(views: [repeatResult])
        resultLine.edgeInsets = NSEdgeInsets(top: 2, left: Self.textInset, bottom: 10, right: 10)
        repeatEditor.setViews([everyLine, daysLine, resultLine], in: .top)
        repeatEditor.orientation = .vertical
        repeatEditor.alignment = .leading
        repeatEditor.spacing = 0
        for v in [everyLine, daysLine, resultLine] as [NSView] { v.widthAnchor.constraint(equalTo: repeatEditor.widthAnchor).isActive = true }
        // Two words: they'd wrap, and only the first would show.
        fromLabel.usesSingleLineMode = true
        fromLabel.lineBreakMode = .byClipping
        fromLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        fromMenu.isBordered = false
        (fromMenu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        fromMenu.target = self
        fromMenu.action = #selector(pickFrom(_:))
        fromMenu.setAccessibilityLabel(When.countsFrom)
        fromMenu.setContentHuggingPriority(.required, for: .horizontal)
        fromLine = line([fromLabel, NSView(), fromMenu], rule: fromRule)
        fromLine.edgeInsets.right = 6 // its value ends where Repeat's does
        let repeatStack = NSStackView(views: [repeatLine, repeatEditor, fromLine])
        repeatStack.orientation = .vertical
        repeatStack.spacing = 0
        for v in [repeatLine, repeatEditor, fromLine] as [NSView] { v.widthAnchor.constraint(equalTo: repeatStack.widthAnchor).isActive = true }
        repeatCard.embed(repeatStack)

        let stack = NSStackView()
        // Everything at the top, each card as tall as what it holds (never stretched to fill).
        stack.setViews([header, monthCard, remindCard, repeatCard], in: .top)
        for card in [monthCard, remindCard, repeatCard] { card.setContentHuggingPriority(.required, for: .vertical) }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(0, after: header)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        for v in [header, monthCard, remindCard, repeatCard] as [NSView] { v.widthAnchor.constraint(equalToConstant: inner).isActive = true }
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel(String(localized: "When"))
        // The stack in a scroll view: the popover is as tall as the stack, unless the screen has
        // less room under the chip; then it scrolls. The document is sized from the stack, never
        // from the popover's last size, so it shrinks back.
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor), stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
        ])
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        self.stack = stack
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: .storeDidChange, object: model)
        redraw()
    }

    static func time(of date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func date(time: String) -> Date {
        let p = time.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: p.first ?? 9, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
    }

    static func date(day: String) -> Date { DueDate.parser.date(from: day) ?? Date() }

    /// "Monday, December 14, 2026", for VoiceOver.
    static func spoken(_ day: String) -> String {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .none
        return f.string(from: date(day: day))
    }

    // MARK: Drawing (from the store, every change)

    @objc func redraw() {
        guard let task else { return }
        let palette = model.palette
        let reminder = reminder
        let summary = When.summary(of: reminder)
        let due = task.dueDate
        let today = today
        let body = palette.font(13, .regular)

        // The scroll view paints the theme's background itself. A colour on its layer alone is
        // replaced when the popover first draws it, by the system's lighter background.
        if let scroll = view as? NSScrollView {
            scroll.drawsBackground = true
            scroll.backgroundColor = palette.bgBase
            scroll.contentView.backgroundColor = palette.bgBase
        }
        view.wantsLayer = true
        view.layer?.backgroundColor = palette.bgBase.cgColor
        for card in [monthCard, remindCard, repeatCard] { card.fill = palette.bgRaised }
        for rule in [dayRule, timeRule, everyRule] { rule.fillColor = palette.fillBase }

        // Header
        headerIcon.contentTintColor = palette.buttons
        headingBaseline.constant = SidebarCell.baseline(palette.font(14, .semibold))
        heading.attributedStringValue = NSAttributedString(string: When.heading(due: due, today: today, reminder: reminder != nil), attributes: [
            .font: palette.font(14, .semibold), .foregroundColor: palette.fgPrimary, .kern: -0.21,
        ])
        heading.setAccessibilityLabel(due.map { String(localized: "Due \(Self.spoken($0))") } ?? heading.stringValue)
        clearAll.isHidden = due == nil && task.recurrenceType == nil && reminder == nil
        clearAll.attributedTitle = NSAttributedString(string: clearAll.title, attributes: [.foregroundColor: palette.fgDanger, .font: palette.font(13, .regular), .kern: -0.21])

        // The month: the one browsed, else the due month, else this one.
        let shown = shownMonth ?? When.month(due ?? today, adding: 0)
        month.firstWeekday = model.store.firstWeekday()
        month.draw(month: shown, due: due, today: today, palette: palette)
        let title = DateFormatter()
        title.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        monthTitle.attributedStringValue = NSAttributedString(string: title.string(from: Self.date(day: shown)), attributes: [
            .font: palette.font(14, .semibold), .foregroundColor: palette.fgPrimary, .kern: -0.21,
        ])
        for b in [previous, next] { b.contentTintColor = palette.fgPrimary }

        // Remind Me: the switch; on, the day line and the time line.
        remindRow.paint(value: When.summary(summary, task: task, today: today),
                        set: reminder != nil, palette: palette)
        remindEditor.isHidden = reminder == nil
        let time: String = switch summary {
        case .off: "09:00"
        case let .relative(_, t), let .fixed(_, t): t
        }
        let now = Date()
        func past(_ day: String, _ t: String) -> Bool { ReminderRule.at(day: day, time: t, zone: .current) < now }
        let fixedDay: String? = if case let .fixed(day, _) = summary { day } else { nil }
        let firesOn: String = switch summary {
        case let .relative(o, _): due.map { When.shift($0, o) } ?? today
        case let .fixed(day, _): day
        case .off: due ?? today
        }

        // Dated: the menu, and the day at the right (a button for Custom…). Undated: Date and its button.
        dayMenu.isHidden = due == nil
        dateLabel.isHidden = due != nil
        dayValue.isHidden = due == nil || fixedDay != nil
        dayButton.isHidden = !(due == nil || fixedDay != nil)
        dayMenu.removeAllItems()
        dayMenu.addItem(withTitle: "") // a pull-down's first item is its title
        var shownTitle = String(localized: "Custom")
        if let due {
            for choice in When.offsetChoices {
                let day = When.shift(due, choice.dayOffset)
                let item = NSMenuItem(title: choice.label, action: nil, keyEquivalent: "")
                item.tag = choice.dayOffset
                item.toolTip = When.shortDate(day, today: today)
                let on = { if case let .relative(o, _) = summary { return o == choice.dayOffset } else { return false } }()
                item.state = on ? .on : .off
                // A day that would fire in the past shows but can't be picked.
                item.isEnabled = on || !past(day, time)
                dayMenu.menu?.addItem(item)
            }
            if case let .relative(o, _) = summary { shownTitle = When.offsetWords(o) }
            dayMenu.menu?.addItem(.separator())
            let customItem = NSMenuItem(title: String(localized: "Custom…"), action: nil, keyEquivalent: "")
            customItem.tag = Int.max
            customItem.state = fixedDay != nil ? .on : .off
            dayMenu.menu?.addItem(customItem)
        }
        dayMenu.item(at: 0)?.attributedTitle = Self.menuTitle(shownTitle, color: palette.buttons, font: body)
        dayMenu.setAccessibilityValue(shownTitle)
        // The menu's words start where Time's do. A stack view places alignment rects, not frames, and each
        // control draws its words inset in its frame: the pull-down by its title rect, a label by its field
        // cell's line fragment padding (2, not part of its title rect). Measured: within 0.5 of Time's T.
        dayMenu.sizeToFit()
        let titleInset = (dayMenu.cell as? NSPopUpButtonCell).map { $0.titleRect(forBounds: dayMenu.bounds).minX } ?? 0
        let labelInset: CGFloat = 2
        let timeWords = labelInset - timeLabel.alignmentRectInsets.left
        let menuWords = titleInset - dayMenu.alignmentRectInsets.left
        dayLine.edgeInsets.left = Self.textInset + (due != nil ? timeWords - menuWords : 0)
        for label in [dateLabel, timeLabel] {
            label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [.font: body, .foregroundColor: palette.fgPrimary, .kern: -0.21])
        }
        let dayWords = When.shortDate(firesOn, today: today)
        dayValue.attributedStringValue = NSAttributedString(string: dayWords, attributes: [.font: body, .foregroundColor: palette.fgSecondary, .kern: -0.21])
        dayButton.attributedTitle = NSAttributedString(string: dayWords + " ", attributes: [.font: body, .foregroundColor: palette.fgPrimary, .kern: -0.21])
        dayButton.image = NSImage.icon("calendar", pointSize: 12, weight: .medium, color: palette.buttons)
        // Custom… in the accent's tint, an undated to-do's Date on the surface colour.
        dayButton.layer?.backgroundColor = (due != nil ? palette.buttons.withAlphaComponent(0.28) : palette.bgBase).cgColor
        dayButton.setAccessibilityValue(Self.spoken(firesOn))
        timePicker.dateValue = Self.date(time: time)
        timePicker.textColor = palette.fgPrimary
        timePicker.font = palette.font(13, .regular)

        // One line under the time: that it's snoozed, else the other time zone it was set in.
        let snoozed = reminder.flatMap { r in When.snoozeNote(r, due: due) }
        let zone = snoozed ?? reminder.flatMap { r in When.zoneNote(r, here: .current) }
        zoneIcon.image = NSImage.icon(snoozed != nil ? "bell" : "globe", pointSize: 10, weight: .medium)
        zoneLine.isHidden = zone == nil
        zoneNote.stringValue = zone ?? ""
        zoneNote.textColor = palette.fgSecondary
        zoneIcon.contentTintColor = palette.fgSecondary
        let words = problem ?? (notificationsDenied ? String(localized: "Notifications are off for Wxnderlist, so this reminder won't alert you.") : nil)
        noteLine.isHidden = words == nil
        note.stringValue = words ?? ""
        note.textColor = problem != nil ? palette.fgDanger : palette.fgSecondary
        openSettings.isHidden = problem != nil || !notificationsDenied
        openSettings.attributedTitle = NSAttributedString(string: openSettings.title, attributes: [.foregroundColor: palette.buttons, .font: palette.font(11, .semibold)])
        zoneLine.superview?.isHidden = zone == nil && words == nil

        // Repeat: the menu at the row's right, the choice there checked.
        repeatIcon.contentTintColor = palette.buttons
        repeatLabel.attributedStringValue = NSAttributedString(string: repeatLabel.stringValue, attributes: [.font: body, .foregroundColor: palette.fgPrimary, .kern: -0.21])
        let rep = When.Repeat(task)
        let editing = customRepeat || rep.needsEditor
        let current = editing ? "custom" : task.recurrenceType.map { "\($0):\(task.recurrenceInterval ?? 1)" } ?? ""
        repeatValue = editing ? String(localized: "Custom") : When.repeatLabel(type: task.recurrenceType, interval: task.recurrenceInterval)
        repeatMenu.removeAllItems()
        repeatMenu.addItem(withTitle: "")
        for c in When.repeatChoices {
            let item = NSMenuItem(title: c.label, action: nil, keyEquivalent: "")
            item.representedObject = c.type.map { "\($0):\(c.interval ?? 1)" } ?? ""
            item.state = item.representedObject as? String == current ? .on : .off
            repeatMenu.menu?.addItem(item)
        }
        repeatMenu.menu?.addItem(.separator())
        let custom = NSMenuItem(title: String(localized: "Custom…"), action: nil, keyEquivalent: "")
        custom.representedObject = "custom"
        custom.state = editing ? .on : .off
        repeatMenu.menu?.addItem(custom)
        repeatMenu.item(at: 0)?.attributedTitle = Self.menuTitle(repeatValue, color: palette.fgSecondary, font: body)
        repeatMenu.setAccessibilityValue(repeatValue)
        // Custom…'s editor, drawn from the repeat.
        repeatEditor.isHidden = !editing
        let n = rep.interval ?? 1, unit = rep.type ?? "week"
        everyLabel.attributedStringValue = NSAttributedString(string: everyLabel.stringValue, attributes: [.font: body, .foregroundColor: palette.fgPrimary, .kern: -0.21])
        if everyField.currentEditor() == nil { everyField.integerValue = n }
        everyField.font = palette.font(13, .regular)
        everyField.textColor = palette.fgPrimary
        everyStepper.integerValue = n
        unitMenu.removeAllItems()
        unitMenu.addItem(withTitle: "") // a pull-down's first item is its title
        for u in When.Repeat.units {
            unitMenu.addItem(withTitle: When.Repeat.unitWord(u, n))
            unitMenu.lastItem?.representedObject = u
            unitMenu.lastItem?.state = u == unit ? .on : .off
        }
        unitMenu.item(at: 0)?.attributedTitle = Self.menuTitle(When.Repeat.unitWord(unit, n), color: palette.fgSecondary, font: body)
        unitMenu.setAccessibilityValue(When.Repeat.unitWord(unit, n))
        daysLine.isHidden = unit != "week"
        for button in dayButtons {
            let on = rep.days?.contains(button.tag) == true
            button.state = on ? .on : .off
            // A chosen day as the calendar's due day: solid.base, its letter in on.solid.
            button.layer?.backgroundColor = (on ? palette.solidBase : .clear).cgColor
            button.layer?.borderColor = (on ? NSColor.clear : palette.fillBase).cgColor
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [.font: palette.font(11, .semibold), .foregroundColor: on ? palette.onSolid : palette.fgPrimary])
            button.setAccessibilityValue(on ? String(localized: "on") : String(localized: "off"))
        }
        repeatResult.stringValue = rep.label
        repeatResult.textColor = palette.fgSecondary
        // What it counts from.
        fromLine.isHidden = task.recurrenceType == nil
        fromLabel.attributedStringValue = NSAttributedString(string: fromLabel.stringValue, attributes: [.font: body, .foregroundColor: palette.fgPrimary, .kern: -0.21])
        fromMenu.removeAllItems()
        fromMenu.addItem(withTitle: "")
        for completed in [false, true] {
            fromMenu.addItem(withTitle: When.countsFromLabel(completed: completed))
            fromMenu.lastItem?.representedObject = completed
            fromMenu.lastItem?.state = completed == task.repeatsFromCompletion ? .on : .off
        }
        let from = When.countsFromLabel(completed: task.repeatsFromCompletion)
        fromMenu.item(at: 0)?.attributedTitle = Self.menuTitle(from, color: palette.fgSecondary, font: body)
        fromMenu.setAccessibilityValue(from)

        // The popover grows and shrinks with Remind Me and the month's weeks.
        stack.layoutSubtreeIfNeeded()
        let full = stack.fittingSize.height
        stack.superview?.frame = NSRect(x: 0, y: 0, width: Self.width, height: full)
        let size = NSSize(width: Self.width, height: min(full, room() ?? full))
        preferredContentSize = size
        if let popover = Self.shown, popover.contentViewController === self, popover.contentSize != size { popover.contentSize = size }
    }

    /// The room on screen under the chip (the popover opens below it), or nil when it can't tell.
    func room() -> CGFloat? {
        guard let chip, let window = chip.window, let screen = window.screen else { return nil }
        let chipOnScreen = window.convertToScreen(chip.convert(chip.bounds, to: nil))
        return max(320, chipOnScreen.minY - screen.visibleFrame.minY - 24)
    }

    // MARK: Picking

    func edit(_ change: @escaping @Sendable (SyncEngine) async throws -> Void) {
        problem = nil
        model.perform(change)
    }

    /// A day in the month: due then; the due day again takes the due date off, and a repeat with it
    /// (nothing repeats without a date).
    func pickDay(_ day: String) {
        let id = taskID
        let value: String? = task?.dueDate == day ? nil : day
        shownMonth = nil
        edit { try await $0.setDueDate(task: id, value) }
    }

    func browse(to first: String) {
        shownMonth = first
        redraw()
    }

    @objc func showPrevious() { step(-1) }
    @objc func showNext() { step(1) }
    func step(_ months: Int) {
        shownMonth = When.month(shownMonth ?? task?.dueDate ?? today, adding: months)
        redraw()
    }

    /// Remind me's switch: off removes my reminder; on makes one (fixtures/when.json switch_on).
    @objc func toggleRemind() {
        guard let task else { return }
        let id = taskID
        if reminder != nil { return edit { try await $0.clearReminder(task: id) } }
        switch When.switchOn(due: task.dueDate, today: today, now: Self.time(of: Date())) {
        case let .relative(offset, time): if let due = task.dueDate { saveRelative(offset: offset, time: time, due: due) }
        case let .fixed(day, time): saveFixed(day: day, time: time)
        case .off: break
        }
    }

    /// Repeat to-do: picked and saved. Nothing repeats without a date: an undated to-do becomes due today.
    @objc func pickRepeat(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String else { return }
        pickRepeat(value: value)
    }

    /// "week:2", "" for Never, or "custom" (Custom…: the editor opens on this repeat; Never
    /// becomes every week on the due date's day).
    func pickRepeat(value: String) {
        guard let task else { return }
        if value == "custom" {
            customRepeat = true
            let started = When.Repeat(task).started(due: task.dueDate, today: today)
            if started != When.Repeat(task) { setRepeat(started) } else { redraw() }
            return
        }
        customRepeat = false
        let parts = value.split(separator: ":")
        setRepeat(When.Repeat(type: parts.first.map(String.init), interval: parts.count > 1 ? Int(parts[1]) : nil))
        redraw()
    }

    func setRepeat(_ r: When.Repeat) {
        let id = taskID, today = today
        edit { try await $0.setRepeat(task: id, r.type, r.interval, days: r.days, today: today) }
    }

    @objc func pickFrom(_ sender: NSPopUpButton) {
        guard let completed = sender.selectedItem?.representedObject as? Bool else { return }
        let id = taskID
        edit { try await $0.setRepeatFrom(task: id, completed: completed) }
    }

    @objc func pickEvery(_ sender: NSControl) {
        guard let task, sender.integerValue >= 1 else { return }
        setRepeat(When.Repeat(task).every(sender.integerValue))
    }

    @objc func pickUnit(_ sender: NSPopUpButton) {
        guard let task, let unit = sender.selectedItem?.representedObject as? String else { return }
        setRepeat(When.Repeat(task).unit(unit, due: task.dueDate, today: today))
    }

    /// A weekday on or off (the last one stays on).
    @objc func pickWeekday(_ sender: NSButton) {
        guard let task else { return }
        setRepeat(When.Repeat(task).toggling(sender.tag))
        redraw()
    }

    /// A menu's title: its words, then ⌃⌄, in one colour.
    static func menuTitle(_ words: String, color: NSColor, font: NSFont) -> NSAttributedString {
        let title = NSMutableAttributedString(string: words + " ", attributes: [.font: font, .foregroundColor: color, .kern: -0.21])
        if let chevron = NSImage.icon("chevron.up.chevron.down", pointSize: 10, weight: .semibold, color: color) {
            let attachment = NSTextAttachment()
            attachment.image = chevron
            // Centred on the words' cap height (the attachment sits on the baseline).
            attachment.bounds = NSRect(x: 0, y: ((font.capHeight - chevron.size.height) / 2).rounded(), width: chevron.size.width, height: chevron.size.height)
            title.append(NSAttributedString(attachment: attachment))
        }
        return title
    }

    /// The day menu: a day before the due date at the same time, or Custom (fixed where it is now).
    @objc func pickDay(fromMenu sender: NSPopUpButton) {
        guard let tag = sender.selectedItem?.tag, let due = task?.dueDate else { return }
        switch When.summary(of: reminder) {
        case let .relative(offset, time) where tag == Int.max: saveFixed(day: When.shift(due, offset), time: time)
        case .fixed where tag == Int.max, .off: break
        case let .relative(_, time), let .fixed(_, time): saveRelative(offset: tag, time: time, due: due)
        }
    }

    @objc func pickTime(_ sender: NSDatePicker) { setTime(Self.time(of: sender.dateValue)) }

    /// A time: a relative reminder keeps its offset, a fixed one its day.
    func setTime(_ time: String) {
        guard let task else { return }
        switch When.summary(of: reminder) {
        case let .relative(offset, _): if let due = task.dueDate { saveRelative(offset: offset, time: time, due: due) }
        case let .fixed(day, _): saveFixed(day: day, time: time)
        case .off: break
        }
    }

    /// The month in a popover over the day button (the design's "Choose reminder date"); a pick
    /// saves the day, keeping the time, and closes it.
    @objc func showDayPicker(_ sender: NSButton) {
        let palette = model.palette
        let picker = ReminderDayPicker(palette: palette, firstWeekday: model.store.firstWeekday(), today: today)
        let day: String = switch When.summary(of: reminder) {
        case let .fixed(d, _): d
        case let .relative(o, _): task?.dueDate.map { When.shift($0, o) } ?? today
        case .off: today
        }
        picker.show(day: day)
        picker.onPick = { [weak self] picked in
            guard let self else { return }
            self.dayPopover?.performClose(nil)
            let time: String = switch When.summary(of: self.reminder) {
            case let .relative(_, t), let .fixed(_, t): t
            case .off: Self.time(of: self.timePicker.dateValue)
            }
            self.saveFixed(day: picked, time: time)
        }
        let popover = NSPopover()
        popover.contentViewController = picker
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        dayPopover = popover
    }

    func saveRelative(offset: Int, time: String, due: String) {
        guard ReminderRule.resolve(due: due, dayOffset: offset, time: time, zone: .current) > Date() else { return refuse() }
        let id = taskID
        edit { try await $0.setRelativeReminder(task: id, dayOffset: offset, time: time) }
        afterReminder()
    }

    func saveFixed(day: String, time: String) {
        let at = ReminderRule.at(day: day, time: time, zone: .current)
        guard at > Date() else { return refuse() }
        let id = taskID
        let iso = ReminderRule.iso(at)
        edit { try await $0.setReminder(task: id, at: iso) }
        afterReminder()
    }

    /// Never a reminder in the past without saying so.
    func refuse() {
        problem = String(localized: "That time has already passed. Pick a later one.")
        NSSound.beep()
        redraw()
    }

    /// Asks for notifications the first time; says so (with the way to Settings) when they're off.
    func afterReminder() {
        Task { @MainActor [weak self] in
            if await Notifications.permission() == .notAsked {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            let denied = await Notifications.permission() == .denied
            guard let self, denied != self.notificationsDenied else { return }
            self.notificationsDenied = denied
            self.redraw()
        }
    }

    @objc func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    /// Clear all: the due date and repeat and only my reminder, at once (no question, as the design).
    @objc func clearEverything() { clearNow() }

    func clearNow() {
        let id = taskID
        shownMonth = nil
        edit { try await $0.clearSchedule(task: id) }
    }

    // MARK: Keyboard and closing

    /// Esc closes the popover.
    override func cancelOperation(_ sender: Any?) {
        Self.shown?.performClose(sender)
    }

    func popoverDidClose(_ notification: Notification) {
        if let chip, let window = chip.window { window.makeFirstResponder(chip) }
        if Self.shown?.contentViewController === self { Self.shown = nil }
    }
}

/// A button with a fill of its own: about 9 clear at each side of its words and icon (AppKit and the drawing have some already).
final class PaddedButton: NSButton {
    static let left: CGFloat = 6, right: CGFloat = 8

    final class Cell: NSButtonCell {
        override func drawInterior(withFrame frame: NSRect, in view: NSView) {
            super.drawInterior(withFrame: NSRect(x: frame.minX + PaddedButton.left, y: frame.minY,
                                                 width: frame.width - PaddedButton.left - PaddedButton.right, height: frame.height), in: view)
        }
    }

    override class var cellClass: AnyClass? { get { Cell.self } set {} }
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + Self.left + Self.right, height: size.height)
    }
}

/// Custom…'s calendar: the month's name with arrows over the same grid as the due date's; days
/// already past can't be picked.
final class ReminderDayPicker: NSViewController {
    let palette: Palette
    let firstWeekday: Int
    let today: String
    var onPick: ((String) -> Void)?
    private var day = ""
    private var shown = ""
    private let monthTitle = NSTextField(labelWithString: "")
    let grid = MonthGrid()

    init(palette: Palette, firstWeekday: Int, today: String) {
        self.palette = palette
        self.firstWeekday = firstWeekday
        self.today = today
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let previous = NSButton(), next = NSButton()
        for (button, symbol, label, delta) in [(previous, "chevron.left", String(localized: "Previous month"), -1), (next, "chevron.right", String(localized: "Next month"), 1)] {
            button.image = NSImage.icon(symbol, label, pointSize: 11, weight: .semibold)
            button.isBordered = false
            button.contentTintColor = palette.fgPrimary
            button.tag = delta
            button.target = self
            button.action = #selector(stepMonth(_:))
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let header = NSStackView(views: [monthTitle, NSView(), previous, next])
        header.spacing = 2
        header.edgeInsets = NSEdgeInsets(top: 0, left: 11, bottom: 0, right: 6)
        header.heightAnchor.constraint(equalToConstant: 34).isActive = true
        grid.earliest = today
        grid.onPick = { [weak self] picked in self?.onPick?(picked) }
        grid.onBrowse = { [weak self] first in self?.shown = first; self?.draw() }
        let stack = NSStackView(views: [header, grid])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 6, right: 6)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true
        grid.widthAnchor.constraint(equalToConstant: DueDatePopover.width - 2 * DueDatePopover.inset - 12).isActive = true
        view = stack
        draw()
    }

    func show(day: String) {
        self.day = day
        shown = When.month(day, adding: 0)
        if isViewLoaded { draw() }
    }

    @objc func stepMonth(_ sender: NSButton) {
        shown = When.month(shown, adding: sender.tag)
        draw()
    }

    func draw() {
        grid.firstWeekday = firstWeekday
        grid.draw(month: shown, due: day, today: today, palette: palette)
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        monthTitle.attributedStringValue = NSAttributedString(string: f.string(from: DueDatePopover.date(day: shown)), attributes: [
            .font: palette.font(14, .semibold), .foregroundColor: palette.fgPrimary, .kern: -0.21,
        ])
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }
}

/// A rounded card on the popover's surface (radius 12).
final class WhenCard: NSView {
    var fill: NSColor = .white { didSet { layer?.backgroundColor = fill.cgColor } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func embed(_ content: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// Remind Me's row (34 tall): the bell 12 in (17, accent), the title at 37 (13), the switch at the
/// right. The whole row flips the switch. Its value (the summary) is for VoiceOver and the checks.
final class WhenRow: NSButton {
    private let icon = NSImageView()
    private let label: NSTextField
    private let valueLabel = NSTextField(labelWithString: "")
    private let toggle = WhenSwitch()
    private(set) var value = ""

    init(symbol: String, title: String) {
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        icon.image = NSImage.icon(symbol, pointSize: 12, weight: .medium)
        icon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [label, valueLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [icon, text, toggle])
        row.distribution = .fill
        row.spacing = DueDatePopover.textInset - 12 - 17
        row.setCustomSpacing(10, after: text)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: DueDatePopover.rowHeight),
            icon.widthAnchor.constraint(equalToConstant: 17),
        ])
        setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }

    // The labels inside don't take the click.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    func paint(value: String, set: Bool, palette: Palette) {
        self.value = value
        icon.contentTintColor = palette.buttons
        label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [.font: palette.font(13, .regular), .foregroundColor: palette.fgPrimary, .kern: -0.21])
        valueLabel.stringValue = value
        // The design shows the day and time in the lines under it, not here.
        valueLabel.isHidden = true
        toggle.paint(on: set, fill: set ? palette.buttons : palette.fillBase)
        setAccessibilityLabel(label.stringValue)
        setAccessibilityValue(set ? 1 : 0)
        setAccessibilityHelp(set ? value : nil)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// Remind me's switch, in the theme's colours (NSSwitch only takes the system accent). The row
/// around it takes the click; this only draws: a 36 x 20 capsule, a white knob.
final class WhenSwitch: NSView {
    private var on = false
    private var fill: NSColor = .clear

    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 20) }

    func paint(on: Bool, fill: NSColor) {
        self.on = on
        self.fill = fill
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: (bounds.height - 20) / 2)
        fill.setFill()
        NSBezierPath(roundedRect: track, xRadius: 10, yRadius: 10).fill()
        let knob = NSRect(x: on ? track.maxX - 18 : track.minX + 2, y: track.minY + 2, width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A month: two-letter weekdays (24 tall), then as many 34-point weeks as the
/// month has (four to six), in seven columns. Today has a light
/// circle in the accent, the due day a full one (both: full, and said as both), days of
/// the months either side dimmed. A click picks that day (`onPick`, "yyyy-MM-dd");
/// arrows move a day or a week, Page Up/Down a month (browsing calls `onBrowse`).
final class MonthGrid: NSView {
    var firstWeekday = 2
    var onPick: ((String) -> Void)?
    var onBrowse: ((String) -> Void)?
    private(set) var days: [DayCell] = []
    private var initials: [NSTextField] = []
    private(set) var shownMonth = ""
    /// Days before it can't be picked (the reminder's calendar); nil: any day.
    var earliest: String?
    static let cell: CGFloat = 27
    static let header: CGFloat = 22
    private var height: NSLayoutConstraint!
    /// The weeks drawn (the rest of the 42 cells are hidden).
    private(set) var weekCount = 6

    override init(frame: NSRect) {
        super.init(frame: frame)
        for _ in 0..<7 {
            let l = NSTextField(labelWithString: "")
            l.alignment = .center
            initials.append(l)
            addSubview(l)
        }
        for _ in 0..<42 {
            let d = DayCell()
            d.target = self
            d.action = #selector(picked(_:))
            d.grid = self
            days.append(d)
            addSubview(d)
        }
        height = heightAnchor.constraint(equalToConstant: Self.header + 6 * Self.cell)
        height.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.grid)
    }
    required init?(coder: NSCoder) { fatalError() }
    nonisolated override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let column = bounds.width / 7
        for (i, l) in initials.enumerated() {
            l.frame = NSRect(x: CGFloat(i) * column, y: 3, width: column, height: 16)
        }
        for (i, d) in days.enumerated() {
            d.frame = NSRect(x: CGFloat(i % 7) * column, y: Self.header + CGFloat(i / 7) * Self.cell, width: column, height: Self.cell)
        }
    }

    /// Draws the month `month` ("yyyy-MM-01") from the first weekday.
    func draw(month: String, due: String?, today: String, palette: Palette) {
        shownMonth = month
        var calendar = Calendar.current
        calendar.firstWeekday = firstWeekday
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let names = calendar.standaloneWeekdaySymbols
        for (i, l) in initials.enumerated() {
            let index = (firstWeekday - 1 + i) % 7
            l.attributedStringValue = NSAttributedString(string: String(symbols[index].prefix(2)), attributes: [
                .font: palette.font(11, DueDatePopover.w550), .foregroundColor: palette.fgSecondary, .kern: -0.21,
            ])
            l.setAccessibilityLabel(names[index])
        }
        let start = When.firstShown(month: month, firstWeekday: firstWeekday)
        weekCount = When.weeks(month: month, firstWeekday: firstWeekday).count
        height.constant = Self.header + CGFloat(weekCount) * Self.cell
        let thisMonth = month.prefix(7)
        let focusDay = [due, today, month].compactMap { $0 }.first { $0.prefix(7) == thisMonth } ?? month
        for (i, d) in days.enumerated() {
            let key = When.shift(start, i)
            d.day = key
            d.number = String(Int(key.suffix(2)) ?? 0)
            d.isToday = key == today
            d.isDue = key == due
            d.outside = key.prefix(7) != thisMonth
            d.isPast = earliest.map { key < $0 } ?? false
            d.isEnabled = !d.isPast
            d.palette = palette
            d.isHidden = i >= weekCount * 7
            d.isFocusTarget = key == focusDay
            var words = DueDatePopover.spoken(key)
            if d.isToday { words += ", " + String(localized: "today") }
            if d.isDue { words += ", " + String(localized: "due") }
            d.setAccessibilityLabel(words)
            d.setAccessibilityValue(d.isDue ? String(localized: "selected") : nil)
            d.needsDisplay = true
        }
    }

    @objc func picked(_ sender: DayCell) { onPick?(sender.day) }

    /// Keyboard: a day or a week either way, a month with Page Up/Down; another month browses there.
    func move(from day: String, key: UInt16, shift: Bool) -> Bool {
        let target: String
        switch key {
        case 123: target = When.shift(day, -1) // ←
        case 124: target = When.shift(day, 1) // →
        case 126: target = When.shift(day, -7) // ↑
        case 125: target = When.shift(day, 7) // ↓
        case 116: target = Self.addMonths(day, shift ? -12 : -1) // Page Up
        case 121: target = Self.addMonths(day, shift ? 12 : 1) // Page Down
        default: return false
        }
        if target.prefix(7) != shownMonth.prefix(7) { onBrowse?(When.month(target, adding: 0)) }
        if let cell = days.first(where: { $0.day == target && !$0.isHidden }) { window?.makeFirstResponder(cell) }
        return true
    }

    static func addMonths(_ day: String, _ n: Int) -> String {
        let first = When.month(day, adding: n)
        let next = When.month(day, adding: n + 1)
        let last = Int(When.shift(next, -1).suffix(2)) ?? 28
        return String(first.prefix(8)) + String(format: "%02d", min(Int(day.suffix(2)) ?? 1, last))
    }
}

/// One day in the month grid.
final class DayCell: NSButton {
    var day = ""
    var number = ""
    var isToday = false
    var isDue = false
    var outside = false
    /// Before the grid's earliest day: dimmed, and can't be picked.
    var isPast = false
    /// The day Tab lands on (the due day, else today, else the 1st): the grid is one tab stop.
    var isFocusTarget = false
    var palette: Palette?
    weak var grid: MonthGrid?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeKeyView: Bool { isFocusTarget || window?.firstResponder === self }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func keyDown(with event: NSEvent) {
        if grid?.move(from: day, key: event.keyCode, shift: event.modifierFlags.contains(.shift)) == true { return }
        if event.keyCode == 36 || event.keyCode == 49 { performClick(nil); return } // Return, Space
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let palette else { return }
        let side: CGFloat = 23
        let circle = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        // The set day as a selected tab: solid.base with the number in on.solid. Today the same
        // circle, light; its number stays fg.primary, which reads in every theme.
        if isDue || isToday {
            (isDue ? palette.solidBase : palette.solidBase.withAlphaComponent(When.todayTint(dark: palette.dark))).setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -1.5, dy: -1.5))
            ring.lineWidth = 2
            ring.stroke()
        }
        let ink: NSColor = isDue ? palette.onSolid : isToday ? palette.fgPrimary : outside || isPast ? palette.fgTertiary : palette.fgPrimary
        let font = palette.font(13, isDue || isToday ? DueDatePopover.w650 : .regular)
        let text = NSAttributedString(string: number, attributes: [.font: font, .foregroundColor: ink, .kern: -0.21])
        let size = text.size()
        // Numerals centred on the cap height (they have no descenders).
        let baseline = bounds.midY + font.capHeight / 2
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: baseline - font.ascender))
    }
    nonisolated override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
