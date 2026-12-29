import AppKit
import WxCore

/// Settings ▸ Agents, the same page as on the web and the iPhone (docs/your-claude.md): down the
/// left "Apps acting as you" (signed in as you) and Connect App, then "Agents" (yours) and Add Agent;
/// beside it the one chosen. Drawn from `Agents` (the server's answer), this window's `AgentsPaneSession`
/// (what's chosen, shown once, confirmations in place, errors) and `AgentsDirectory`'s rules.
/// No alerts or sheets: everything happens in the pane.
@MainActor
final class AgentsPaneController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    static let size = NSSize(width: 760, height: 520)
    static let sidebarWidth: CGFloat = 200
    static let detailWidth: CGFloat = 470

    /// A row down the left: a heading, an app or agent (its name and a line under it),
    /// and what adds one, last in its group (Connect App, Add Agent).
    enum SidebarRow: Equatable {
        case header(String), item(AgentsItem, String, String), adding(AgentsItem, String)
    }

    let model: AppModel
    var session = AgentsPaneSession()
    private(set) var rows: [SidebarRow] = []
    let table = NSTableView()
    let detail = NSStackView()
    private let detailScroll = NSScrollView()
    /// Drawing selects the chosen row: that isn't a choice.
    private var drawing = false
    /// What the detail was last drawn from: redrawn only when it changes (a name being typed stays).
    private var drawnKey: String?
    /// The detail's controls the checks read (bin/mac-check), by what they are.
    private(set) var parts: [String: NSView] = [:]
    let nameField = NSTextField(string: "")

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Agents")
    }

    required init?(coder: NSCoder) { fatalError() }

    var work: Agents? { Agents.shared }
    var directory: AgentsDirectory { AgentsDirectory(agents: work?.agents, connections: work?.connections) }
    var showing: AgentsItem { directory.showing(session.chosen) }
    var chosenAgent: Agent? { if case .agent(let id) = showing { directory.agent(id) } else { nil } }
    var chosenApp: MCPConnections.App? { if case .app(let id) = showing { directory.app(id) } else { nil } }
    /// The lists and folders an agent is on, and where it could be added.
    func places(_ agentID: String) -> [AgentPlace] { (try? model.store.places(ofAgent: agentID, me: model.me)) ?? [] }
    func placesToAdd(_ agentID: String) -> [AgentPlace] { (try? model.store.placesToAdd(agent: agentID, me: model.me)) ?? [] }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        let column = NSTableColumn(identifier: .init("name"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 24
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(String(localized: "Agents and apps"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 12
        detail.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        detail.translatesAutoresizingMaskIntoConstraints = false
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(detail)
        detailScroll.documentView = flipped
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        for v in [scroll, divider, detailScroll] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            // Its size comes from inside (as the other panes' does): the list's height and the detail's width.
            scroll.heightAnchor.constraint(equalToConstant: Self.size.height - 24),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            detailScroll.widthAnchor.constraint(equalToConstant: Self.size.width - Self.sidebarWidth - 25),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scroll.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 12),
            detailScroll.topAnchor.constraint(equalTo: root.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            flipped.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            flipped.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            flipped.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            detail.topAnchor.constraint(equalTo: flipped.topAnchor),
            detail.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])
        // The agent's name, drawn as its title; click it to rename.
        nameField.target = self
        nameField.action = #selector(renamed(_:))
        nameField.font = .systemFont(ofSize: 22, weight: .bold)
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.setAccessibilityLabel(String(localized: "Agent name"))
        nameField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        view = root
        preferredContentSize = Self.size
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    // MARK: Drawing

    func reload() {
        guard isViewLoaded else { return }
        let directory = self.directory
        let showing = directory.showing(session.chosen)
        drawSidebar(directory, showing)
        drawDetail(directory, showing)
    }

    private func drawSidebar(_ d: AgentsDirectory, _ showing: AgentsItem) {
        drawing = true
        defer { drawing = false }
        func t(_ s: String) -> String { String(localized: String.LocalizationValue(s)) }
        var next: [SidebarRow] = [.header(t(AgentsDirectory.connectedApps))]
        next += d.apps.map { .item(.app($0.id), $0.name, t(AgentsDirectory.access($0))) }
        next += [.adding(.connect, t(AgentsDirectory.connect)), .header(t(AgentsDirectory.agentsTitle))]
        next += d.agents.map { .item(.agent($0.id), $0.name, d.used($0)) }
        next.append(.adding(.add, t(AgentsDirectory.add)))
        if next != rows {
            rows = next
            table.reloadData()
        }
        let row = rows.firstIndex {
            switch $0 {
            case .item(let item, _, _), .adding(let item, _): item == showing
            case .header: false
            }
        }
        if table.selectedRow != row ?? -1 {
            if let row { table.selectRowIndexes([row], byExtendingSelection: false) } else { table.deselectAll(nil) }
        }
    }

    /// The detail, made again from state whenever what it shows changes (not while a name is being typed).
    private func drawDetail(_ d: AgentsDirectory, _ showing: AgentsItem) {
        let where_: ([AgentPlace], [AgentPlace]) = if case .agent(let id) = showing { (places(id), placesToAdd(id)) } else { ([], []) }
        let key = String(describing: (showing, session, d, where_))
        if key == drawnKey { return }
        if nameField.currentEditor() != nil, case .agent(let id) = showing, drawnKey?.contains(id) == true { return }
        drawnKey = key
        parts = [:]
        for v in detail.arrangedSubviews { v.removeFromSuperview() }
        switch showing {
        case .connect: drawConnect()
        case .add: drawAdd()
        case .app(let id): if let app = d.app(id) { drawApp(app) }
        case .agent(let id): if let agent = d.agent(id) { drawAgent(agent, d) }
        }
        // What was just asked is in view, whatever it's under.
        if let asked = parts["confirmPlace"] {
            detail.layoutSubtreeIfNeeded()
            asked.scrollToVisible(asked.bounds.insetBy(dx: 0, dy: -12))
        }
    }

    private func add(_ view: NSView, _ part: String? = nil) {
        detail.addArrangedSubview(view)
        if let part { parts[part] = view }
    }

    /// A heading and the rows under it.
    private func section(_ title: String, _ rows: [NSView], note: String? = nil, _ part: String? = nil) {
        let view = SettingsWindowController.section(title, SettingsGroup(rows), note: note)
        view.widthAnchor.constraint(equalToConstant: Self.detailWidth).isActive = true
        add(view, part)
    }

    /// A name and a line under it.
    private func twoLines(_ name: String, _ line: String) -> NSStackView {
        let label = NSTextField(labelWithString: name)
        label.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [label, note(line)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 0, bottom: 7, right: 0)
        return stack
    }

    private func title(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 22, weight: .bold)
        return label
    }

    /// A button that takes something away (Disconnect App…, Delete Agent…).
    private func destructive(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.hasDestructiveAction = true
        b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        return b
    }

    /// The question in place of the button that asked it: its words, Cancel, and the button that does it.
    private func question(_ words: String, _ title: String, _ action: Selector) -> NSView {
        let buttons = row([button(String(localized: "Cancel"), #selector(cancelConfirm)), destructive(title, action)])
        let stack = NSStackView(views: [note(words, color: .labelColor), buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        return stack
    }

    /// An app's logo with its mark this large, in the colour of what it's on; `gap` is the space after it, before words.
    static func logoImage(_ logo: AppLogo, size: CGFloat, gap: CGFloat = 0) -> NSImage {
        let image = NSImage(size: NSSize(width: size + gap, height: size), flipped: false) { rect in
            let width = logo.width(mark: size)
            NSImage(named: logo.asset)?.draw(in: NSRect(x: rect.minX + (size - width) / 2, y: rect.midY - width / 2, width: width, height: width))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// An app's logo on a tile, or an agent's face (its hexagon, eyes still: AgentAvatar).
    static func icon(_ item: AgentsItem, name: String, size: CGFloat, color: AgentColor? = nil) -> NSView {
        if case .agent(let id) = item {
            let face = NSImageView(image: AgentFaceDrawing.image(color ?? AgentColor.of(key: nil, id: id), size: size, dark: Palette.systemDark))
            face.translatesAutoresizingMaskIntoConstraints = false
            face.widthAnchor.constraint(equalToConstant: size).isActive = true
            face.heightAnchor.constraint(equalToConstant: size).isActive = true
            return face
        }
        let view = NSBox()
        view.boxType = .custom
        view.borderWidth = 0
        view.cornerRadius = size / 4
        view.fillColor = .secondarySystemFill
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: size).isActive = true
        view.heightAnchor.constraint(equalToConstant: size).isActive = true
        let logo = AgentsDirectory.logo(app: name)
        let glyph = NSImageView(image: logo.map { logoImage($0, size: size * 0.6) } ?? NSImage.icon(AppLogo.other, pointSize: size * 0.5) ?? NSImage())
        glyph.symbolConfiguration = .init(pointSize: size * 0.5, weight: .regular)
        glyph.contentTintColor = .labelColor
        glyph.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glyph)
        NSLayoutConstraint.activate([glyph.centerXAnchor.constraint(equalTo: view.centerXAnchor), glyph.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        return view
    }

    private func note(_ text: String, color: NSColor = .secondaryLabelColor, width: CGFloat = detailWidth) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = color
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    private func error(_ control: AgentsPaneSession.Control, _ id: String = "") {
        if let message = session.error(control, id) { add(note(message, color: .systemRed), "error.\(control.rawValue)") }
    }

    private func button(_ title: String, _ action: Selector, tag: String? = nil) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        if let tag { b.identifier = .init(tag) }
        return b
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    /// Text to read and copy (a prompt, a token, the address): selectable, monospaced, wrapping.
    private func copyable(_ text: String, part: String, width: CGFloat = detailWidth) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        parts[part] = field
        return field
    }

    private func drawConnect() {
        func t(_ s: String) -> String { String(localized: String.LocalizationValue(s)) }
        let head = NSStackView(views: [title(t(ConnectAssistant.title)), note(t(ConnectAssistant.note))])
        head.orientation = .vertical
        head.alignment = .leading
        head.spacing = 4
        add(head)
        let picker = NSSegmentedControl(labels: ConnectAssistant.allCases.map { t($0.name) }, trackingMode: .selectOne, target: self, action: #selector(assistantPicked(_:)))
        picker.segmentDistribution = .fillEqually
        for (i, app) in ConnectAssistant.allCases.enumerated() { picker.setImage(app.logo.map { Self.logoImage($0, size: 13, gap: 4) }, forSegment: i) }
        picker.selectedSegment = ConnectAssistant.allCases.firstIndex(of: session.connecting) ?? 0
        picker.setAccessibilityLabel(String(localized: "App"))
        picker.widthAnchor.constraint(equalToConstant: Self.detailWidth).isActive = true
        add(picker, "assistant")
        for (i, step) in session.connecting.steps.enumerated() {
            var under: [NSView] = step.text.map { [note(t($0), width: Self.detailWidth - 24)] } ?? []
            if i == 0 {
                let address = copyable(work?.connections?.url ?? String(localized: "Needs a connection"), part: "address")
                let copy = button(String(localized: "Copy"), #selector(copyAddress))
                copy.image = NSImage.icon("doc.on.doc")
                copy.imagePosition = .imageLeading
                copy.isEnabled = work?.connections != nil
                let box = SettingsGroup([SettingsGroup.row([address], [copy])])
                box.widthAnchor.constraint(equalToConstant: Self.detailWidth - 24).isActive = true
                under = [box]
            }
            if i == 1, let open = session.connecting.open {
                let go = button(t(open.title), #selector(openVendor(_:)), tag: open.url)
                go.image = session.connecting.logo.map { Self.logoImage($0, size: 13, gap: 4) }
                let words = NSMutableAttributedString(string: t(open.title) + " ")
                let arrow = NSTextAttachment()
                arrow.image = NSImage.icon("arrow.up.right")
                words.append(NSAttributedString(attachment: arrow))
                words.addAttributes([.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.controlTextColor], range: NSRange(location: 0, length: words.length))
                go.attributedTitle = words
                go.setAccessibilityLabel(t(open.title))
                go.imagePosition = .imageLeading
                under.append(go)
                parts["vendor.\(open.url)"] = go
            }
            let number = NSTextField(labelWithString: "\(i + 1)")
            number.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            number.textColor = .controlAccentColor
            number.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let words = NSStackView(views: [SettingsGroup.heading(t(step.title))] + under)
            words.orientation = .vertical
            words.alignment = .leading
            words.spacing = 8
            let line = row([number, words])
            line.alignment = .firstBaseline
            add(line, "step.\(i + 1)")
        }
    }

    private func drawAdd() {
        add(title(String(localized: "Add an agent")))
        let name = NSTextField(string: "")
        name.placeholderString = String(localized: "Name (like Claude)")
        name.widthAnchor.constraint(equalToConstant: 280).isActive = true
        name.setAccessibilityLabel(String(localized: "The new agent's name"))
        parts["newName"] = name
        add(name)
        add(note(String(localized: String.LocalizationValue(AgentSetup.next)), color: .labelColor))
        error(.add)
        let make = button(String(localized: "Add Agent"), #selector(makePressed))
        make.keyEquivalent = "\r"
        add(make, "make")
    }

    /// Lists and folders: each it's on, with an ×, then + and a chooser of where it could be. Both ask in place first.
    private func drawPlaces(_ agent: Agent) {
        func t(_ s: String) -> String { String(localized: String.LocalizationValue(s)) }
        let on = places(agent.id), free = placesToAdd(agent.id)
        var rows: [NSView] = on.map { place in
            let label = String(localized: "Remove \(agent.name) from \(place.title)")
            let x = NSButton(image: NSImage.icon("xmark", label, pointSize: 12) ?? NSImage(), target: self, action: #selector(takeOffPressed(_:)))
            x.isBordered = false
            x.contentTintColor = .secondaryLabelColor
            x.toolTip = label
            x.setAccessibilityLabel(label)
            x.identifier = .init(place.id)
            parts["remove.\(place.id)"] = x
            return SettingsGroup.row([Self.icon(place), NSTextField(labelWithString: place.name)], [x])
        }
        if on.isEmpty { rows.append(SettingsGroup.row([note(t(AgentSetup.nowhere), color: .labelColor, width: Self.detailWidth - 24)], [])) }
        let plus = NSPopUpButton(frame: .zero, pullsDown: true)
        plus.isBordered = false
        plus.addItem(withTitle: t(AgentSetup.addPlace))
        plus.item(at: 0)?.image = NSImage.icon("plus")
        (plus.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        plus.item(at: 0)?.attributedTitle = NSAttributedString(string: t(AgentSetup.addPlace), attributes: [.foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        plus.contentTintColor = .controlAccentColor
        plus.autoenablesItems = false
        var folders = true
        for place in free {
            if folders, !place.isFolder, place != free.first { plus.menu?.addItem(.separator()) }
            folders = place.isFolder
            let item = NSMenuItem(title: place.title, action: #selector(placePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = place.id
            item.image = place.emoji == nil ? NSImage.icon(place.isFolder ? "folder" : "list.bullet") : nil
            plus.menu?.addItem(item)
        }
        if free.isEmpty {
            plus.addItem(withTitle: t(AgentSetup.nothingToAdd))
            plus.lastItem?.isEnabled = false
        }
        plus.setAccessibilityLabel(t(AgentSetup.addPlace))
        parts["addPlace"] = plus
        rows.append(SettingsGroup.row([plus], []))
        section(t(AgentSetup.places), rows, note: t(AgentSetup.placesNote), "places")
        switch session.confirming(agent.id) {
        case .addTo(let place)?:
            let go = button(String(localized: "Add"), #selector(confirmPlace))
            go.keyEquivalent = "\r"
            let ask = NSStackView(views: [note(t(AgentsDirectory.question(add: agent.name, to: place)), color: .labelColor), row([button(String(localized: "Cancel"), #selector(cancelConfirm)), go])])
            ask.orientation = .vertical
            ask.alignment = .leading
            add(ask, "confirmPlace")
        case .takeOff(let place)?:
            add(question(t(AgentsDirectory.question(takeOff: agent.name, place)), String(localized: "Remove"), #selector(confirmPlace)), "confirmPlace")
        default: break
        }
        error(.folder, agent.id)
    }

    /// A list's or folder's icon: its emoji, if it has one.
    private static func icon(_ place: AgentPlace) -> NSView {
        guard let emoji = place.emoji else { return SettingsWindowController.icon(place.isFolder ? "folder" : "list.bullet") }
        let label = NSTextField(labelWithString: emoji)
        label.alignment = .center
        label.widthAnchor.constraint(equalToConstant: 20).isActive = true
        return label
    }

    /// Set up ⟨name⟩: what to do with the prompt, one plain button that copies it, and the prompt itself.
    private func drawSetup(_ agent: Agent) {
        func t(_ s: String) -> String { String(localized: String.LocalizationValue(s)) }
        let words = note(t(AgentSetup.note), color: .labelColor, width: Self.detailWidth - 24)
        words.font = .systemFont(ofSize: NSFont.systemFontSize)
        parts["setupNote"] = words
        let card = NSStackView(views: [words])
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 12
        card.edgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
        if let prompt = agent.codePrompt {
            let copied = session.shown(agent.id).copied != nil
            let copy = AccentButton(copied ? String(localized: "Copied") : t(AgentSetup.copy), icon: copied ? "checkmark" : "doc.on.doc",
                                    target: self, action: #selector(copyPrompt))
            parts["copyPrompt"] = copy
            // Its first lines: Copy takes all of it, and what it works on isn't pushed off the page.
            let text = copyable(prompt, part: "prompt", width: Self.detailWidth - 24)
            text.textColor = .secondaryLabelColor
            text.maximumNumberOfLines = 5
            text.cell?.truncatesLastVisibleLine = true
            card.addArrangedSubview(copy)
            card.addArrangedSubview(text)
            // It changes here the moment `wx` signs in as it.
            let connected = AgentsDirectory(agents: nil, connections: Agents.shared?.connections).isConnected(agent)
            let status = note(t(connected ? AgentSetup.connected : AgentSetup.waiting(agent.name)), color: connected ? .systemGreen : .secondaryLabelColor)
            parts["status"] = status
            card.addArrangedSubview(status)
        }
        section(t(AgentSetup.title(agent.name)), [card], "setup")
        if let token = session.shown(agent.id).token {
            add(row([copyable(token, part: "token"), button(String(localized: "Copy"), #selector(copyToken))]))
            add(note(String(localized: "Shown only now: it goes when you close Settings.")))
        } else {
            let more = NSButton(title: String(localized: "It can't sign in? Make a token instead"), target: self, action: #selector(newTokenPressed))
            more.isBordered = false
            more.attributedTitle = NSAttributedString(string: more.title, attributes: [.foregroundColor: NSColor.linkColor, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)])
            add(more, "newToken")
        }
        error(.token, agent.id)
    }

    private func popup(_ choices: [(title: String, value: String)], _ chosen: String, _ action: Selector, label: String) -> NSPopUpButton {
        let popup = NSPopUpButton()
        for choice in choices {
            popup.addItem(withTitle: choice.title)
            popup.lastItem?.representedObject = choice.value
        }
        popup.selectItem(at: choices.firstIndex { $0.value == chosen } ?? 0)
        popup.target = self
        popup.action = action
        popup.setAccessibilityLabel(label)
        return popup
    }

    private func drawApp(_ app: MCPConnections.App) {
        let name = title(app.name)
        name.lineBreakMode = .byTruncatingTail
        let who = NSStackView(views: [name, note(AgentsDirectory.line(app))])
        who.orientation = .vertical
        who.alignment = .leading
        who.spacing = 2
        add(row([Self.icon(.app(app.id), name: app.name, size: 40), who]), "appName")
        let access = popup([(String(localized: "Read and write"), "write"), (String(localized: "Read only"), "read")], app.canWrite ? "write" : "read",
                           #selector(accessPicked(_:)), label: String(localized: "Access"))
        // Writing comes back only by connecting again (the app asks for it).
        access.autoenablesItems = false
        access.item(at: 0)?.isEnabled = app.canWrite
        parts["access"] = access
        section(String(localized: "Account access"), [SettingsGroup.row([NSTextField(labelWithString: String(localized: "Access"))], [access])],
                note: String(localized: String.LocalizationValue(AgentsDirectory.accessNote(app))))
        if session.confirming(app.id) == .disconnect {
            add(question(String(localized: "Disconnect \(app.name)? It stops working until you connect it again."), String(localized: "Disconnect App"), #selector(confirmDisconnect)), "confirmDisconnect")
        } else {
            add(destructive(String(localized: "Disconnect App…"), #selector(disconnectPressed)), "disconnect")
        }
        error(.app, app.id)
    }

    private func drawAgent(_ agent: Agent, _ d: AgentsDirectory) {
        if nameField.currentEditor() == nil { nameField.stringValue = agent.name }
        let who = NSStackView(views: [nameField, note(String(localized: "Agent") + " · " + d.used(agent))])
        who.orientation = .vertical
        who.alignment = .leading
        who.spacing = 2
        add(row([Self.icon(.agent(agent.id), name: agent.name, size: 40, color: agent.color), who]), "name")
        error(.name, agent.id)

        drawSetup(agent)
        drawPlaces(agent)

        let pickup = popup([(String(localized: "You"), Agent.PickupFrom.owner.rawValue), (String(localized: "Anyone in its lists"), Agent.PickupFrom.anyone.rawValue)],
                           agent.pickupFrom.rawValue, #selector(pickupPicked(_:)), label: String(localized: "Accept tasks from"))
        parts["pickup"] = pickup
        // Its color: everyone sharing a list with it sees its hexagon in it. The chosen one has eyes.
        let swatches = AgentColor.allCases.map { color in
            let chosen = color == agent.color
            let button = NSButton(image: AgentFaceDrawing.image(color, size: 26, dark: Palette.systemDark, eyes: chosen), target: self, action: #selector(colorPicked(_:)))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.identifier = .init(color.rawValue)
            button.setButtonType(.toggle)
            button.state = chosen ? .on : .off
            button.toolTip = color.name
            button.setAccessibilityLabel(color.name)
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityValue(chosen ? 1 : 0)
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return button
        }
        let colours = row(swatches)
        colours.spacing = 4
        colours.setHuggingPriority(.required, for: .horizontal)
        parts["colors"] = colours
        section(String(localized: "Assignments"), [
            SettingsGroup.row([NSTextField(labelWithString: String(localized: "Accept tasks from"))], [pickup]),
            SettingsGroup.row([NSTextField(labelWithString: String(localized: "Agent color"))], [colours]),
        ])
        error(.pickup, agent.id)
        error(.color, agent.id)

        let connections = d.connections(signedInAs: agent.id)
        var methods: [NSView] = agent.signIns.map { method("key", $0.id, $0.name, $0.lastUsedAt, String(localized: "Revoke…")) }
        methods += connections.map { method("link", $0.id, $0.name, $0.lastUsedAt, String(localized: "Disconnect…")) }
        if methods.isEmpty { methods = [SettingsGroup.row([note(String(localized: "Nothing yet."))], [])] }
        section(String(localized: "Sign-in methods"), methods)
        if case .signIn(let id) = session.confirming(agent.id) {
            if let s = agent.signIns.first(where: { $0.id == id }) {
                add(question(String(localized: "Revoke “\(s.name)”? It's signed out right away."), String(localized: "Revoke"), #selector(confirmSignIn)), "confirmSignIn")
            } else if let c = connections.first(where: { $0.id == id }) {
                add(question(String(localized: "Disconnect \(c.name)? It stops working until you connect it again."), String(localized: "Disconnect"), #selector(confirmSignIn)), "confirmSignIn")
            }
        }
        error(.signIn, agent.id)

        if session.confirming(agent.id) == .delete {
            add(question(String(localized: "Delete \(agent.name)? It leaves every list it's on, and everything signed in as it stops working. Its comments stay."), String(localized: "Delete Agent"), #selector(confirmDelete)), "confirmDelete")
        } else {
            add(destructive(String(localized: "Delete Agent…"), #selector(deletePressed)), "delete")
        }
        error(.delete, agent.id)
    }

    /// A row under Sign-in methods: a token or `wx` (a key), or a connection (a link), when it was used, and its button.
    private func method(_ symbol: String, _ id: String, _ name: String, _ used: String?, _ title: String) -> NSView {
        let ask = button(title, #selector(signInPressed(_:)), tag: id)
        ask.controlSize = .small
        ask.setAccessibilityLabel("\(title) \(name)")
        parts["signIn.\(id)"] = ask
        return SettingsGroup.row([SettingsWindowController.icon(symbol), twoLines(name, AgentsDirectory.used(used))], [ask])
    }

    // MARK: The sidebar

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[safe: row] {
        case .item?: 44
        case .adding?: 32
        default: 30
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        switch rows[safe: row] {
        case .item?, .adding?: true
        default: false
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // Made for the row every time (cheap, and nothing kept from another row).
        let cell = AgentsSidebarCell()
        func label(_ text: String, _ font: NSFont, _ color: NSColor) -> NSTextField {
            let l = NSTextField(labelWithString: text)
            l.font = font
            l.textColor = color
            l.lineBreakMode = .byTruncatingTail
            return l
        }
        var views: [NSView] = []
        switch rows[safe: row] {
        case .header(let text)?:
            views = [label(text, .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), .secondaryLabelColor)]
        case .item(let item, let name, let line)?:
            let name = label(name, .systemFont(ofSize: NSFont.systemFontSize, weight: .medium), .labelColor)
            let sub = label(line, .systemFont(ofSize: NSFont.smallSystemFontSize), .secondaryLabelColor)
            let text = NSStackView(views: [name, sub])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            let color: AgentColor? = if case .agent(let id) = item { directory.agent(id)?.color } else { nil }
            views = [Self.icon(item, name: name.stringValue, size: 28, color: color), text]
            cell.textField = name
        case .adding(_, let title)?:
            let plus = NSImageView(image: NSImage.icon("plus") ?? NSImage())
            let text = label(title, .systemFont(ofSize: NSFont.systemFontSize), .controlAccentColor)
            views = [plus, text]
            cell.textField = text
            cell.color = .controlAccentColor
            cell.icon = plus
        case nil:
            break
        }
        let stack = NSStackView(views: views)
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !drawing else { return }
        switch rows[safe: table.selectedRow] {
        case .item(let item, _, _)?, .adding(let item, _)?: choose(item)
        default: break
        }
    }

    // MARK: Actions (each changes the session or the server, then redraws)

    func choose(_ item: AgentsItem) {
        session.choose(item)
        reload()
    }

    /// The nth row named `name` ("Claude#2"): an app, an agent, Connect App or Add Agent.
    func choose(named name: String) {
        let parts = name.split(separator: "#")
        let matches: [AgentsItem] = rows.compactMap {
            switch $0 {
            case .item(let item, let n, _), .adding(let item, let n): n == String(parts.first ?? "") ? item : nil
            case .header: nil
            }
        }
        if let item = matches[safe: (parts.count > 1 ? Int(parts[1]) ?? 1 : 1) - 1] { choose(item) }
    }

    @objc func assistantPicked(_ sender: NSSegmentedControl) {
        if let assistant = ConnectAssistant.allCases[safe: sender.selectedSegment] { connect(assistant) }
    }

    func connect(_ assistant: ConnectAssistant) {
        session.connect(assistant)
        reload()
    }

    @objc func makePressed() {
        let name = (parts["newName"] as? NSTextField)?.stringValue ?? ""
        Task { await make(name: name) }
    }

    func make(name: String) async {
        guard let work else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            session.failed(.add, String(localized: "Give the agent a name."))
            return reload()
        }
        do { session.made(try await work.makeAgent(name: name).id) }
        catch { session.failed(.add, SettingsWindowController.describe(error)) }
        reload()
    }

    @objc func copyAddress() {
        if let url = work?.connections?.url { SettingsWindowController.shared?.copy(url) }
    }

    @objc func openVendor(_ sender: NSButton) {
        if let raw = sender.identifier?.rawValue, let url = URL(string: raw) { NSWorkspace.shared.open(url) }
    }

    @objc func accessPicked(_ sender: NSPopUpButton) {
        guard let app = chosenApp, app.canWrite, sender.selectedItem?.representedObject as? String == "read", let work else { return reload() }
        Task {
            do { try await work.remove(.write, from: app.id); session.succeeded(.app, app.id) }
            catch { session.failed(.app, SettingsWindowController.describe(error), app.id) }
            drawnKey = nil
            reload()
        }
    }

    @objc func disconnectPressed() {
        guard let app = chosenApp else { return }
        session.ask(.disconnect, app.id)
        reload()
    }

    @objc func confirmDisconnect() { Task { await disconnectNow() } }

    func disconnectNow() async {
        guard let app = chosenApp, let work else { return }
        do {
            try await work.disconnect(app.id)
            session.cancel(app.id)
            session.choose(.add)
            session.choose(directory.showing(nil))
        } catch { session.failed(.app, SettingsWindowController.describe(error), app.id) }
        reload()
    }

    @objc func cancelConfirm() {
        switch showing {
        case .app(let id), .agent(let id): session.cancel(id)
        case .add, .connect: break
        }
        reload()
    }

    @objc func renamed(_ sender: NSTextField) {
        let name = sender.stringValue.trimmingCharacters(in: .whitespaces)
        guard let work, let agent = chosenAgent, name != agent.name else { return }
        guard !name.isEmpty else {
            sender.stringValue = agent.name
            session.failed(.name, String(localized: "Give it a name."), agent.id)
            return reload()
        }
        Task {
            do { try await work.rename(agent, to: name); session.succeeded(.name, agent.id) }
            catch { session.failed(.name, SettingsWindowController.describe(error), agent.id); sender.stringValue = agent.name }
            reload()
        }
    }

    @objc func pickupPicked(_ sender: NSPopUpButton) {
        guard let work, let agent = chosenAgent,
              let from = (sender.selectedItem?.representedObject as? String).flatMap(Agent.PickupFrom.init(rawValue:)) else { return }
        Task {
            do { try await work.setPickup(agent, from); session.succeeded(.pickup, agent.id) }
            catch { session.failed(.pickup, SettingsWindowController.describe(error), agent.id) }
            reload()
        }
    }

    @objc func colorPicked(_ sender: NSButton) {
        guard let work, let agent = chosenAgent, let color = sender.identifier.flatMap({ AgentColor(rawValue: $0.rawValue) }) else { return }
        Task {
            do { try await work.setColor(agent, color); session.succeeded(.color, agent.id) }
            catch { session.failed(.color, SettingsWindowController.describe(error), agent.id) }
            reload()
        }
    }

    /// Picked from +, or an ×: it asks in place first.
    @objc func placePicked(_ sender: NSMenuItem) { ask(place: sender.representedObject as? String ?? "") }
    @objc func takeOffPressed(_ sender: NSButton) { ask(place: sender.identifier?.rawValue ?? "") }

    func ask(place id: String) {
        guard let agent = chosenAgent else { return }
        if let place = places(agent.id).first(where: { $0.id == id }) { session.ask(.takeOff(place), agent.id) }
        else if let place = placesToAdd(agent.id).first(where: { $0.id == id }) { session.ask(.addTo(place), agent.id) }
        reload()
    }

    /// Add Agent, for this list or folder: made, its page asks to add it there.
    func add(to place: AgentPlace) {
        session.add(to: place)
        reload()
    }

    @objc func confirmPlace() { Task { await placeNow() } }

    func placeNow() async {
        guard let work, let agent = chosenAgent, let confirm = session.confirming(agent.id) else { return }
        do {
            switch confirm {
            case .addTo(let place): try await work.add(agent, to: place)
            case .takeOff(let place): try await work.takeOff(place)
            default: return
            }
            session.succeeded(.folder, agent.id)
        } catch { session.failed(.folder, SettingsWindowController.describe(error), agent.id) }
        session.cancel(agent.id)
        reload()
    }

    /// Revoke… or Disconnect… beside a sign-in method: it asks in place.
    @objc func signInPressed(_ sender: NSButton) {
        guard let agent = chosenAgent, let id = sender.identifier?.rawValue else { return }
        session.ask(.signIn(id), agent.id)
        reload()
    }

    @objc func confirmSignIn() { Task { await signOutNow() } }

    func signOutNow() async {
        guard let work, let agent = chosenAgent, case .signIn(let id) = session.confirming(agent.id) else { return }
        do {
            if agent.signIns.contains(where: { $0.id == id }) { try await work.signOut(agent, id) } else { try await work.disconnect(id) }
            session.succeeded(.signIn, agent.id)
        } catch { session.failed(.signIn, SettingsWindowController.describe(error), agent.id) }
        session.cancel(agent.id)
        reload()
    }

    @objc func copyPrompt() {
        guard let agent = chosenAgent, let prompt = agent.codePrompt else { return }
        SettingsWindowController.shared?.copy(prompt)
        session.copied(String(localized: "Copied the prompt."), agent.id)
        reload()
        // The checks read what was copied, however long they take.
        if Checks.running { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.session.forgetCopied(agent.id)
            self?.reload()
        }
    }

    @objc func copyToken() {
        if let agent = chosenAgent, let token = session.shown(agent.id).token { SettingsWindowController.shared?.copy(token) }
    }

    @objc func newTokenPressed() { Task { await newToken() } }

    /// A token for scripts (`wx login --token`); its other tokens keep working.
    func newToken() async {
        guard let agent = chosenAgent else { return }
        do {
            let made = try await model.engine.agentToken(agent.id)
            SettingsWindowController.shared?.copy(made.token)
            session.madeToken(made.token, agent.id)
        } catch { session.failed(.token, SettingsWindowController.describe(error), agent.id) }
        reload()
    }

    @objc func deletePressed() {
        guard let agent = chosenAgent else { return }
        session.ask(.delete, agent.id)
        reload()
    }

    @objc func confirmDelete() { Task { await deleteNow() } }

    func deleteNow() async {
        guard let work, let agent = chosenAgent else { return }
        do {
            try await work.delete(agent)
            session.removed(agent.id)
        } catch { session.failed(.delete, SettingsWindowController.describe(error), agent.id) }
        reload()
    }

    /// Closing Settings ends what it showed once: reopened, it starts afresh.
    func reset() {
        session = AgentsPaneSession()
        drawnKey = nil
        reload()
    }

    // MARK: What the checks read (bin/mac-check)

    func snapshot() -> [String: Any] {
        let d = directory
        let showing = d.showing(session.chosen)
        func text(_ part: String) -> String { (parts[part] as? NSTextField)?.stringValue ?? "" }
        let kind: String
        switch showing {
        case .add: kind = "add"
        case .connect: kind = "connect"
        case .app: kind = "app"
        case .agent: kind = "agent"
        }
        let agent = chosenAgent
        return [
            "showing": kind,
            "agent": agent?.name ?? "",
            "app": chosenApp?.name ?? "",
            "apps": d.apps.map(\.name),
            "agents": d.agents.map(\.name),
            "sidebar": rows.map { row -> String in
                switch row {
                case .header(let t): "# " + t
                case .item(_, let n, _): n
                case .adding(_, let t): "+ " + t
                }
            },
            "sidebar_selected": {
                switch rows[safe: table.selectedRow] {
                case .item(_, let n, _)?: n
                case .adding(_, let t)?: "+ " + t
                default: ""
                }
            }(),
            "sidebar_lines": rows.compactMap { if case .item(_, _, let line) = $0 { line } else { nil } },
            "connecting": session.connecting.rawValue,
            "steps": showing == .connect ? session.connecting.steps.map(\.title) : [],
            "address": text("address"),
            "vendors": parts.keys.filter { $0.hasPrefix("vendor.") }.map { String($0.dropFirst(7)) }.sorted(),
            "setup_note": text("setupNote"),
            "prompt": text("prompt"),
            "token_shown": !text("token").isEmpty,
            "places": agent.map { places($0.id).map(\.title) } ?? [],
            "places_to_add": (parts["addPlace"] as? NSPopUpButton)?.menu?.items.dropFirst().filter { !$0.isSeparatorItem }.map(\.title) ?? [],
            "confirm_place": { () -> String in
                switch agent.flatMap({ session.confirming($0.id) }) {
                case .addTo(let p)?: "add " + p.title
                case .takeOff(let p)?: "remove " + p.title
                default: ""
                }
            }(),
            "signed_in": agent?.signIns.map(\.line) ?? [],
            "status": (parts["status"] as? NSTextField)?.stringValue ?? "",
            "copied": agent.flatMap { session.shown($0.id).copied } ?? "",
            // Copy is above the prompt.
            "copy_above_prompt": { () -> Bool in
                guard let copy = parts["copyPrompt"], let prompt = parts["prompt"] else { return false }
                return copy.convert(copy.bounds, to: nil).minY >= prompt.convert(prompt.bounds, to: nil).maxY
            }(),
            "confirm_delete": parts["confirmDelete"] != nil,
            "confirm_disconnect": parts["confirmDisconnect"] != nil,
            "confirm_sign_in": parts["confirmSignIn"] != nil,
            "read_only": (parts["access"] as? NSPopUpButton)?.indexOfSelectedItem == 1,
            "errors": parts.keys.filter { $0.hasPrefix("error.") }.sorted().compactMap { (parts[$0] as? NSTextField)?.stringValue },
        ]
    }
}

/// The one thing to do on a page: filled with the accent colour, in a window behind others too (where the
/// system's own buttons all go grey).
private final class AccentButton: NSButton {
    init(_ title: String, icon: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        image = NSImage.icon(icon)
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = .white
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .semibold)])
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 32, height: 36)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.blended(withFraction: isHighlighted ? 0.2 : 0, of: .black)?.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        super.draw(dirtyRect)
    }
}

/// A sidebar row: an item's name follows its selection (white on the accent colour), a heading keeps its own colour.
private final class AgentsSidebarCell: NSTableCellView {
    var color = NSColor.labelColor
    var icon: NSImageView?

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let now = backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : color
            textField?.textColor = now
            icon?.contentTintColor = now
        }
    }
}
