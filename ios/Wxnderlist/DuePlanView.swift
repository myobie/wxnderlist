import SwiftUI
import UIKit
import UserNotifications
import WxCore

/// The to-do's When: a sheet on the theme's surface
/// colour, 19 in. The heading centred ("When", "Due Today", "Due Mon, Dec 14", or "Reminder" for a
/// reminder with no due date), Clear All on the left, Done on the right; a card with the month; a card
/// with Remind Me: a switch, and when it's on, a line with the day menu (Same day, days before,
/// Custom…) and the day it fires as a pill at its right (Custom… and an undated to-do's Date: a pill
/// that opens the month in a sheet), then Time as a pill that opens the wheel under it; a card with
/// Repeat (a menu at its right). Everything saves as it's picked and the sheet stays open; browsing
/// months writes nothing. It draws only from the store; the detent is this sheet's own place.
struct DuePlanView: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    let taskID: String

    /// The month shown ("yyyy-MM-01"; nil: the due month, or this one).
    @State private var shownMonth: String?
    @State private var detent: PresentationDetent = .height(628)
    /// The content's height: the sheet fits it, growing and shrinking as Remind me changes.
    @State private var fit: CGFloat = 628
    @State private var problem: String?
    /// Remind Me's time wheel open under its line.
    enum Opened { case time }
    @State private var opened: Opened?
    /// The reminder's own month open in a sheet (Custom…, or an undated to-do's Date).
    @State private var choosingDate = false
    /// The Reminder Date sheet's content height: the sheet fits it.
    @State private var dateSheetFit: CGFloat = 430
    /// The month browsed there (nil: the reminder's month).
    @State private var reminderMonth: String?
    @State private var notificationsDenied = false
    /// Repeat's Custom… was picked: its editor shows under Repeat (a repeat the menu can't show
    /// opens it on its own).
    @State private var customRepeat = false

    static let inset: CGFloat = 19
    static let rowHeight: CGFloat = 56
    static let pickerID = "when-opened-picker"

    /// The sheet fits its content up to the tallest a sheet can be (the window less its top inset and the
    /// gap a sheet keeps there); past that, the large sheet.
    static func detent(fitting height: CGFloat) -> PresentationDetent {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let tallest = (window?.bounds.height ?? 800) - (window?.safeAreaInsets.top ?? 60) - 12
        return height < tallest ? .height(height) : .large
    }

    var body: some View {
        let _ = session.version
        let swatch = session.swatch
        if let task = session.task(taskID) {
            let reminder = (try? session.store.reminder(forTask: taskID)) ?? nil
            let summary = When.summary(of: reminder)
            let today = Store.localDate()
            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 12) {
                    header(task, reminder: reminder, today: today, swatch: swatch)
                    monthCard(task, today: today, swatch: swatch)
                    remindCard(task, reminder: reminder, summary: summary, today: today, swatch: swatch)
                    repeatCard(task, today: today, swatch: swatch)
                }
                .padding(.horizontal, Self.inset)
                .padding(.top, 14)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit = $0.rounded(.up) }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(swatch.bgBase)
            // Taller than the screen (a picker open under its row): the large sheet, whose content scrolls.
            // A height detent past the screen would put the picker below the bottom edge, out of reach.
            .presentationDetents([Self.detent(fitting: fit), .large], selection: $detent)
            .presentationBackground(swatch.bgBase)
            .onChange(of: fit) { _, h in withAnimation { detent = Self.detent(fitting: h) } }
            .onChange(of: opened) { _, now in
                guard now != nil else { return }
                Task { try? await Task.sleep(for: .milliseconds(350)); withAnimation { scroller.scrollTo(Self.pickerID, anchor: .bottom) } }
            }
            }
            .sheet(isPresented: $choosingDate) {
                reminderDateSheet(task, summary: summary, today: today, swatch: swatch)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("When")
        }
    }

    // MARK: Header and shortcuts

    func header(_ task: TaskRecord, reminder: ReminderRecord?, today: String, swatch: Swatch) -> some View {
        ZStack {
            Text(When.heading(due: task.dueDate, today: today, reminder: reminder != nil))
                .font(.headline)
                .foregroundStyle(swatch.fgPrimary)
                .lineLimit(1)
                .padding(.horizontal, 92)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(task.dueDate.map { "Due \(Self.spoken($0))" } ?? (reminder != nil ? "Reminder" : "When"))
            HStack {
                if task.dueDate != nil || task.recurrenceType != nil || reminder != nil {
                    // At once, no question (the design).
                    Button("Clear All") { clearAll() }
                    .font(.body)
                    .foregroundStyle(swatch.fgDanger)
                    .frame(minHeight: 44)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .font(.headline)
                    .foregroundStyle(swatch.buttons)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
    }

    // MARK: Card 1: the month

    func monthCard(_ task: TaskRecord, today: String, swatch: Swatch) -> some View {
        VStack(spacing: 0) {
            let shown = shownMonth ?? When.month(task.dueDate ?? today, adding: 0)
            HStack(spacing: 0) {
                Text(Self.monthTitle(shown)).font(.title3.weight(.semibold)).foregroundStyle(swatch.fgPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { shownMonth = When.month(shown, adding: -1) } label: { WxImage("chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous month")
                Button { shownMonth = When.month(shown, adding: 1) } label: { WxImage("chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next month")
                    .foregroundStyle(swatch.buttons)
            }
            .foregroundStyle(swatch.buttons)
            .padding(.leading, 15)
            .padding(.trailing, 4)
            .padding(.top, 8)
            .frame(height: 56)
            MonthGridView(month: shown, due: task.dueDate, today: today, firstWeekday: session.store.firstWeekday(), swatch: swatch) { day in
                // A day: due then; the due day again takes the due date off (and a repeat with it).
                shownMonth = nil
                setDue(task.dueDate == day ? nil : day)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .background(RoundedRectangle(cornerRadius: 16).fill(swatch.bgRaised))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    static func monthTitle(_ month: String) -> String { date(day: month).formatted(.dateTime.month(.wide).year()) }

    // MARK: Card 2: Remind Me

    /// The switch; on, the day line (dated: the menu and the day it fires; undated: Date) and Time.
    func remindCard(_ task: TaskRecord, reminder: ReminderRecord?, summary: When.Summary, today: String, swatch: Swatch) -> some View {
        let due = task.dueDate
        let time: String = switch summary {
        case .off: "09:00"
        case let .relative(_, t), let .fixed(_, t): t
        }
        let fixedDay: String? = if case let .fixed(day, _) = summary { day } else { nil }
        let now = Date()
        func past(_ day: String, _ t: String) -> Bool { ReminderRule.at(day: day, time: t, zone: .current) < now }
        let relativeOffset: Int? = if case let .relative(o, _) = summary { o } else { nil }
        let firesOn: String = switch summary {
        case let .relative(o, _): due.map { When.shift($0, o) } ?? today
        case let .fixed(day, _): day
        case .off: due ?? today
        }
        let value = When.summary(summary, task: task, today: today)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                WxImage("bell").foregroundStyle(swatch.buttons)
                    .padding(.trailing, 8)
                Text("Remind Me").foregroundStyle(swatch.fgPrimary)
                Spacer(minLength: 8)
                Toggle("Remind Me", isOn: Binding(get: { reminder != nil }, set: { _ in switchRemind(task, on: reminder == nil, today: today) }))
                    .labelsHidden()
                    .tint(swatch.buttons)
            }
            .padding(.leading, 13)
            .padding(.trailing, 12)
            .frame(minHeight: Self.rowHeight)
            .accessibilityElement(children: .combine)
            .accessibilityValue(reminder != nil ? value : "Off")
            if reminder != nil {
                VStack(alignment: .leading, spacing: 0) {
                    let dayWords = When.shortDate(firesOn, today: today)
                    if let due {
                        line(swatch: swatch) {
                            dayMenu(due: due, time: time, relativeOffset: relativeOffset, custom: fixedDay != nil, today: today, past: past, swatch: swatch)
                            Spacer(minLength: 8)
                            if fixedDay != nil {
                                pill(dayWords, swatch: swatch) { reminderMonth = nil; choosingDate = true }
                                    .accessibilityLabel("Reminder date")
                            } else {
                                pill(dayWords, swatch: swatch).accessibilityLabel("Reminder date")
                            }
                        }
                    } else {
                        line(swatch: swatch) {
                            Text("Date").foregroundStyle(swatch.fgPrimary)
                            Spacer(minLength: 8)
                            pill(dayWords, swatch: swatch) { reminderMonth = nil; choosingDate = true }
                                .accessibilityLabel("Reminder date")
                        }
                    }
                    line(swatch: swatch) {
                        Text("Time").foregroundStyle(swatch.fgPrimary)
                        Spacer(minLength: 8)
                        pill(time, accent: opened == .time, swatch: swatch) { withAnimation { opened = opened == .time ? nil : .time } }
                            .accessibilityLabel("Reminder time")
                            .accessibilityHint(opened == .time ? "Closes the time wheel" : "Opens the time wheel")
                    }
                    if opened == .time {
                        DatePicker("Reminder time", selection: Binding(get: { Self.date(time: time) },
                                                                     set: { setTime(Self.time(of: $0), summary: summary, due: due) }),
                                   displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .datePickerStyle(.wheel)
                            .frame(maxWidth: .infinity)
                            .id(Self.pickerID)
                    }
                    let zone = reminder.flatMap { When.zoneNote($0, here: .current) }
                    let snoozed = reminder.flatMap { When.snoozeNote($0, due: due) }
                    let words = problem ?? (notificationsDenied ? "Notifications are off for Wxnderlist, so this reminder won't alert you." : nil)
                    if zone != nil || snoozed != nil || words != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            if let snoozed { Label(snoozed, icon: "bell").font(.footnote).foregroundStyle(swatch.fgSecondary) }
                            if let zone { Label(zone, icon: "globe").font(.footnote).foregroundStyle(swatch.fgSecondary) }
                            if let words { Text(words).font(.footnote).foregroundStyle(problem != nil ? swatch.fgDanger : swatch.fgSecondary) }
                            if problem == nil, notificationsDenied, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                Button("Open Settings") { UIApplication.shared.open(url) }.font(.footnote.weight(.semibold)).foregroundStyle(swatch.buttons)
                            }
                        }
                        .padding(.leading, 45)
                        .padding(.trailing, 12)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16).fill(swatch.bgRaised))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// Custom…'s and Date's month, in a sheet titled Reminder Date: a pick saves the day (keeping the
    /// time) and closes it. Days already past can't be picked.
    func reminderDateSheet(_ task: TaskRecord, summary: When.Summary, today: String, swatch: Swatch) -> some View {
        let time: String = switch summary {
        case .off: "09:00"
        case let .relative(_, t), let .fixed(_, t): t
        }
        let day: String = switch summary {
        case let .fixed(d, _): d
        case let .relative(o, _): task.dueDate.map { When.shift($0, o) } ?? today
        case .off: today
        }
        let shown = reminderMonth ?? When.month(day, adding: 0)
        return VStack(spacing: 0) {
            Text("Reminder Date").font(.headline).foregroundStyle(swatch.fgPrimary)
                .frame(height: 52)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                Text(Self.monthTitle(shown)).font(.title3.weight(.semibold)).foregroundStyle(swatch.fgPrimary)
                Spacer()
                Button { reminderMonth = When.month(shown, adding: -1) } label: { WxImage("chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous month")
                Button { reminderMonth = When.month(shown, adding: 1) } label: { WxImage("chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next month")
            }
            .foregroundStyle(swatch.buttons)
            .padding(.leading, 15)
            .padding(.trailing, 4)
            MonthGridView(month: shown, due: day, today: today, firstWeekday: session.store.firstWeekday(), swatch: swatch, earliest: today) { picked in
                choosingDate = false
                saveFixed(day: picked, time: time)
            }
            .padding(.horizontal, 10)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dateSheetFit = $0.rounded(.up) }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(dateSheetFit)])
        .presentationBackground(swatch.bgRaised)
        .presentationDragIndicator(.visible)
    }

    /// A value in a rounded pill (the system's compact picker look): the day, the time. With an action,
    /// a button; the time's pill is in the accent while its wheel is open.
    @ViewBuilder
    func pill(_ words: String, accent: Bool = false, swatch: Swatch, action: (() -> Void)? = nil) -> some View {
        let face = Text(words)
            .monospacedDigit()
            .foregroundStyle(accent ? swatch.buttons : swatch.fgPrimary)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(swatch.fillBase))
        if let action {
            Button(action: action) { face.frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            face.accessibilityValue(words)
        }
    }

    /// A line in Remind Me (60 tall), as in an iOS list: from 45 (under Remind Me's title), a
    /// hairline above it from there to the edge.
    func line<C: View>(swatch: Swatch, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 8) { content() }
            .padding(.leading, 45)
            .padding(.trailing, 12)
            .frame(minHeight: 60)
            .overlay(alignment: .top) { Rectangle().fill(swatch.fillBase).frame(height: 1).padding(.leading, 45) }
    }

    /// A menu's value as iOS draws a pop-up button: the words and ⌃⌄.
    func menuValue(_ words: String, ink: Color, chevron: Color, swatch: Swatch) -> some View {
        HStack(spacing: 6) {
            Text(words).lineLimit(1).foregroundStyle(ink)
            WxImage("chevron.up.chevron.down", size: .iconSmall).foregroundStyle(chevron)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: Rows

    // MARK: Card 3: Repeat

    /// Repeat (56 tall): the icon 13 in (24, accent), its title at 45, and at the right a menu of the
    /// choices (the one there is checked) and Custom…, its value in the secondary colour with ⌃⌄.
    /// Custom… (or a repeat the menu can't show) opens the editor under it: Every [n] [unit], a
    /// weekly one's days (at least one stays on), and the repeat in words.
    func repeatCard(_ task: TaskRecord, today: String, swatch: Swatch) -> some View {
        let now = When.Repeat(task)
        let editing = customRepeat || now.needsEditor
        let current = editing ? "custom" : Self.repeatValue(task.recurrenceType, task.recurrenceInterval)
        let choices = When.repeatChoices
        let value = editing ? String(localized: "Custom") : When.repeatLabel(type: task.recurrenceType, interval: task.recurrenceInterval)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                WxImage("repeat").foregroundStyle(swatch.buttons)
                    .padding(.trailing, 8)
                    .accessibilityHidden(true)
                Text("Repeat").foregroundStyle(swatch.fgPrimary).layoutPriority(1)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Menu {
                    Picker("Repeat", selection: Binding(get: { current }, set: { picked in
                        if picked == "custom" { return startCustom(task, today: today) }
                        guard let c = choices.first(where: { Self.repeatValue($0.type, $0.interval) == picked }) else { return }
                        customRepeat = false
                        setRepeat(When.Repeat(type: c.type, interval: c.interval))
                    })) {
                        ForEach(choices, id: \.label) { c in
                            Text(c.label).tag(Self.repeatValue(c.type, c.interval))
                        }
                        Text("Custom…").tag("custom")
                    }
                    .pickerStyle(.inline)
                } label: {
                    menuValue(value, ink: swatch.fgSecondary, chevron: swatch.fgSecondary, swatch: swatch)
                }
                .accessibilityLabel("Repeat")
                .accessibilityValue(value)
                .accessibilityIdentifier("when-repeat")
            }
            .frame(minHeight: Self.rowHeight)
            .padding(.leading, 13)
            .padding(.trailing, 12)
            if editing {
                // As Remind Me's lines: from 45 (under the title), a hairline above from there to the edge.
                customEditor(task, repeat: now, today: today, swatch: swatch)
                    .padding(.leading, 45)
                    .padding(.trailing, 12)
                    .overlay(alignment: .top) { Rectangle().fill(swatch.fillBase).frame(height: 1).padding(.leading, 45) }
            }
            if task.recurrenceType != nil {
                countsFrom(task, swatch: swatch)
                    .frame(minHeight: Self.rowHeight)
                    .padding(.leading, 45)
                    .padding(.trailing, 12)
                    .overlay(alignment: .top) { Rectangle().fill(swatch.fillBase).frame(height: 1).padding(.leading, 45) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16).fill(swatch.bgRaised))
    }

    /// What a repeat counts from, a menu as Repeat's: its due date, or the day it's completed.
    func countsFrom(_ task: TaskRecord, swatch: Swatch) -> some View {
        let id = task.id, completed = task.repeatsFromCompletion
        return HStack(spacing: 0) {
            Text(When.countsFrom).foregroundStyle(swatch.fgPrimary).layoutPriority(1)
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker(When.countsFrom, selection: Binding(get: { completed }, set: { picked in
                    session.perform { try await $0.setRepeatFrom(task: id, completed: picked) }
                })) {
                    ForEach([false, true], id: \.self) { Text(When.countsFromLabel(completed: $0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                menuValue(When.countsFromLabel(completed: completed), ink: swatch.fgSecondary, chevron: swatch.fgSecondary, swatch: swatch)
            }
            .accessibilityLabel(When.countsFrom)
            .accessibilityValue(When.countsFromLabel(completed: completed))
            .accessibilityIdentifier("when-counts-from")
        }
    }

    /// Custom…'s editor: Every [n] [unit]; for weeks the seven days; the repeat in words.
    func customEditor(_ task: TaskRecord, repeat now: When.Repeat, today: String, swatch: Swatch) -> some View {
        let n = now.interval ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Every").foregroundStyle(swatch.fgPrimary)
                Spacer(minLength: 8)
                // (− and +, no keyboard: this sheet fits its content, and a keyboard in it kept it moving.)
                Stepper(value: Binding(get: { n }, set: { setRepeat(now.every($0)) }), in: 1...When.Repeat.maxInterval) {
                    Text("\(n)").monospacedDigit().foregroundStyle(swatch.fgPrimary)
                }
                .fixedSize()
                .accessibilityLabel("Every")
                .accessibilityValue("\(n)")
                .accessibilityIdentifier("when-every")
                Menu {
                    Picker("Unit", selection: Binding(get: { now.type ?? "week" }, set: { unit in
                        setRepeat(now.unit(unit, due: task.dueDate, today: today))
                    })) {
                        ForEach(When.Repeat.units, id: \.self) { unit in
                            Text(When.Repeat.unitWord(unit, n)).tag(unit)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    // Plain, as Repeat's menu and Remind Me's day menu.
                    menuValue(When.Repeat.unitWord(now.type ?? "week", n), ink: swatch.fgSecondary, chevron: swatch.fgSecondary, swatch: swatch)
                        .frame(minHeight: 44)
                }
                .accessibilityLabel("Unit")
                .accessibilityValue(When.Repeat.unitWord(now.type ?? "week", n))
                .accessibilityIdentifier("when-unit")
            }
            if now.type == "week" {
                HStack(spacing: 0) {
                    ForEach(1...7, id: \.self) { day in
                        let on = now.days?.contains(day) == true
                        Button {
                            setRepeat(now.toggling(day))
                        } label: {
                            Text(String(When.weekdayShort[day - 1].prefix(1)))
                                .font(.subheadline.weight(.medium))
                                // A chosen day as the calendar's set day: solid.base, its letter in on.solid.
                                .foregroundStyle(on ? swatch.onSolid : swatch.fgPrimary)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(on ? swatch.solidBase : Color.clear))
                                .overlay(Circle().strokeBorder(on ? Color.clear : swatch.borderSubtle))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(When.weekdayShort[day - 1])
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("when-day-\(day)")
                        if day < 7 { Spacer(minLength: 0) }
                    }
                }
            }
            Text(now.label)
                .font(.footnote)
                .foregroundStyle(swatch.fgSecondary)
                .accessibilityIdentifier("when-repeat-result")
        }
        .padding(.vertical, 12)
    }

    /// Remind Me's day on a dated to-do: On due date, days before (past ones can't be picked), Custom.
    func dayMenu(due: String, time: String, relativeOffset: Int?, custom: Bool, today: String, past: @escaping (String, String) -> Bool, swatch: Swatch) -> some View {
        Menu {
            ForEach(When.offsetChoices, id: \.dayOffset) { choice in
                let day = When.shift(due, choice.dayOffset)
                Button {
                    saveRelative(offset: choice.dayOffset, time: time, due: due)
                } label: {
                    if relativeOffset == choice.dayOffset { Label(choice.label, icon: "checkmark") } else { Text(choice.label) }
                    Text(When.shortDate(day, today: today))
                }
                .disabled(relativeOffset != choice.dayOffset && past(day, time))
            }
            Divider()
            Button {
                // Custom: fixed where it is now.
                if let o = relativeOffset { saveFixed(day: When.shift(due, o), time: time) }
            } label: {
                if custom { Label("Custom…", icon: "checkmark") } else { Text("Custom…") }
            }
        } label: {
            menuValue(relativeOffset.map { When.offsetWords($0) } ?? "Custom", ink: custom ? swatch.buttons : swatch.fgPrimary, chevron: swatch.fgSecondary, swatch: swatch)
        }
        .accessibilityLabel("Remind me on")
        .accessibilityValue(relativeOffset.map { When.offsetWords($0) } ?? "Custom")
    }

    // MARK: Writes

    /// Remind me's switch: off removes my reminder; on makes one (fixtures/when.json switch_on).
    func switchRemind(_ task: TaskRecord, on: Bool, today: String) {
        let id = taskID
        problem = nil
        guard on else {
            opened = nil
            return session.perform { try await $0.clearReminder(task: id) }
        }
        switch When.switchOn(due: task.dueDate, today: today, now: Self.time(of: Date())) {
        case let .relative(offset, time): if let due = task.dueDate { saveRelative(offset: offset, time: time, due: due) }
        case let .fixed(day, time): saveFixed(day: day, time: time)
        case .off: break
        }
    }

    func setDue(_ day: String?) {
        let id = taskID
        problem = nil
        session.perform { try await $0.setDueDate(task: id, day) }
    }

    /// Repeat to-do: picked and saved. Nothing repeats without a date: an undated to-do becomes due today.
    func setRepeat(_ r: When.Repeat) {
        let id = taskID
        session.perform { try await $0.setRepeat(task: id, r.type, r.interval, days: r.days) }
    }

    /// Custom…: the editor opens on this repeat (Never: every week on the due date's day).
    func startCustom(_ task: TaskRecord, today: String) {
        customRepeat = true
        let started = When.Repeat(task).started(due: task.dueDate, today: today)
        if started != When.Repeat(task) { setRepeat(started) }
    }

    /// A time: a relative reminder keeps its offset, a fixed one its day.
    func setTime(_ time: String, summary: When.Summary, due: String?) {
        switch summary {
        case let .relative(offset, _): if let due { saveRelative(offset: offset, time: time, due: due) }
        case let .fixed(day, _): saveFixed(day: day, time: time)
        case .off: break
        }
    }

    func saveRelative(offset: Int, time: String, due: String) {
        guard ReminderRule.resolve(due: due, dayOffset: offset, time: time, zone: .current) > Date() else { return refuse() }
        let id = taskID
        problem = nil
        session.perform { try await $0.setRelativeReminder(task: id, dayOffset: offset, time: time) }
        afterReminder()
    }

    func saveFixed(day: String, time: String) {
        let at = ReminderRule.at(day: day, time: time, zone: .current)
        guard at > Date() else { return refuse() }
        let id = taskID
        let iso = ReminderRule.iso(at)
        problem = nil
        session.perform { try await $0.setReminder(task: id, at: iso) }
        afterReminder()
    }

    /// Never a reminder in the past without saying so.
    func refuse() {
        problem = "That time has already passed. Pick a later one."
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    /// Asks for notifications the first time; says so (with the way to Settings) when they're off.
    func afterReminder() {
        Task { @MainActor in
            if await Notifications.permission() == .notAsked {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            notificationsDenied = await Notifications.permission() == .denied
        }
    }

    /// Clear all: the due date and repeat and only my reminder (never anyone else's).
    func clearAll() {
        let id = taskID
        problem = nil
        opened = nil
        session.perform { try await $0.clearSchedule(task: id) }
    }

    // MARK: Words and dates

    /// "week:2", or "" for Never.
    static func repeatValue(_ type: String?, _ interval: Int?) -> String { type.map { "\($0):\(interval ?? 1)" } ?? "" }

    static func spoken(_ day: String) -> String { date(day: day).formatted(date: .complete, time: .omitted) }

    static func date(day: String) -> Date {
        let p = day.split(separator: "-").compactMap { Int($0) }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) ?? Date()
    }

    static func date(time: String) -> Date {
        let p = time.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: p.first ?? 9, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
    }

    static func time(of date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// A month: two-letter weekdays (28 tall), then as many 46-point weeks as the month
/// has, in seven columns. Today has a light 42-point circle in the theme accent (solid.base), its number
/// semibold; the due day a full one (both: full, and said as both), the months either side dimmed.
/// A tap picks that day ("yyyy-MM-dd"); the parent takes the due date off when it's
/// the due day already.
struct MonthGridView: View {
    let month: String
    let due: String?
    let today: String
    let firstWeekday: Int
    let swatch: Swatch
    /// The first day that can be picked ("yyyy-MM-dd"; nil: any). Days before it are dimmed and do nothing,
    /// as a reminder can't be in the past.
    var earliest: String? = nil
    let pick: (String) -> Void

    var body: some View {
        let weeks = When.weeks(month: month, firstWeekday: firstWeekday)
        let symbols = Calendar.current.shortStandaloneWeekdaySymbols
        let names = Calendar.current.standaloneWeekdaySymbols
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    let index = (firstWeekday - 1 + i) % 7
                    Text(symbols[index].uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(swatch.fgSecondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .accessibilityLabel(names[index])
                }
            }
            ForEach(weeks, id: \.first) { week in
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { day in
                        let isDue = day == due, isToday = day == today
                        let outside = day.prefix(7) != month.prefix(7)
                        let past = earliest.map { day < $0 } ?? false
                        Button { pick(day) } label: {
                            Text("\(Int(day.suffix(2)) ?? 0)")
                                .font(.title3.weight(isDue || isToday ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isDue ? swatch.onSolid : isToday ? swatch.fgPrimary : outside || past ? swatch.fgTertiary : swatch.fgPrimary)
                                .opacity(past && !isDue ? 0.5 : 1)
                                .frame(width: 42, height: 42)
                                // The set day: a selected tab (solid.base, on.solid). Today: the same circle, light.
                                .background(Circle().fill(isDue ? swatch.solidBase : isToday ? swatch.solidBase.opacity(When.todayTint(dark: swatch.dark)) : .clear))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(past)
                        .accessibilityLabel([DuePlanView.spoken(day), isToday ? "today" : nil, isDue ? "due" : nil].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityAddTraits(isDue ? .isSelected : [])
                        .accessibilityIdentifier("day-\(day)")
                    }
                }
            }
        }
    }
}
