import AppKit
import WxCore

/// The box a comment or a message is written in. A to-do in it shows as its title, in the link colour, and is
/// sent as a link (WxCore's LinkedText); a to-do's link pasted in becomes its title.
class MessageField: NSTextField {
    /// A to-do's title by its id; nil when it isn't here.
    var linkTitle: (String) -> String? = { _ in nil }
    /// Who can be named: "@Name" is in the link colour too, as in the message once it's sent.
    var names: [String] = [] { didSet { if names != oldValue { colour() } } }
    private var linked = LinkedText()
    /// Some of the text was drawn in the link colour.
    private var coloured = false
    private var ink: NSColor = .textColor, linkInk: NSColor = .linkColor

    /// What's sent, and kept as a draft.
    var markdown: String {
        get {
            follow()
            return linked.markdown
        }
        set {
            linked = LinkedText(markdown: newValue)
            linked.titleLinks(title: linkTitle)
            stringValue = linked.text
            colour()
        }
    }

    /// Where the caret is, in characters; the end while nothing is being typed.
    var caret: Int {
        let text = stringValue as NSString
        return currentEditor().map { text.substring(to: min($0.selectedRange.location, text.length)).count } ?? (text as String).count
    }

    /// The text changed (typed, pasted, deleted).
    func typed() {
        follow()
        // (Not in the middle of composing a letter: the text isn't written yet.)
        guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let before = linked.text
        let caret = linked.titleLinks(caret: caret, title: linkTitle)
        if linked.text != before { show(caret) } else { colour() }
    }

    /// Puts a to-do in place of what was typed to find it.
    func put(_ taskID: String, title: String, at typing: Mention.Typing) {
        follow()
        show(linked.put(taskID, title: title, at: typing.start..<(typing.start + 1 + typing.query.count)))
    }

    /// Puts "@Name " in place of what was typed to find it.
    func write(_ name: String, at typing: Mention.Typing) {
        follow()
        let done = Mention.write(name, in: linked.text, at: typing)
        linked.edit(to: done.text, caret: done.caret)
        show(done.caret)
    }

    func draw(_ palette: Palette, size: CGFloat = 14) {
        font = palette.font(size)
        ink = palette.fgPrimary
        linkInk = palette.link
        textColor = ink
        colour()
    }

    private func follow() {
        let text = stringValue
        if text != linked.text { linked.edit(to: text, caret: caret) }
    }

    private func show(_ caret: Int) {
        stringValue = linked.text
        currentEditor()?.selectedRange = NSRange(location: (String(linked.text.prefix(caret)) as NSString).length, length: 0)
        colour()
    }

    /// The titles in the link colour, in the editor or, while nobody types, in the field.
    private func colour() {
        let text = linked.text
        var ranges = linked.links.map { link in
            let c = text.index(text.startIndex, offsetBy: link.start)
            return NSRange(c..<text.index(c, offsetBy: link.count), in: text)
        }
        ranges += Mention.ranges(text, names: names).map { NSRange($0, in: text) }
        guard !ranges.isEmpty || coloured else { return }
        coloured = !ranges.isEmpty
        if let editor = currentEditor() as? NSTextView, let storage = editor.textStorage {
            guard !editor.hasMarkedText(), storage.string == text else { return }
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: storage.length))
            for r in ranges { storage.addAttribute(.foregroundColor, value: linkInk, range: r) }
            storage.endEditing()
            editor.typingAttributes[.foregroundColor] = ink
        } else if ranges.isEmpty {
            // (Set again: the colours go.)
            stringValue = text
        } else if stringValue == text {
            let shown = NSMutableAttributedString(string: text, attributes: [.font: font ?? .systemFont(ofSize: 14), .foregroundColor: ink])
            for r in ranges { shown.addAttribute(.foregroundColor, value: linkInk, range: r) }
            attributedStringValue = shown
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { colour() }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        colour()
    }
}
