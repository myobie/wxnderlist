import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WxCore

/// One item (WxCore's PhoneDetail has its measures): no bar at the top; the
/// page edge to edge just under the status bar (no card, no corners) holding one scroll view: the checkbox (a to-do) or
/// the kind's icon, the title and the star; When and Who; a file's or link's
/// preview; related items; the page; comments, which start below the fold
/// with the newest one in a glass bubble. The title and pills stay pinned at
/// the top, the star hangs from the sheet's top-right. The navigation floats
/// at the bottom on glass (iOS's own): Back · the comment capsule with its +
/// (add to this item) · ⋯ (options); writing a comment, Back and ⋯ step aside
/// for Send and ×. Every kind opens as its page.
///
/// For a finger: every touch area is at least 44 points (the 20-point
/// checkbox and the star are touched around what's drawn); long-press menus
/// where the Mac has right-click; "Move to…" in ⋯ (no dragging between lists
/// on a phone).
struct TaskDetailView: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    @Environment(\.closeDetail) var closeDetail
    @Environment(\.inCard) var inCard
    @Environment(\.cardWriting) private var cardWriting
    func goBack() { if let closeDetail { closeDetail.run() } else { dismiss() } }
    let taskID: String
    /// The title being edited, and the stored title it started from: only a
    /// change from `titleBase` is written, and a rename that arrives while the
    /// field is untouched replaces both (so leaving never reverts it).
    @State private var title = ""
    @State private var titleBase = ""
    @State private var comment = ""
    /// Where the caret is in the comment: an "@" typed anywhere offers people, not only at the end.
    @State private var commentSelection: TextSelection?
    /// The keyboard is in the comment field: Back and ⋯ step aside, + is Send, and an × leaves it.
    @FocusState private var writingComment: Bool
    /// Writing the title (its × is here; the page's is in the bar above the keyboard).
    @FocusState private var writingTitle: Bool
    /// The keyboard is up for the page or the title (not the comment): only an × shows, where ⋯ is.
    /// From the keyboard showing until it has gone, so nothing else rides it down.
    @State private var writingPage = false
    /// On screen: not under a to-do opened from this one, whose keyboard isn't this page's.
    @State private var showing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var editingComment: CommentRecord?
    @State private var editedText = ""
    /// + ▸ Subtask: counts up each time (the page starts a subtask line at its end).
    @State private var subtaskRequest = 0
    /// A tap on the empty space below the page: counts up each time (the page's caret goes to its end).
    @State private var writeRequest = 0
    /// The + menu's pickers (showing while picking).
    @State private var pickingPhoto = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var importing = false
    /// + ▸ Add Link: the address being typed.
    @State private var addingLink = false
    @State private var newLink = ""
    /// + ▸ Link an Item: its search sheet is showing.
    @State private var linkingItem = false
    /// Layout, measured (where the comments go and whether their bubble shows):
    /// the pinned title and pills, what's above the comments, the visible part, the comments' top.
    @State private var headerHeight: CGFloat = 0
    @State private var aboveHeight: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0
    @State private var commentsTop: CGFloat = .infinity
    /// The newest comment's bubble shows (their top is below what shows). Kept, not where the
    /// scroll is: a value that changes as it scrolls would redraw the detail every frame.
    @State private var bubbleShows = false
    /// A comment just sent, to scroll to once it's drawn and the keyboard has gone.
    @State private var newCommentID: String?
    @State private var keyboardUp = false
    /// The bottom of what shows, without drawing anything (not observed).
    @State private var visibleBottom = VisibleBottom()
    /// Moved only to keep what was in view as the comment keyboard comes up.
    @State private var scrollPosition = ScrollPosition()
    @State private var reading = ReadingPlace()
    final class VisibleBottom { var y: CGFloat = 0 }

    nonisolated static let contentSpace = "detail-content"

    var body: some View {
        let _ = session.version
        #if DEBUG
        let _ = Draws.count("detail")
        #endif
        let swatch = session.swatch
        if let task = session.task(taskID) {
            let comments = (try? session.store.comments(forTask: task.id)) ?? []
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    // The sheet runs to the screen's bottom, under the navigation (which floats over it).
                    sheet(task, comments: comments, swatch: swatch, proxy: proxy)
                        .padding(.top, D.sheetBelowStatusBar)
                        .ignoresSafeArea(.container, edges: .bottom)
                    // (A card has room for it while you write a comment too.)
                    let bubble = (inCard || !writingComment) && !writingPage && bubbleShows
                    // No fade under the navigation: the writing runs under the glass as it is.
                    VStack(spacing: D.navGap) {
                        if bubble, let latest = comments.last {
                            // In a glass container as the buttons are: glass on its own draws a softer,
                            // thicker rim than glass in a container.
                            GlassEffectContainer {
                                LatestCommentBubble(latest: latest, count: comments.count, swatch: swatch) {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { scroll(to: "comments", proxy) }
                                }
                            }
                            .onAppear { ToastPlace.shared.bubbles += 1 }
                            .onDisappear { ToastPlace.shared.bubbles -= 1 }
                        }
                        navigation(task, swatch: swatch, proxy: proxy)
                    }
                    .padding(.horizontal, inCard ? PadPanes.cardNavigation : D.navSide(writing: writingComment || writingPage))
                    // Where the system's bottom search field sits (28 above the screen's bottom, into the
                    // home indicator's room); on the keyboard while writing.
                    .padding(.bottom, inCard ? PadPanes.cardNavigation : writingComment || writingPage ? D.navAboveKeyboard : D.navBottom(homeIndicator: HomeIndicator.height))
                    // Flat controls don't blur what's under them, so the writing ends above them.
                    .padding(.top, inCard ? PadPanes.cardNavigation : 0)
                    .background { if inCard, !writingPage { swatch.bgRaised } }
                }
                    // Edge to edge: the page's colour behind the status bar too (no card on the list's colour).
                    .background(swatch.bgRaised.ignoresSafeArea())
                    .toolbar(.hidden, for: .navigationBar)
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                        keyboardUp = true
                        // (Beside its list, the keyboard may be the list's.)
                        if showing, !writingComment, !inCard || PageTextView.writing != nil { writingPage = true }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                        if inCard { writingPage = false }
                    }
                    .onChange(of: writingTitle) { _, now in if inCard, now { writingPage = true } }
                    .onChange(of: writingComment || writingTitle) { _, now in if inCard, now { KeyboardDone.addToField() } }
                    .onChange(of: writingComment || writingTitle || writingPage) { _, now in
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { cardWriting?.wrappedValue = now }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                        writingPage = false
                        keyboardUp = false
                        revealNewComment(comments, proxy)
                    }
                    .onChange(of: comments.last?.id) { _, _ in revealNewComment(comments, proxy) }
                    #if DEBUG
                    .onChange(of: comment, initial: true) { _, text in DetailMeasure.commentField = text }
                    #endif
                    .onChange(of: session.sendCommentRequest) { _, words in
                        guard let words else { return }
                        session.sendCommentRequest = nil
                        comment = words
                        sendComment(task.id, proxy: proxy)
                    }
                    .onChange(of: writingComment) { _, now in
                        if now { writingPage = false }
                        guard inCard else { return }
                        if now {
                            reading.keep()
                            if !comments.isEmpty { showThreadEnd(proxy) }
                        } else if PageTextView.writing == nil {
                            goBackToReading()
                        }
                    }
                    .task { if let agents = try? await session.engine.agents(), agents != session.fetchedAgents { session.ownAgents = agents } }
                    // A to-do opened from this one has its own keyboard.
                    .modifier(IgnoresKeyboardOver())
                    .onAppear {
                        showing = true
                        title = task.title
                        titleBase = task.title
                        session.perform { try await $0.markRead(task: task.id) }
                    }
                    // A comment that comes in while the to-do is open is seen: the newest thing
                    // someone else did on it changes once the comment is stored.
                    .onChange(of: try? session.store.latestActivity(onTask: task.id)) {
                        if scenePhase == .active { session.perform { try await $0.markRead(task: task.id) } }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active, showing { session.perform { try await $0.markRead(task: task.id) } }
                    }
                    .onChange(of: task.title) { _, stored in
                        // Untouched field: show the new title. Edited: keep the edit (it's written on leaving).
                        if title == titleBase { title = stored }
                        titleBase = stored
                    }
                    .onDisappear {
                        showing = false
                        cardWriting?.wrappedValue = false
                        saveTitle()
                    }
                    .task {
                        // Automation (and links) can ask for a part, once.
                        if let target = session.scrollTarget {
                            session.scrollTarget = nil
                            try? await Task.sleep(for: .milliseconds(400))
                            withAnimation { scroll(to: target, proxy) }
                        }
                    }
            }
            .modifier(AgentAskAlert(inRow: false) { name, typing in
                let done = Mention.write(name, in: comment, at: typing)
                comment = done.text
                commentSelection = TextSelection(insertionPoint: comment.index(comment.startIndex, offsetBy: min(done.caret, comment.count)))
                writingComment = true
            })
            .alert("Add Link", isPresented: $addingLink) {
                TextField("https://…", text: $newLink)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("Add") { AddLink.add(session, taskID: task.id, newLink) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A web page, an email or any address.")
            }
            .alert("Edit Comment", isPresented: Binding(get: { editingComment != nil }, set: { if !$0 { editingComment = nil } })) {
                TextField("Comment", text: $editedText)
                Button("Save") {
                    guard let c = editingComment else { return }
                    let text = editedText
                    session.perform { try await $0.editComment(c.id, text: text) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $photos, maxSelectionCount: PickedMedia.most,
                          selectionBehavior: .ordered, matching: PickedMedia.kinds)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    await AttachButtons.attach(session, taskID: task.id, picked: items)
                    photos = []
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                for url in (try? result.get()) ?? [] {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    AttachButtons.attach(session, taskID: task.id, copying: url,
                                         type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
                }
            }
            .sheet(isPresented: $linkingItem) {
                LinkItemSheet(taskID: task.id)
                    .presentationBackground(swatch.bgRaised)
            }
            .sheet(isPresented: $takingPhoto) {
                CameraPicker { image in
                    if let data = image.jpegData(compressionQuality: 0.85) { AttachButtons.attach(session, taskID: task.id, data: data, name: "Photo.jpg", type: "image/jpeg") }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { session.showDuePlan }, set: { session.showDuePlan = $0 })) {
                // Its detents and surface are its own (it fits its content as Repeat to-do and Remind me change).
                DuePlanView(taskID: task.id)
            }
            .sheet(isPresented: Binding(get: { session.downloaded != nil }, set: { if !$0 { session.downloaded = nil } })) {
                if let files = session.downloaded { SaveFilesSheet(files: files) }
            }
        } else {
            ContentUnavailableView("Deleted", icon: "trash")
        }
    }

    /// Writing a comment, a tap anywhere above it only puts the keyboard away: it doesn't also open,
    /// tick or write on what's under it. In the scrolled content, so a drag still scrolls.
    @ViewBuilder var tapStopsWriting: some View {
        if writingComment, !inCard {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { writingComment = false }
                .accessibilityHidden(true)
        }
    }

    /// Empty space below the page: a tap there writes on the page (the caret at its end).
    func writeHere(height: CGFloat) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
            .onTapGesture { writeRequest += 1 }
            .accessibilityHidden(true)
    }

    /// Scrolls to a part ("comments": their top just under the pinned title and pills).
    func scroll(to target: String, _ proxy: ScrollViewProxy) {
        if target == "comments", visibleHeight > 0 {
            proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: min(1, headerHeight / visibleHeight)))
        } else {
            proxy.scrollTo(target, anchor: .top)
        }
    }

    /// The sheet: the full width on c.row, top corners 24, its scroll view
    /// (title and pills pinned at the top; 12 in at the top and sides, 132 at
    /// the bottom for the navigation), the star hanging from its top-right.
    @ViewBuilder func sheet(_ task: TaskRecord, comments: [CommentRecord], swatch: Swatch, proxy: ScrollViewProxy) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: D.cardRadius, topTrailingRadius: D.cardRadius, style: .continuous)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    // One item, so all of it stays made while it scrolls (the page keeps its editing).
                    VStack(alignment: .leading, spacing: 0) {
                        // The body, inside its 0 6 wrapper.
                        VStack(alignment: .leading, spacing: 0) {
                            top(task, swatch: swatch)
                            RelatedSection(task: task)
                            PageView(taskID: task.id, hiding: Self.ownFiles(task, session: session),
                                     addLink: { newLink = ""; addingLink = true }, addPhoto: { pickingPhoto = true }, addFile: { importing = true },
                                     subtaskRequest: subtaskRequest, writeRequest: writeRequest)
                                .equatable()
                            writeHere(height: D.pageBottom)
                            Color.clear.frame(height: 0).id("files")
                        }
                        .padding(.horizontal, D.bodyInset)
                        // The header's height is where the body starts: measured on the (pinned) header itself,
                        // it kept the height of a narrower first layout (an iPad's pane opening).
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: {
                            // Only a real move: a third of a point measured again differs in its last digit, and keeping that redrew for ever.
                            if CommentsFold.moved(headerHeight, $0.minY) { headerHeight = $0.minY }
                            if CommentsFold.moved(aboveHeight, $0.height) { aboveHeight = $0.height }
                        }
                        if !comments.isEmpty {
                            // Comments start below the fold (the screen's bottom: nothing of them shows behind the navigation).
                            writeHere(height: CommentsFold.spacer(visible: visibleHeight, above: headerHeight + aboveHeight))
                            Color.clear.frame(height: 0).id("comments")
                            commentList(comments, swatch: swatch)
                                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { if CommentsFold.moved(commentsTop, $0) { commentsTop = $0 } }
                                .padding(.bottom, inCard ? PadPanes.cardThreadEnd : D.scrollBottom)
                            // The thread's end, below the room kept for the navigation: scrolled to the
                            // bottom, the newest comment shows whole above the comment box.
                            Color.clear.frame(height: 0).id("comments-end")
                        } else {
                            // The rest of the screen (at least the room left for the navigation).
                            writeHere(height: CommentsFold.spacer(visible: visibleHeight, above: headerHeight + aboveHeight + D.scrollBottom) + D.scrollBottom)
                        }
                    }
                } header: {
                    header(task, swatch: swatch)
                        .measured("pinned-header", global: true)
                        // Where a held selection handle scrolls the page up (PageEdges).
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { PageEdges.pinnedBottom = $0 }
                }
            }
            .padding(.horizontal, D.cardPadding)
            .overlay { tapStopsWriting }
            .coordinateSpace(.named(Self.contentSpace))
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($scrollPosition)
        // The comment keyboard keeps what was in view: it comes up as a bottom inset, and the writing
        // scrolls up as much, so what was just above the field still is (and stays when it goes).
        // The page's own keyboard keeps the caret in view itself.
        .onScrollGeometryChange(for: KeyboardInset.self) {
            KeyboardInset(bottom: $0.contentInsets.bottom, offset: $0.contentOffset.y + $0.contentInsets.top,
                          content: $0.contentSize.height, visible: $0.containerSize.height - $0.contentInsets.top)
        } action: { old, new in
            // In a card, a comment is written with the newest ones above it: as the keyboard comes and the
            // card changes size, not as you scroll.
            if inCard { reading.offset = new.offset }
            if inCard, !writingComment, reading.goingBack {
                if old.bottom != new.bottom || old.visible != new.visible || old.content != new.content { scrollBackToReading() }
                return
            }
            if inCard, !comments.isEmpty {
                if writingComment, old.bottom != new.bottom || old.visible != new.visible || old.content != new.content { showThreadEnd(proxy) }
                return
            }
            // What's worth keeping in view ends with the comments, or (none) with the page: not the room below.
            let writing = comments.isEmpty ? headerHeight + aboveHeight : .greatestFiniteMagnitude
            guard writingComment, let y = KeyboardInset.scroll(from: old, to: new, writingEnds: writing) else { return }
            // (After the keyboard's own adjustment, which would undo it.)
            DispatchQueue.main.async { scrollPosition.scrollTo(y: y) }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.visibleRect.height } action: { _, height in if CommentsFold.moved(visibleHeight, height) { visibleHeight = height } }
        .onScrollGeometryChange(for: CGFloat.self) { $0.visibleRect.maxY } action: { _, bottom in
            visibleBottom.y = bottom
            let shows = CommentsFold.bubbleShows(count: comments.count, commentsTop: commentsTop, visibleBottom: bottom)
            if shows != bubbleShows { bubbleShows = shows }
        }
        .onChange(of: commentsTop) { _, top in
            bubbleShows = CommentsFold.bubbleShows(count: comments.count, commentsTop: top, visibleBottom: visibleBottom.y)
        }
        .onChange(of: comments.count) { _, count in
            bubbleShows = CommentsFold.bubbleShows(count: count, commentsTop: commentsTop, visibleBottom: visibleBottom.y)
        }
        .clipShape(shape)
        .background(shape.fill(swatch.bgRaised))
        // The star hangs from the sheet's top edge, 18 from its right (touched 42 × 52).
        .overlay(alignment: .topTrailing) {
            Button {
                session.toggleStar(task)
            } label: {
                DetailStar(starred: task.starred, swatch: swatch, start: session.actionStart(.star(task.id)))
                    .frame(width: D.ribbonWidth, height: D.ribbonHeight)
                    .frame(width: D.starTarget.width, height: D.starTarget.height, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, D.ribbonRight - (D.starTarget.width - D.ribbonWidth) / 2)
            .accessibilityLabel(task.starred ? "Unstar" : "Star")
        }
        .measured("card", global: true)
        .coordinateSpace(.named(DetailMeasure.space))
    }

    /// Pinned at the scroll view's top (on c.row, covering what scrolls under):
    /// 12 above, the title, then When and Who.
    func header(_ task: TaskRecord, swatch: Swatch) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: D.topSpacer)
            titleBlock(task, swatch: swatch)
            pills(task, swatch: swatch)
                .padding(.top, D.pillsTop)
                .padding(.bottom, D.pillsBottom)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { swatch.bgRaised.padding(.horizontal, -D.cardPadding) }
    }

    /// The title, 24 / 30 bold, its text 40 in and 40 short of the right (the star's room);
    /// a to-do's checkbox, 22, 6 in, in the middle of the first line. A page, link or file has
    /// no checkbox: its title starts 6 in, where the checkbox would.
    func titleBlock(_ task: TaskRecord, swatch: Swatch) -> some View {
        ZStack(alignment: .topLeading) {
            TextField(text: $title, prompt: Text("To-do").foregroundStyle(swatch.fgTertiary), axis: .vertical) { Text("Title") }
                .font(DetailFont.font(D.titleSize, .bold, .title3))
                .lineSpacing(DetailFont.lineSpacing(D.titleSize, line: D.titleLine, .title3))
                .foregroundStyle(swatch.fgPrimary)
                .onSubmit(saveTitle)
                .focused($writingTitle)
                .accessibilityIdentifier("detail-title")
                .frame(minHeight: DetailFont.scaled(D.titleLine, .title3))
                .measured("title")
                .padding(.vertical, D.titlePadding)
                .padding(.leading, D.titleInset(for: task.kind))
                .padding(.trailing, D.titleTrailing)
            if task.kind == .todo {
                // The same state and tap as the row's checkbox.
                let state = TaskRowState(task: task, pending: session.pendingCompletions)
                Button {
                    session.tapComplete(task, pause: reduceMotion ? 0.15 : 0.5)
                } label: {
                    ThemeCheckbox(checked: state.checked, swatch: swatch, side: D.checkbox, start: session.actionStart(.check(task.id)))
                        .touchArea(width: D.checkbox, height: D.checkbox)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.actionTitle)
                .frame(width: D.checkbox, height: D.checkbox)
                .measured("checkbox")
                .padding(.leading, D.checkboxInset)
                .padding(.top, D.checkboxTop)
            }
        }
    }

    /// Under the pills: a link item's preview (its page's picture, then its
    /// host and description), a file item's file (a tap shows it in Quick
    /// Look). Nothing for a to-do or a page item.
    @ViewBuilder func top(_ task: TaskRecord, swatch: Swatch) -> some View {
        switch task.kind {
        case .link, .todo, .page:
            // A link's preview, kept when it's turned into a to-do or a page.
            if let address = task.previewAddress, URL(string: address) != nil {
                LinkTile(address: address, name: nil, height: D.previewHeight)
                    .measured("preview")
                    .padding(.bottom, D.previewBottom)
            }
        case .file:
            if let file = (try? session.store.ownFile(of: task)) ?? nil {
                FileTile(file: file, height: D.previewHeight)
                    .measured("preview")
                    .padding(.bottom, D.previewBottom)
            }
        }
    }

    /// A file item's own file shows above the page, so the page doesn't draw it again.
    static func ownFiles(_ task: TaskRecord, session: Session) -> Set<String> {
        guard let file = (try? session.store.ownFile(of: task)) ?? nil else { return [] }
        return [file.id.lowercased()]
    }

    /// When and Who, 8 apart, starting where the title's text starts. When
    /// opens the due plan; Who lists the people it can be assigned to.
    func pills(_ task: TaskRecord, swatch: Swatch) -> some View {
        let today = Store.localDate()
        let overdue = task.dueDate.map { $0 < today && !task.completed } ?? false
        let reminder = ((try? session.store.reminder(forTask: task.id)) ?? nil).flatMap { ReminderRule.effectiveDate($0, due: task.dueDate) }
        let repeats = task.recurrenceType != nil
        let when = DueLabel.summary(due: task.dueDate, reminder: reminder, repeats: false, today: today)
        let set = when != nil || repeats
        let whenColor = !set ? swatch.pills : overdue ? swatch.lateText : swatch.setText
        return HStack(spacing: D.pillGap) {
            Button { session.showDuePlan = true } label: {
                // Repeat with no date still says When (as on the web: "When ↻").
                DetailPill(text: when ?? String(localized: "When"), repeats: repeats, textColor: whenColor,
                           fill: !set ? swatch.fillArea : overdue ? swatch.lateFill : swatch.setFill, leadingPadding: 10) {
                    WxImage(set ? "calendar.fill" : "calendar", size: .iconSmall).foregroundStyle(whenColor)
                        .frame(width: D.pillIcon, height: D.pillIcon)
                }
            }
            .buttonStyle(.plain)
            .measured("pill-when")
            .accessibilityLabel(task.dueDate.map { "Due \(DueLabel.long($0, today: today))" } ?? "When")
            // A native menu of people, as Reminders does it (not a sheet).
            Menu { AssignMenuItems(task: task) } label: {
                if let who = task.assigneeID {
                    DetailPill(text: who == session.me ? String(localized: "Me") : session.member(who).name,
                               owner: who == session.me ? nil : session.member(who).owner, ownerColor: swatch.setText, textColor: swatch.setText,
                               fill: swatch.setFill, leadingPadding: 5) {
                        AvatarView(userID: who, size: D.pillAvatar, initialSize: 11)
                    }
                } else {
                    DetailPill(text: String(localized: "Who"), textColor: swatch.pills, fill: swatch.fillArea, leadingPadding: 10) {
                        WxImage("person", size: .iconSmall).foregroundStyle(swatch.pills)
                            .frame(width: D.pillIcon, height: D.pillIcon)
                    }
                }
            }
            .buttonStyle(.plain)
            .measured("pill-who")
            .accessibilityLabel(task.assigneeID.map { "Assigned to \($0 == session.me ? session.userName($0) : session.member($0).spoken)" } ?? "Who")
            Spacer(minLength: 0)
        }
        .padding(.leading, D.titleInset(for: task.kind))
    }


    /// The comments: 26 below the page, a 1 c.line rule, 18, then 16 between each.
    func commentList(_ comments: [CommentRecord], swatch: Swatch) -> some View {
        // "just now", "5 minutes ago": redrawn as each minute passes.
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: D.commentGap) {
                ForEach(Array(comments.enumerated()), id: \.element.id) { i, c in
                    DetailComment(comment: c, now: context.date, swatch: swatch) { editedText = c.text; editingComment = c }
                        .measured(i == 0 ? "comment" : "comment-\(i)")
                        .measured(i == comments.count - 1 ? "comment-last" : "comment-earlier-\(i)", global: true)
                }
            }
            .padding(.top, D.commentsRuleGap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(swatch.borderSubtle).frame(height: 1) }
            .padding(.top, D.commentsAbove)
            .padding(.bottom, 4)
        }
    }

    /// The navigation, floating at the bottom on glass: Back (52) · the
    /// comment capsule (52 tall: "Add a comment…" and, at its end, a 36 + for
    /// what goes on the page) · ⋯ (52, the options), 10 apart. Writing a
    /// comment, Back and ⋯ step aside: the capsule is the field (it grows with
    /// what's typed, up to six lines), the bar's full width, with a 40 Send at its end.
    /// A tap anywhere above it puts the keyboard away (`tapStopsWriting`; what's typed
    /// stays), as Done does in an iPad's keyboard row. Sending empties the field,
    /// puts the keyboard away and shows the comment in the thread.
    func navigation(_ task: TaskRecord, swatch: Swatch, proxy: ScrollViewProxy) -> some View {
        let listName = session.list(task.listID)?.displayName ?? ""
        let empty = comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // "@" and some letters before the caret: the people it could be, to tap.
        let typing = writingComment ? Mention.typing(comment, caret: commentCaret) : nil
        let names: [String] = mentionOffers(typing, listID: task.listID)
        // In a list with no agents: one of yours, or making one.
        let offered = typing == nil ? nil : session.agentOffers(inList: task.listID)
        let agents: [AgentOffer] = typing.flatMap { offered?.typed($0.query) } ?? []
        return VStack(alignment: .leading, spacing: 8) {
        if let typing, !names.isEmpty || !agents.isEmpty {
            mentionChips(typing, names: names, agents: agents, place: offered?.place, listID: task.listID, swatch: swatch)
        }
        // One glass group (the native way to draw glass side by side).
        GlassEffectContainer(spacing: D.navGap) { HStack(alignment: .bottom, spacing: D.navGap) {
            if writingPage {
                // Writing the page, its × is in the bar above the keyboard, beside the block buttons
                // (PageTextView's blockBar), so it never sits over them; writing the title, it's here.
                // (An iPad's Done is in the keyboard's row: KeyboardDone.)
                if writingTitle, !inCard {
                    Spacer(minLength: 0)
                    Button {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } label: { DetailControl(symbol: "xmark", swatch: swatch) }
                        .buttonStyle(PressScale())
                        .measured("control-cancel", global: true)
                        .accessibilityLabel("Stop writing")
                        .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
                }
            } else {
            if !writingComment, closeDetail?.goesBack != false {
                Button { saveTitle(); goBack() } label: { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                    .buttonStyle(PressScale())
                    .measured("control-back", global: true)
                    .accessibilityLabel(listName.isEmpty ? "Back" : "Back to \(listName)")
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            if inCard, !writingComment {
                plusMenu(task, swatch: swatch)
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            // Type-erased: the whole bar's type nests so deep that a Debug build ran out of main-thread
            // stack working it out as a to-do opened (as the list's add bar did; testCustomRepeat).
            AnyView(
            HStack(alignment: .bottom, spacing: 8) {
                TextField(text: $comment, selection: $commentSelection, prompt: Text("Add a comment…").foregroundStyle(swatch.fgSecondary), axis: .vertical) { Text("Comment") }
                    .font(DetailFont.font(D.fieldText))
                    .foregroundStyle(swatch.fgPrimary)
                    .focused($writingComment)
                    .accessibilityIdentifier("comment-text")
                    // The tap above the field, for VoiceOver.
                    .accessibilityAction(named: "Stop writing") { writingComment = false }
                    .lineLimit(1...6)
                    // Return is a new line; the button sends.
                    .padding(.vertical, (navControl - 22) / 2)
                    // One line (17 type, about 22) is less than the capsule, so the + and Send sit centred in it.
                    .frame(maxWidth: .infinity, minHeight: navControl, alignment: .leading)
                    .contentShape(Rectangle())
                    // The capsule's padding is the field too (not the + beside it).
                    .onTapGesture { writingComment = true }
                    .measured("comment-text", global: true)
                if writingComment {
                    Button { sendComment(task.id, proxy: proxy) } label: {
                        WxImage("arrow.up")
                            .foregroundStyle(empty ? swatch.fgSecondary : swatch.onSolid)
                            .frame(width: D.navSend, height: D.navSend)
                            .background(Circle().fill(!empty ? swatch.solidBase : inCard ? swatch.bgRaised : swatch.fillArea))
                            .touchArea(width: D.navSend, height: D.navSend)
                    }
                    .buttonStyle(PressScale())
                    .disabled(empty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .padding(.bottom, (navControl - D.navSend) / 2)
                    .measured("control-send", global: true)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("comment-send")
                } else if !inCard {
                    plusMenu(task, swatch: swatch)
                        .padding(.bottom, (navControl - D.navPlus) / 2)
                }
            }
            .padding(.leading, D.navFieldLeading)
            // In a card, Send has the same room at its right as above and below it.
            .padding(.trailing, inCard ? (navControl - D.navSend) / 2 : D.navFieldTrailing)
            .frame(minHeight: navControl)
            // A capsule while it's one line.
            .navGlass(RoundedRectangle(cornerRadius: navControl / 2, style: .continuous), swatch: swatch)
            .measured("comment-field", global: true)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("comment-field")
            )
            if !writingComment {
                optionsMenu(task, swatch: swatch)
                    .accessibilityIdentifier("detail-more")
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            }
        }
        // One short, eased movement; none with Reduce Motion.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: writingComment)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: writingPage) }
        .sheet(isPresented: Binding(get: { session.showHistoryFor == task.id }, set: { if !$0 { session.showHistoryFor = nil } })) {
            NavigationStack { HistoryView(subject: .task(task.id)) }
        }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: names)
    }

    /// The caret in the comment, in characters (its end when the field hasn't said).
    var commentCaret: Int {
        guard let selection = commentSelection, case .selection(let range) = selection.indices,
              range.upperBound <= comment.endIndex else { return comment.count }
        return comment.distance(from: comment.startIndex, to: range.upperBound)
    }

    /// The names to offer for the mention being typed (none: not typing one).
    func mentionOffers(_ typing: Mention.Typing?, listID: String) -> [String] {
        guard let typing else { return [] }
        let all: [String] = (try? session.store.mentionNames(inList: listID, me: session.me)) ?? []
        return Mention.offers(typing.query, names: all).map { all[$0] }
    }

    /// The people an "@…" before the caret could be, to tap: a tap writes "@Name ".
    func mentionChips(_ typing: Mention.Typing, names: [String], agents: [AgentOffer], place: AgentPlace?, listID: String, swatch: Swatch) -> some View {
        let members = (try? session.store.mentionMembers(inList: listID, me: session.me)) ?? [:]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(names, id: \.self) { name in
                    Button {
                        let done = Mention.complete(comment, typing, name: name)
                        comment = done.text
                        commentSelection = TextSelection(insertionPoint: comment.index(comment.startIndex, offsetBy: min(done.caret, comment.count)))
                    } label: {
                        // An agent: whose it is after its name, dimmer.
                        Text("\(Text("@" + name))\(members[name]?.owner.map { Text(" " + $0).fontWeight(.regular).foregroundStyle(swatch.onButtons.opacity(0.75)) } ?? Text(""))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(swatch.onButtons)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(swatch.buttons, in: Capsule())
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Mention \(members[name]?.spoken ?? name)")
                    .accessibilityIdentifier("mention:" + name)
                }
                if let place {
                    ForEach(agents) { offer in
                        Button { session.pick(offer, at: place, then: .mention(typing)) } label: {
                            Text(offer.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(swatch.pills)
                                .padding(.horizontal, 16)
                                .frame(height: 32)
                                .background(swatch.fillArea, in: Capsule())
                        }
                        .buttonStyle(PressScale())
                        .accessibilityIdentifier("mention:" + offer.title)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
        .transition(.opacity)
    }

    /// + at the comment capsule's end: what goes on the page (every kind has one), and linking an item.
    func plusMenu(_ task: TaskRecord, swatch: Swatch) -> some View {
        PlusMenu(taskID: task.id, swatch: swatch, inCard: inCard) { choice in
            switch choice {
            case .subtask: subtaskRequest += 1
            case .photo: pickingPhoto = true
            case .camera: takingPhoto = true
            case .file: importing = true
            case .link:
                // The clipboard's address, when it holds one.
                newLink = UIPasteboard.general.string.flatMap { LinkRecord.isAddress($0) ? $0 : nil } ?? ""
                addingLink = true
            case .item: linkingItem = true
            }
        }
    }

    /// ⋯: Star, Move to…, Share, History…, Delete (and who made it, who ticked it).
    func optionsMenu(_ task: TaskRecord, swatch: Swatch) -> some View {
        Menu {
            // Who made it, and who ticked it (as the web's ⋯ says): lines, not actions.
            if task.createdByID != nil || (task.completed && task.completedByID != nil) {
                Section {
                    if let creator = task.createdByID { Text("Created by \(session.userName(creator))") }
                    if task.completed, let finisher = task.completedByID { Text("Completed by \(session.userName(finisher))") }
                }
            }
            Button {
                session.toggleStar(task)
            } label: { Label(task.starred ? "Remove Star" : "Star", icon: task.starred ? "star.slash" : "star") }
            if task.kind != .todo {
                Button { session.perform { try await $0.setKind(task.id, .todo) } } label: { Label("Turn Into To-Do", icon: "checkmark.square") }
            } else if TaskRowState(task: task, pending: session.pendingCompletions).canTurnIntoPage {
                Button { session.perform { try await $0.setKind(task.id, .page) } } label: { Label("Turn Into Page", icon: "doc.text") }
            }
            MoveToListMenu(taskID: task.id, listID: task.listID, title: "Move to List…")
            ShareLink(item: task.url.map { "\(task.title)\n\($0)" } ?? task.title) { Label("Share…", icon: "square.and.arrow.up") }
            Button { session.copyLink(task) } label: { Label("Copy Link", icon: "link") }
            // The page's writing, subtasks and links as Markdown (PageText.markdown): pasted on a page, the same blocks again.
            if let markdown = try? session.store.pageMarkdown(taskID: task.id), !markdown.isEmpty {
                Button { UIPasteboard.general.string = markdown } label: { Label("Copy Page as Markdown", icon: "doc.on.doc") }
            }
            // Every attached file, then where to: Save to Files, Save Images, another app.
            let files = (try? session.store.files(forTask: task.id)) ?? []
            if let title = FileDownloads.menuTitle(files) {
                Button { session.download(FileDownloads.ready(files)) } label: { Label(title, icon: "arrow.down.circle") }
            }
            Button { session.showHistoryFor = task.id } label: { Label("History…", icon: "clock.arrow.circlepath") }
            Divider()
            Button(role: .destructive) {
                session.deleteWithUndo(task)
                goBack()
            } label: { Label(task.kind == .todo ? "Delete To-Do" : "Delete", icon: "trash") }
        } label: { DetailControl(symbol: "ellipsis", swatch: swatch) }
        .measured("control-more", global: true)
        .accessibilityLabel("To-do options")
    }

    /// Writes the title only if it was changed from what it started as.
    func saveTitle() {
        let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, title != titleBase, new != titleBase else { return }
        let id = taskID
        titleBase = new
        session.perform({ try await $0.updateTask(id) { $0.title = new } }, then: {
            // A failed write redraws from state (the stored title), not the text that failed.
            if let stored = session.task(id)?.title, stored != new {
                title = stored
                titleBase = stored
            }
        })
    }

    /// The comment field's height, and the buttons' beside it.
    var navControl: CGFloat { inCard ? PadPanes.cardControl : D.navControl }

    /// The newest comments, above the comment field.
    func showThreadEnd(_ proxy: ScrollViewProxy) {
        // (After the keyboard's own adjustment, which would undo it.)
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo("comments-end", anchor: .bottom) }
        }
    }

    /// Done with a comment in a card: back to what was in view before it. (One just sent shows in the bubble
    /// over the field.) Again as the keyboard goes and the card gets its size back, for as long as that takes.
    func goBackToReading() {
        guard reading.kept != nil else { return }
        newCommentID = nil
        reading.goingBack = true
        scrollBackToReading()
        let reading = reading
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.8))
            if !writingComment { reading.kept = nil }
            reading.goingBack = false
        }
    }

    func scrollBackToReading() {
        DispatchQueue.main.async {
            guard let y = reading.kept else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { scrollPosition.scrollTo(y: y) }
        }
    }

    /// Once the comment just sent is in the thread and the keyboard has gone: scrolled to the
    /// thread's end, so all of it shows above the comment box, however many lines it has.
    func revealNewComment(_ comments: [CommentRecord], _ proxy: ScrollViewProxy) {
        guard !inCard, let id = newCommentID, !keyboardUp, comments.last?.id == id else { return }
        newCommentID = nil
        Task { @MainActor in
            // After this pass: the thread has just grown by the new comment.
            await Task.yield()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo("comments-end", anchor: .bottom) }
        }
    }

    /// Send: the field empties at once and the keyboard goes, and the comment (in the store as
    /// soon as it's written here) is scrolled to in the thread; a failure puts the words back
    /// and says why (WxCore's CommentDraft).
    func sendComment(_ taskID: String, proxy: ScrollViewProxy) {
        guard let text = CommentDraft.toSend(comment) else { return }
        // The keyboard first: going, it commits a word it was still suggesting into the field,
        // which would come back after the field is emptied.
        writingComment = false
        comment = ""
        let session = session
        Task { @MainActor in
            await Task.yield()
            comment = ""
            do {
                let posted = try await session.engine.addComment(to: taskID, text: text)
                newCommentID = posted.id
                revealNewComment((try? session.store.comments(forTask: taskID)) ?? [], proxy)
                await session.coordinator.nudge()
            } catch {
                comment = CommentDraft.afterFailure(sent: text, field: comment)
                session.showToast(CommentDraft.failure(Session.describe(error)))
            }
        }
    }
}

/// Items linked to this one (WxCore's `Store.relatedItems`), under the
/// preview, drawn as the page's subtask rows: 48 tall on c.sub (radius 12, 4
/// apart), a 22 mark 14 in, the title in 17 where a subtask's is, and an unlink button. Tap a row to open it, the button to unlink (or
/// long-press for Unlink). One in another list shows its list's name and
/// opens there. One made on an item in another list says "Linked from … in
/// …" (that list's to undo: no button). One whose item you can't see says
/// only that (never its title). Linking one is in the + menu (as on the Mac).
struct RelatedSection: View {
    @CurrentSession var session
    let task: TaskRecord

    var body: some View {
        let related = (try? session.store.relatedItems(to: task.id)) ?? []
        let swatch = session.swatch
        if !related.isEmpty {
            VStack(alignment: .leading, spacing: D.relatedGap) {
                ForEach(Array(related.enumerated()), id: \.element.link.id) { i, entry in
                    row(entry, swatch: swatch, first: i == 0)
                        .measured(i == 0 ? "related" : "related-\(i)")
                }
            }
            .padding(.bottom, D.relatedBottom)
        }
    }

    func unlink(_ entry: RelatedItem) {
        let id = entry.link.id
        session.perform { try await $0.unlink(id) }
    }

    @ViewBuilder
    func row(_ entry: RelatedItem, swatch: Swatch, first: Bool) -> some View {
        if let item = entry.item {
            let listName = entry.list?.displayName
            HStack(spacing: 12) {
                Button {
                    // In this list: on top of it. In another: that list, then the item.
                    if entry.list == nil { session.path.append(.task(item.id)) } else { session.open(taskID: item.id) }
                } label: {
                    HStack(spacing: Self.markGap) {
                        mark(item, swatch: swatch)
                            .measured(first ? "related-mark" : "related-mark-other")
                        VStack(alignment: .leading, spacing: 0) {
                            Text(entry.isFrom ? "Linked from \(item.title)" : item.title)
                                .font(DetailFont.font(D.relatedLabel)).foregroundStyle(swatch.fgPrimary).lineLimit(1)
                                .measured(first ? "related-title" : "related-title-other")
                            if let listName {
                                Text(entry.isFrom ? "in \(listName)" : listName)
                                    .font(DetailFont.font(11, .regular, .caption1)).foregroundStyle(swatch.fgSecondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: D.relatedRow)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // A link made in another list is that list's to undo.
                if !entry.isFrom { unlinkButton(entry, swatch: swatch) }
            }
            .padding(.leading, D.rowMarkInset)
            .padding(.trailing, 8)
            .background(RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous).fill(swatch.bgBase))
            .contextMenu {
                if !entry.isFrom { Button("Unlink", role: .destructive) { unlink(entry) } }
            }
        } else {
            HStack(spacing: Self.markGap) {
                WxImage("link", size: .iconSmall).foregroundStyle(swatch.fgSecondary)
                    .frame(width: D.relatedMark, height: D.relatedMark)
                Text(entry.title).font(DetailFont.font(D.relatedLabel)).foregroundStyle(swatch.fgSecondary).lineLimit(1)
                Spacer(minLength: 0)
                unlinkButton(entry, swatch: swatch)
            }
            .padding(.leading, D.rowMarkInset)
            .padding(.trailing, 8)
            .frame(minHeight: D.relatedRow)
            .background(RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous).fill(swatch.bgBase))
            .contextMenu { Button("Unlink", role: .destructive) { unlink(entry) } }
        }
    }

    func unlinkButton(_ entry: RelatedItem, swatch: Swatch) -> some View {
        Button { unlink(entry) } label: {
            WxImage("link", size: .iconSmall)
                .foregroundStyle(swatch.buttons)
                .frame(width: D.unlinkButton, height: D.unlinkButton)
                .contentShape(Circle())
                .touchArea(width: D.unlinkButton, height: D.unlinkButton)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Unlink")
    }

    /// Between a row's mark and its title: 12, as a subtask's.
    static let markGap = D.markGap

    /// The row's 22 mark (a subtask's box): a to-do's box, a page's four lines, a picture's or link's thumbnail.
    @ViewBuilder func mark(_ item: TaskRecord, swatch: Swatch) -> some View {
        let side = D.relatedMark
        switch item.kind {
        case .todo:
            ThemeCheckbox(checked: item.completed, swatch: swatch, side: side)
        case .page:
            VStack(alignment: .leading, spacing: 3) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(swatch.fillBase).frame(width: i == 3 ? side * 0.62 : side, height: 2.5)
                }
            }
            .frame(width: side, height: side)
        case .link, .file:
            KindTileView(task: item, fileType: ItemFilter.fileType(item, store: session.store), side: side, radius: side * 7 / 24, edge: true)
        }
    }
}

/// + ▸ Add Link: a link on the item's page.
enum AddLink {
    /// Adds a link (a bare "example.com" gets https://); the page then fills in its title and description.
    static func add(_ session: Session, taskID: String, _ text: String) {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !LinkRecord.isAddress(address), address.contains("."), !address.contains(" ") { address = "https://" + address }
        let url = address
        session.perform { engine in
            let link = try await engine.addLink(to: taskID, url: url)
            await engine.describeFromPage(link.id)
        }
    }
}

/// The sheet's bottom inset (the keyboard's, while it's up) and where it's scrolled to, as
/// `scrollTo(y:)` counts it (from the content's top, below the top inset).
/// The to-do's scroll view as the comment keyboard comes up: its bottom inset (the keyboard),
/// how far it's scrolled from the content's top, the content's height, and the height under
/// the top inset.
struct KeyboardInset: Equatable {
    var bottom: CGFloat
    var offset: CGFloat
    var content: CGFloat = 0
    var visible: CGFloat = 0

    /// Where to scroll so the writing that was in view stays above the comment field: up by as much
    /// as the keyboard covers of it (at most what the keyboard took), never past the content's end.
    /// `writingEnds`: where the writing ends, from the content's top (below it is only room). Nil: stay
    /// (a short to-do doesn't move: its page slid under the pinned title, Dec 23).
    static func scroll(from old: KeyboardInset, to new: KeyboardInset, writingEnds: CGFloat = .greatestFiniteMagnitude) -> CGFloat? {
        guard new.bottom > old.bottom + 1 else { return nil }
        // The visible height is already what's above the keyboard (the scroll view shrinks first, then
        // gets the keyboard as a bottom inset too: measured, Dec 23), so the inset isn't taken again.
        let shownBottom = new.offset + new.visible
        let covered = min(new.bottom - old.bottom, writingEnds - shownBottom)
        let end = new.content - (new.visible - new.bottom)
        let y = min(new.offset + covered, end)
        return y > new.offset + 0.5 ? y : nil
    }
}

/// Where an iPad's open to-do was scrolled to before you wrote a comment. Not state: nothing is drawn from it.
@MainActor final class ReadingPlace {
    var offset: CGFloat = 0
    var kept: CGFloat?
    var goingBack = false

    /// Unless it's still on its way back there from the last comment.
    func keep() {
        if !goingBack { kept = offset }
        goingBack = false
    }
}

/// The to-do's + menu. A view of its own, so the read it needs isn't made inside the whole detail's
/// body: that ran out of the main thread's stack in a Debug build as a to-do opened.
struct PlusMenu: View {
    enum Choice { case subtask, photo, camera, file, link, item }
    @CurrentSession private var session
    let taskID: String
    let swatch: Swatch
    let inCard: Bool
    let pick: (Choice) -> Void

    var body: some View {
        let _ = session.version
        let canLink = (try? session.store.hasLinkCandidates(for: taskID)) ?? false
        Menu {
            Button { pick(.subtask) } label: { Label("Subtask", icon: "checklist") }
            Button { pick(.photo) } label: { Label("Photo", icon: "photo") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { pick(.camera) } label: { Label("Camera", icon: "camera") }
            }
            Button { pick(.file) } label: { Label("File", icon: "doc") }
            Button { pick(.link) } label: { Label("Add Link", icon: "link") }
            if canLink {
                Button { pick(.item) } label: { Label("Link an Item", icon: "link") }
            }
        } label: {
            // In an iPad's card, a button of its own beside the field, as on the Mac.
            if inCard {
                DetailControl(symbol: "plus", swatch: swatch)
            } else {
                WxImage("plus")
                    .foregroundStyle(swatch.buttons)
                    .frame(width: D.navPlus, height: D.navPlus)
                    .background(Circle().fill(swatch.fillArea))
                    .touchArea(width: D.navPlus, height: D.navPlus)
            }
        }
        .measured("control-plus", global: true)
        .accessibilityLabel("Add to this to-do")
    }
}
