import AppKit
import WxCore

/// The names offered while typing an @mention, as a list above the comment box (as on the web):
/// on a solid card, so nothing behind it shows through. Up and Down move the choice, Return or
/// Tab takes it (TaskDetailViewController), a click takes the name clicked. Each name is one
/// line, cut short ("…") when long, and the list is never wider than the comment box: it never
/// widens the pane (the split view holds the panes' widths at 260, so anything holding out more
/// strongly moves the divider).
final class MentionList: NSView {
    struct Name: Equatable {
        let name: String
        /// For an agent: whose it is, drawn dimmer after its name.
        var owner: String? = nil
        /// What a screen reader says.
        var spoken: String? = nil
        /// An agent that could be added, instead of a name ("Add Robin…").
        var offer: AgentOffer? = nil
        /// A to-do's id: `name` is its title, and it's written as a link.
        var task: String? = nil
        var words: String { offer?.title ?? (task == nil ? "@" + name : name) }
    }

    static let width: CGFloat = 240
    static let rowHeight: CGFloat = 26

    private let stack = NSStackView()
    private(set) var names: [Name] = []
    /// The name Return or Tab takes: the first, until Up or Down moves it.
    private(set) var chosen = 0
    var onPick: ((Name) -> Void)?
    private var palette: Palette?

    var chosenName: Name? { names.indices.contains(chosen) ? names[chosen] : nil }
    var rows: [NSView] { stack.arrangedSubviews }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let wide = widthAnchor.constraint(equalToConstant: Self.width)
        wide.priority = .init(240)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.width),
            wide,
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(String(localized: "People and to-dos to mention"))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Offers `names`, the best match first. The choice stays on the same name while the names
    /// are the same; new names start at the first.
    func show(_ names: [Name], palette: Palette) {
        if names != self.names { chosen = 0 }
        self.names = names
        self.palette = palette
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, name) in names.enumerated() {
            let row = Row(name, palette: palette) { [weak self] in self?.onPick?(name) }
            row.index = i
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
        }
        layer?.backgroundColor = palette.bgRaised.cgColor
        layer?.borderColor = palette.borderSubtle.cgColor
        isHidden = names.isEmpty
        drawChosen()
    }

    func hide() {
        names = []
        chosen = 0
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        isHidden = true
    }

    /// Down (1) or Up (-1): the next or the one before, round from the end to the start.
    func move(_ by: Int) {
        guard !names.isEmpty else { return }
        chosen = ((chosen + by) % names.count + names.count) % names.count
        drawChosen()
    }

    private func drawChosen() {
        for case let row as Row in stack.arrangedSubviews {
            row.chosen = row.index == chosen
        }
    }

    /// One name: "@Name", and for an agent whose it is, dimmer; or a to-do, with a small checkbox before it.
    final class Row: NSView {
        let label: NSTextField
        private let box = NSView()
        var index = 0
        private let pick: () -> Void
        private let palette: Palette
        var chosen = false {
            didSet {
                layer?.backgroundColor = chosen ? palette.bgBase.cgColor : nil
                setAccessibilitySelected(chosen)
            }
        }

        init(_ name: Name, palette: Palette, pick: @escaping () -> Void) {
            self.pick = pick
            self.palette = palette
            let font = palette.font(13)
            let title = NSMutableAttributedString(string: name.words, attributes: [.font: font, .foregroundColor: palette.fgPrimary])
            if let owner = name.owner {
                title.append(NSAttributedString(string: " " + owner, attributes: [.font: font, .foregroundColor: palette.fgSecondary]))
            }
            label = NSTextField(labelWithAttributedString: title)
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            wantsLayer = true
            layer?.cornerRadius = 7
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.init(200), for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            var left: CGFloat = 8
            if name.task != nil {
                // The to-do row's checkbox, small.
                box.wantsLayer = true
                box.layer?.cornerRadius = 3.5
                box.layer?.backgroundColor = palette.fillBase.cgColor
                box.translatesAutoresizingMaskIntoConstraints = false
                addSubview(box)
                NSLayoutConstraint.activate([
                    box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), box.centerYAnchor.constraint(equalTo: centerYAnchor),
                    box.widthAnchor.constraint(equalToConstant: 12), box.heightAnchor.constraint(equalToConstant: 12),
                ])
                left = 26
            }
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: MentionList.rowHeight),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: left),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(name.offer?.title ?? (name.task == nil ? String(localized: "Mention \(name.spoken ?? name.name)") : String(localized: "Link to \(name.name)")))
        }

        required init?(coder: NSCoder) { fatalError() }

        var title: String { label.stringValue }

        override func mouseDown(with event: NSEvent) { pick() }
        override func accessibilityPerformPress() -> Bool { pick(); return true }
    }
}
