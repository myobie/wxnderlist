import QuickLook
import SwiftUI
import UIKit
import WxCore

// The item detail's parts, measured as WxCore's PhoneDetail says. Text sizes are the design's at the
// default text size and grow with Dynamic Type; touch areas are 44 points even where what's drawn
// is smaller.

typealias D = PhoneDetail

/// The design's text sizes, scaled with Dynamic Type (the same at the default size).
enum DetailFont {
    static func scaled(_ size: Double, _ style: UIFont.TextStyle = .body) -> CGFloat {
        UIFontMetrics(forTextStyle: style).scaledValue(for: size)
    }

    static func font(_ size: Double, _ weight: Font.Weight = .regular, _ style: UIFont.TextStyle = .body) -> Font {
        .system(size: scaled(size, style), weight: weight)
    }

    /// The space between lines that gives `line` from line to line for this size.
    static func lineSpacing(_ size: Double, line: Double, _ style: UIFont.TextStyle = .body) -> CGFloat {
        max(0, scaled(line, style) - UIFont.systemFont(ofSize: scaled(size, style)).lineHeight)
    }
}

// MARK: - Measuring (for bin/ios-check)

/// Where the detail's parts are, in the card's coordinates: the automation
/// report's "detail_layout", which bin/ios-check's detail_latest_layout checks
/// against the design.
@MainActor enum DetailMeasure {
    nonisolated static let space = "detail-card"
    static var frames: [String: CGRect] = [:]
    /// What the open to-do's comment field holds (nil: no to-do open).
    static var commentField: String?

    static var report: JSONValue {
        .object(frames.mapValues { r in .array([r.minX, r.minY, r.width, r.height].map { .number(($0 * 10).rounded() / 10) }) })
    }
}

extension View {
    /// Records this view's frame in the card under `name` (debug builds; the release draws the same, unrecorded).
    func measured(_ name: String, global: Bool = false) -> some View {
        #if DEBUG
        onGeometryChange(for: CGRect.self) { $0.frame(in: global ? .global : .named(DetailMeasure.space)) } action: { DetailMeasure.frames[name] = $0 }
        #else
        self
        #endif
    }

    /// A touch area of at least 44 points around something drawn smaller (what's drawn doesn't move).
    func touchArea(width: CGFloat, height: CGFloat) -> some View {
        contentShape(Rectangle().inset(by: -max(0, (D.touch - min(width, height)) / 2)))
    }
}

// MARK: - The star

/// The ribbon a starred item wears on the iPhone: 26 × 48 hanging from the
/// sheet's top edge, its outer top corners rounded 2, a 6 notch at the bottom
/// (WxCore's `RibbonPath.phoneOutline`).
nonisolated struct DetailRibbonShape: Shape {
    func path(in r: CGRect) -> Path { Self.path(RibbonPath.phoneOutline, box: CGSize(width: D.ribbonWidth, height: D.ribbonHeight), in: r) }

    /// WxCore's segments, drawn on a `box` grid scaled to fill `r`.
    static func path(_ segments: [RibbonPath.Segment], box: CGSize, in r: CGRect) -> Path {
        let sx = r.width / box.width, sy = r.height / box.height
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        for segment in segments {
            switch segment {
            case .move(let x, let y): path.move(to: p(x, y))
            case .line(let x, let y): path.addLine(to: p(x, y))
            case .quad(let cx, let cy, let x, let y): path.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .cubic(let ax, let ay, let bx, let by, let x, let y): path.addCurve(to: p(x, y), control1: p(ax, ay), control2: p(bx, by))
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

/// The sheet keeps its own ribbon path, star size and anchor.
struct DetailStar: View {
    let starred: Bool
    let swatch: Swatch
    let start: Date?

    var body: some View {
        if starred {
            ActionFrames(start: start) { frame in
                ZStack(alignment: .topLeading) {
                    DetailRibbonShape().fill(swatch.ribbon)
                        .scaleEffect(x: 1, y: frame.stretch(height: D.ribbonHeight, room: D.starTarget.height - D.ribbonHeight), anchor: .top)
                        .opacity(frame.clothOpacity)
                    // The row's ribbon star: filled and stroked, round joins (ThemeStar's).
                    StarShape().fill(swatch.onRibbon)
                        .overlay(StarShape().stroke(swatch.onRibbon, style: StrokeStyle(lineWidth: RibbonPath.rowStarStroke, lineJoin: .round)))
                        .frame(width: D.ribbonStar, height: D.ribbonStar)
                        .measured("ribbon-star")
                        .scaleEffect(frame.starScale)
                        .rotationEffect(.degrees(frame.starTurn))
                        .opacity(frame.starOpacity)
                        .position(x: D.ribbonWidth / 2, y: D.ribbonStarCentre)
                }
                .frame(width: D.ribbonWidth, height: D.ribbonHeight)
            }
            .measured("ribbon")
        } else {
            StarShape().fill(swatch.fillBase)
                .overlay(StarShape().stroke(swatch.fillBase, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)))
                .frame(width: D.plainStar, height: D.plainStar)
                .measured("star")
                .padding(.top, D.plainStarTop)
                // Where the ribbon hangs: its right edge 18 from the sheet's.
                .frame(width: D.ribbonWidth, height: D.ribbonHeight, alignment: .topTrailing)
        }
    }
}

// MARK: - When and Who

/// A pill under the title (32 tall, radius 10, 14 / 500, padded 12 at the
/// end): When (a calendar and the day, time and ↻) or Who (the person's
/// avatar and name). Empty ones say "When" and "Who" in the primary on c.sub.
struct DetailPill<Leading: View>: View {
    let text: String
    /// The repeat arrow at the end (when it repeats).
    var repeats = false
    /// An agent's: whose it is, after the name.
    var owner: String? = nil
    var ownerColor: Color = .secondary
    let textColor: Color
    let fill: Color
    let leadingPadding: CGFloat
    @ViewBuilder let leading: Leading

    var body: some View {
        HStack(spacing: D.pillIconGap) {
            leading
            Text("\(Text(text).font(DetailFont.font(D.pillFont, .medium)))\(owner.map { Text(" " + $0).font(DetailFont.font(D.pillFont, .regular)).foregroundStyle(ownerColor) } ?? Text(""))")
                .lineLimit(1)
                .foregroundStyle(textColor)
            if repeats { WxImage("arrow.clockwise", size: .iconMeta).foregroundStyle(textColor) }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, 12)
        .frame(minWidth: D.pillHeight, minHeight: DetailFont.scaled(D.pillHeight))
        .background(RoundedRectangle(cornerRadius: D.pillRadius, style: .continuous).fill(fill))
        .touchArea(width: 60, height: D.pillHeight)
    }
}

/// When and Who, and the list's pill after them, or under them when there's hardly room (ListPill.place).
struct WhenWhoRow: Layout {
    private func places(_ width: CGFloat?, _ subviews: Subviews) -> (size: CGSize, list: CGRect?) {
        guard let pills = subviews.first else { return (.zero, nil) }
        let first = pills.sizeThatFits(ProposedViewSize(width: width, height: nil))
        guard subviews.count > 1 else { return (first, nil) }
        let natural = subviews[1].sizeThatFits(.unspecified)
        let place = ListPill.place(pills: first.width, natural: natural.width, width: width ?? .infinity, gap: D.pillGap)
        let at = place.below ? CGPoint(x: 0, y: first.height + D.pillGap) : CGPoint(x: first.width + D.pillGap, y: 0)
        let list = CGRect(origin: at, size: CGSize(width: place.width, height: natural.height))
        return (CGSize(width: max(first.width, list.maxX), height: max(first.height, list.maxY)), list)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        guard let list = places(proposal.width ?? bounds.width, subviews).list else { return }
        subviews[1].place(at: CGPoint(x: bounds.minX + list.minX, y: bounds.minY + list.minY), proposal: ProposedViewSize(list.size))
    }
}

// MARK: - The navigation at the bottom

/// The glass the bottom navigation floats on (and the newest comment's
/// bubble): iOS's own Liquid Glass (its own depth and shadow), no ring. Not
/// `.interactive()`: its lighting answers more than a press, so the same screen could draw two
/// ways. A press is `PressScale`'s 0.94.
struct NavGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.inCard) private var inCard
    let shape: S
    let swatch: Swatch

    func body(content: Content) -> some View {
        // Glass alone, like the add field beside them: no ring (a border.base ring set Back,
        // ⋯ and × apart from every other control).
        // In an iPad's card, flat as the Mac's and as everything around it there.
        if inCard {
            content.background(shape.fill(swatch.fillArea))
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    func navGlass<S: InsettableShape>(_ shape: S, swatch: Swatch) -> some View { modifier(NavGlass(shape: shape, swatch: swatch)) }
}

/// How tall the home indicator's room is (the window's bottom safe area, which a keyboard doesn't
/// change): 34 on a phone with one, 0 without.
@MainActor enum HomeIndicator {
    static var height: Double {
        Double(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.bottom ?? 0)
    }
}

/// Back, ⋯ and × in the bottom navigation: a 48 glass circle (the system search field's height), its symbol in c.primary.
struct DetailControl: View {
    let symbol: String
    let swatch: Swatch
    @Environment(\.inCard) private var inCard

    var body: some View {
        let size = inCard ? PadPanes.cardControl : D.navControl
        WxImage(symbol)
            .foregroundStyle(swatch.buttons)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .navGlass(Circle(), swatch: swatch)
    }
}

/// Pressed, a control shrinks to 0.94.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Comments

/// A comment: a 28 avatar (12 / 700), 10 apart from its text (16 / 22,
/// newlines kept), then "who · when" (13 / 16, c.doneText) 3 below.
struct DetailComment: View {
    @CurrentSession var session
    let comment: CommentRecord
    let now: Date
    let swatch: Swatch
    let edit: () -> Void

    var body: some View {
        let mine = comment.authorID == session.me
        let time = UUIDv7.date(of: comment.id).map { RelativeTime.text($0, now: now) } ?? ""
        HStack(alignment: .top, spacing: D.commentAvatarGap) {
            AvatarView(userID: comment.authorID, size: D.commentAvatar, initialSize: 12)
                .measured("comment-avatar")
            VStack(alignment: .leading, spacing: D.commentMetaGap) {
                // Links (open in the browser) and inline Markdown: WxCore's CommentText, as on every client.
                Text(CommentText.attributed(session.store.titled(comment.text)))
                    .font(DetailFont.font(D.commentText))
                    .tint(swatch.link)
                    .lineSpacing(DetailFont.lineSpacing(D.commentText, line: D.commentLine))
                    .foregroundStyle(swatch.fgPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                // "who · when"; an agent's says whose it is after its name, dimmer.
                let who = session.member(comment.authorID)
                Text("\(who.text(ownerColor: swatch.fgTertiary))\(D.commentMeta(author: "", time: time, edited: comment.editedAt != nil))")
                    .font(DetailFont.font(D.commentMeta, .regular, .caption1))
                    .foregroundStyle(swatch.fgSecondary)
                    .lineLimit(1)
                    .accessibilityLabel(D.commentMeta(author: who.spoken, time: time, edited: comment.editedAt != nil))
            }
        }
        .modifier(OpensLinks())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10, style: .continuous).inset(by: -6))
        .contextMenu {
            Button { UIPasteboard.general.string = comment.text } label: { Label("Copy Text", icon: "doc.on.doc") }
            if mine {
                Button(action: edit) { Label("Edit", icon: "pencil") }
                Button(role: .destructive) {
                    let id = comment.id
                    session.perform { try await $0.deleteComment(id) }
                } label: { Label("Delete Comment", icon: "trash") }
            }
            // Someone else's: Report Comment… (docs/features.md, Report and block).
            if let prompt = ReportPrompt.comment(comment, store: session.store, me: session.me) {
                Divider()
                Button(prompt.menuTitle, icon: "exclamationmark.bubble") { session.report(prompt) }
            }
        }
    }
}

/// The newest comment while the comments are below what shows: a 52 glass
/// capsule above the navigation (padded 9 / 7, 10 apart) with its author's
/// 32 avatar, its text (15 / 20) and "who · when" (13 / 16, c.doneText), and
/// how many there are (a 36 capsule on c.sub, 15 / 700 in c.primary). A tap
/// goes to them.
struct LatestCommentBubble: View {
    @Environment(\.inCard) private var inCard
    @CurrentSession var session
    let latest: CommentRecord
    let count: Int
    let swatch: Swatch
    let open: () -> Void

    var body: some View {
        TimelineView(.everyMinute) { context in
            let time = UUIDv7.date(of: latest.id).map { RelativeTime.text($0, now: context.date) } ?? ""
            Button(action: open) {
                HStack(spacing: 10) {
                    AvatarView(userID: latest.authorID, size: inCard ? PadPanes.cardBubbleEnd : D.bubbleAvatar, initialSize: 13)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(CommentText.plain(session.store.titled(latest.text)).replacingOccurrences(of: "\n", with: " "))
                            .font(DetailFont.font(D.bubbleText)).foregroundStyle(swatch.fgPrimary).lineLimit(1)
                        let who = session.member(latest.authorID)
                        Text("\(who.text(ownerColor: swatch.fgTertiary))\(D.commentMeta(author: "", time: time, edited: false))")
                            .font(DetailFont.font(D.commentMeta, .regular, .caption1)).foregroundStyle(swatch.fgSecondary).lineLimit(1)
                            .accessibilityLabel(D.commentMeta(author: who.spoken, time: time, edited: false))
                    }
                    Spacer(minLength: 0)
                    Text("\(count)")
                        .font(DetailFont.font(D.bubbleText, .bold)).monospacedDigit()
                        .foregroundStyle(swatch.buttons)
                        .padding(.horizontal, inCard ? 8 : 12)
                        .frame(minWidth: inCard ? PadPanes.cardBubbleEnd : D.bubbleBadge, minHeight: inCard ? PadPanes.cardBubbleEnd : D.bubbleBadge)
                        .background(Capsule().fill(inCard ? swatch.bgRaised : swatch.bgBase))
                }
                .padding(.leading, inCard ? PadPanes.cardBubbleInset : 9)
                .padding(.trailing, inCard ? PadPanes.cardBubbleInset : 7)
                .frame(height: inCard ? PadPanes.cardBubble : D.bubbleHeight)
                .contentShape(Capsule())
                .navGlass(Capsule(), swatch: swatch)
            }
            .buttonStyle(PressScale())
            .accessibilityLabel("\(count) comments. Newest: \(CommentText.plain(session.store.titled(latest.text)))")
        }
        .measured("bubble", global: true)
    }
}

// MARK: - Pictures, files and links

/// A tile on the detail (an item's own file or link, or one on its page):
/// radius 10 on c.subRow, a picture filling it with a 0.5 inner hairline, or
/// the kind's symbol; its name 12 / 16 in c.text2 under it, 6 above.
struct DetailTile<Picture: View>: View {
    let height: CGFloat
    let name: String?
    let swatch: Swatch
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(alignment: .leading, spacing: D.metaGap) {
            // The item's own picture is rounded 14; tiles on the page 12.
            let radius = height >= D.previewHeight ? D.previewRadius : D.tileRadius
            // The picture is drawn over the tile, never sizing it: a page's picture
            // filling the tile is wider than the screen when it's wider than the tile.
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(swatch.bgBase)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay { picture }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
            if let name {
                Text(name)
                    .font(DetailFont.font(D.metaFont, .regular, .caption1))
                    .foregroundStyle(swatch.fgSecondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(minHeight: DetailFont.scaled(D.metaLine, .caption1))
                    // In the writing's column, as the page's text.
                    .padding(.leading, D.paragraphInset)
            }
        }
    }
}

/// A file as a tile: its picture (read from the file on disk) or a document
/// on c.subRow; a tap shows it in Quick Look.
struct FileTile: View {
    @CurrentSession var session
    let file: FileRecord
    let height: CGFloat
    @State private var thumbnail: UIImage?
    @State private var preview: URL?

    var body: some View {
        let swatch = session.swatch
        TapOnly(file.name, enabled: file.state == "ready") {
            Task { preview = try? await FileCache.shared.file(file, engine: session.engine) }
        } label: {
            DetailTile(height: height, name: "\(file.name) · \(ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file))\(file.state == "ready" ? "" : " (uploading)")", swatch: swatch) {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                } else {
                    WxImage("doc.text")
                        .foregroundStyle(swatch.fgTertiary)
                }
            }
        }
        .quickLookPreview($preview)
        // Until it loads, try again: at each change, and after a while (FileCache.fileWhenItCan).
        .task(id: "\(file.state)|\(thumbnail == nil ? session.version : -1)") {
            guard file.contentType.hasPrefix("image/"), file.state == "ready", thumbnail == nil else { return }
            if let url = await FileCache.shared.fileWhenItCan(file, engine: session.engine), let picture = Thumbnail.image(at: url, maxPixelSize: 1200) {
                thumbnail = UIImage(cgImage: picture)
            }
        }
    }
}

/// A web page's preview: its og:image (read on the phone, kept in Caches by
/// address, so the same address draws the same) filling a tile, or its globe
/// and site on c.subRow. A tap opens it.
struct LinkTile: View {
    @CurrentSession var session
    @Environment(\.openURL) var openURL
    let address: String
    let name: String?
    let height: CGFloat
    @State private var loaded: (address: String, image: UIImage?, description: String?)?

    var body: some View {
        let swatch = session.swatch
        let image = loaded?.address == address ? loaded?.image : nil
        TapOnly("Open \(URL(string: address)?.host ?? LinkRecord.shortAddress(address))") { if let url = URL(string: address) { openURL(url) } } label: {
            DetailTile(height: height, name: name ?? meta, swatch: swatch) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        .accessibilityLabel("Preview: \(name ?? address)")
                } else {
                    VStack(spacing: 6) {
                        WxImage("globe")
                        Text(LinkRecord.shortAddress(address)).font(DetailFont.font(D.metaFont, .medium, .caption1)).lineLimit(1)
                    }
                    .foregroundStyle(swatch.fgTertiary)
                    .padding(.horizontal, 12)
                }
            }
        }
        .task(id: address) {
            guard let scheme = URL(string: address)?.scheme, ["http", "https"].contains(scheme) else { return }
            let result = await LinkPreviews.shared.preview(address)
            loaded = (address, result.image.flatMap { UIImage(contentsOfFile: $0.path) }, result.preview.description)
        }
    }

    /// The host, and the page's description when it has one.
    var meta: String {
        let host = URL(string: address)?.host ?? LinkRecord.shortAddress(address)
        guard let d = loaded?.description, loaded?.address == address, !d.isEmpty else { return host }
        return "\(host) · \(d)"
    }
}

/// An address that isn't a web page (an email in Mail, mailto:, any other):
/// a row with its symbol and name in c.accent, 44 tall for a finger (36 in the design).
struct AddressRow: View {
    @Environment(\.openURL) var openURL
    let link: LinkRecord
    let swatch: Swatch

    var body: some View {
        TapOnly(link.label) { if let url = URL(string: link.url) { openURL(url) } } label: {
            HStack(spacing: D.markGap) {
                WxImage(link.symbol, size: .iconSmall)
                    .frame(width: D.rowMark)
                Text(link.label).font(DetailFont.font(D.pageText)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(swatch.solidBase)
            .padding(.leading, D.rowMarkInset)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: D.touch, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(swatch.borderSubtle, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// What a page holds that opens (a picture, a file, a web page, an address): a tap
/// opens it, and only a tap. A Button fires when a finger lifts over it, after a
/// sideways swipe across it too (only a scroll cancels one); a tap fails as soon as
/// the finger moves. To VoiceOver it's a button, activated as one.
struct TapOnly<Label: View>: View {
    let name: String
    var enabled = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    init(_ name: String, enabled: Bool = true, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.name = name
        self.enabled = enabled
        self.action = action
        self.label = label
    }

    var body: some View {
        label()
            .contentShape(Rectangle())
            .onTapGesture { if enabled { action() } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { action() } }
            .accessibilityRespondsToUserInteraction(enabled)
    }
}

extension MemberName {
    /// The name, then (an agent's) whose it is in `ownerColor`, one space apart: "Claude for Wx" Ann.
    func text(ownerColor: Color) -> Text {
        guard let owner else { return Text(name) }
        return Text("\(Text(name)) \(Text(owner).foregroundStyle(ownerColor).fontWeight(.regular))")
    }
}

/// Where downloaded files go: iOS's own sheet (Save to Files, Save Images, AirDrop, another app).
struct SaveFilesSheet: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: files, applicationActivities: nil) }
    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
