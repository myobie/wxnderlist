import Foundation
import Testing
@testable import WxCore

struct FloatingChatTests {
    typealias F = FloatingChat

    @Test func howWideTheButtonIs() {
        // The design's: the Mac's 44 and 16 a face, the iPhone's 46 and 20.
        #expect((1...3).map { F.buttonWidth(faces: $0, count: nil, F.mac) } == [60, 76, 92])
        #expect((1...3).map { F.buttonWidth(faces: $0, count: nil, F.phone) } == [66, 86, 106])
        // A short count takes the icon's place; a long one needs more.
        #expect(F.buttonWidth(faces: 2, count: 7, F.mac) == 76)
        #expect(F.buttonWidth(faces: 2, count: 22, F.mac) == 86)
    }

    @Test func theCount() {
        #expect([0, 1, 99, 100].map(F.count) == [nil, "1", "99", "99+"])
        #expect([0, 1, 2, 250].map(F.previewCount) == [nil, nil, "2", "99+"])
    }

    @Test func theMacsNewMessageFitsItsWordsAndTheHeader() {
        #expect(F.macPreviewWidth(words: 100, count: 0, room: 500) == 147)
        #expect(F.macPreviewWidth(words: 900, count: 24, room: 500) == 328)
        #expect(F.macPreviewWidth(words: 900, count: 24, room: 200) == 200)
        #expect(F.macPreviewWidth(words: 20, count: 0, room: 100) == nil, "never over the title")
    }

    @Test func whereTheMacsCardIs() {
        func card(_ width: Double, height: Double = 800, title: Double = 200, content: Double = 2000, bare: Bool = false, set: Double? = nil) -> F.Box {
            F.macCard(width: width, height: height, side: 16, button: (width - 58, 24), title: title, tall: F.macTall(content: content, bare: bare, set: set))
        }
        // Where the button was, beside the title.
        #expect(card(700) == F.Box(x: 266, y: 24, width: 376, height: 600, top: 22, bottom: 22))
        // No taller than its messages, nor the window.
        #expect(card(700, content: 500).height == 500)
        #expect(card(700, content: 120).height == 440 && card(700, content: 225, bare: true).height == 225)
        #expect(card(700, height: 400).maxY == 384)
        // A narrow list: under the title, as wide as it allows.
        let narrow = card(360)
        #expect(narrow.x == 16 && narrow.maxX == 344 && narrow.y == 68)
    }

    @Test func theMacsCardIsAsTallAsYouDragIt() {
        func height(_ content: Double = 300, window: Double = 800, bare: Bool = false, set: Double?) -> Double {
            F.macCard(width: 700, height: window, side: 16, button: (642, 24), title: 200, tall: F.macTall(content: content, bare: bare, set: set)).height
        }
        #expect(height(set: 300) == 300 && height(2000, set: 300) == 300 && height(set: 700) == 700, "taller or smaller than its messages")
        #expect(height(set: nil) == 440, "let go of: as its messages")
        #expect(height(window: 400, set: 700) == 360 && height(window: 800, set: 700) == 700, "a small window doesn't change what's kept")
        #expect(height(150, bare: true, set: 700) == 150, "nobody has written")
        // What a drag keeps: whole points, at least 240, at most what there's room for.
        #expect(F.macSet(320.4, most: 760) == 320 && F.macSet(100, most: 760) == 240 && F.macSet(900, most: 760) == 760)
        #expect(F.macSet(100, most: 200) == 240 && height(window: 240, set: 240) == 200)
    }

    @Test func whenItsPulledOut() {
        #expect(F.pull(x: 2, y: -2) == .still && F.pull(x: 0, y: 4) == .held && F.pull(x: -25, y: 25) == .held && F.pull(x: 36, y: 0) == .out)
        #expect(F.pull(x: 1, y: 0, caught: true) == .held)
        // The card, where it is; a small one grows to the right and down.
        #expect(F.window(pulled: CGRect(x: 10, y: 100, width: 376, height: 440)) == CGRect(x: 10, y: 100, width: 376, height: 440))
        #expect(F.window(pulled: CGRect(x: 10, y: 400, width: 300, height: 150)) == CGRect(x: 10, y: 230, width: 320, height: 320))
        // Not under the menu bar.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 870), frame = CGRect(x: 500, y: 300, width: 376, height: 500)
        #expect(F.window(frame, movedBy: -900, -400, screen: screen).origin == CGPoint(x: -400, y: -100))
        #expect(F.window(frame, movedBy: 5, 200, screen: screen).origin == CGPoint(x: 505, y: 370))
    }

    @Test func whereItsWindowOpens() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1000), second = CGRect(x: 1800, y: 0, width: 1200, height: 900)
        func at(_ lists: CGRect?, kept: CGRect? = nil, screens: [CGRect]? = nil, taken: [CGRect] = []) -> CGRect { F.window(kept: kept, lists: lists, screens: screens ?? [screen], taken: taken) }
        // Beside the lists, a little lower; on their left where only that has room; else over their right side.
        #expect(at(CGRect(x: 100, y: 100, width: 1100, height: 800)) == CGRect(x: 1212, y: 208, width: 376, height: 620))
        #expect(at(CGRect(x: 600, y: 100, width: 1100, height: 800)).minX == 212)
        #expect(at(CGRect(x: 0, y: 0, width: 1800, height: 1000)) == CGRect(x: 1416, y: 308, width: 376, height: 620))
        // On the lists' screen, and never past it.
        #expect(at(CGRect(x: 1900, y: 100, width: 700, height: 700), screens: [screen, second]).minX == 2612)
        let small = at(CGRect(x: 0, y: 0, width: 900, height: 500), screens: [CGRect(x: 0, y: 0, width: 1400, height: 500)])
        #expect(small.minY >= 0 && small.maxY <= 500 && small.height == 484)
        // Where you left it, unless that screen is gone. Two don't cover each other.
        let left = CGRect(x: 2500, y: 200, width: 400, height: 500), lists = CGRect(x: 100, y: 100, width: 1100, height: 800)
        #expect(at(lists, kept: left, screens: [screen, second]) == left && at(lists, kept: left).minX == 1212)
        #expect(at(lists, kept: left, screens: [screen, second], taken: [left]) == left.offsetBy(dx: 28, dy: -28))
    }

    @Test func whereTheIPhonesCardIs() {
        func card(content: Double = 2000, keyboard: Double = 0, bare: Bool = false, writing: Bool = false, height: Double = 874) -> F.Box {
            F.phoneCard(width: 402, height: height, keyboard: keyboard, top: 110, content: content, box: 60, bare: bare, writing: writing)
        }
        #expect(card() == F.Box(x: 8, y: 110, width: 386, height: 455, top: 26, bottom: 33))
        #expect(card(content: 250).height == 354 && card(content: 10).height == 300)
        #expect(card(height: 667).height == 374)
        // Writing: down to 8 above the keyboard; an empty one only as tall as it needs.
        #expect(card(content: 250, keyboard: 336, writing: true).maxY == 874 - 336 - 8)
        #expect(card(content: 150, keyboard: 336, bare: true, writing: true).height == 254)
    }

    /// Pulled down by its handle it reaches the bar at the bottom; with the keyboard up it's as tall as ever.
    @Test func theIPhonesCardPulledTall() {
        func card(_ tall: Double, keyboard: Double = 0, bare: Bool = false) -> Double {
            F.phoneCard(width: 402, height: 874, keyboard: keyboard, top: 110, content: 2000, box: 0, bare: bare, writing: keyboard > 0, tall: tall).height
        }
        #expect(card(0) == 455 && card(1) == 674 && card(0.5) == (455 + 674) / 2)
        #expect(card(1, keyboard: 336) == card(0, keyboard: 336) && card(1, bare: true) == card(0, bare: true))
        func shows(_ content: Double, tall: Bool = false, bare: Bool = false, keyboard: Bool = false, compact: Bool = false, height: Double = 874) -> Bool {
            F.phoneHandle(height: height, top: 110, content: content, tall: tall, bare: bare, keyboard: keyboard, compact: compact)
        }
        #expect(shows(412) && !shows(411), "more messages than fit")
        #expect(shows(200, tall: true), "to get back")
        #expect(!shows(2000, bare: true) && !shows(2000, keyboard: true) && !shows(2000, compact: true) && !shows(2000, height: 480))
    }

    @Test func whereTheHandleLetsGo() {
        func at(_ moved: Double, _ tall: Bool) -> (Double, Double) { let p = F.pulled(moved: moved, wasTall: tall, span: 200, reach: 360); return (p.tall, p.open) }
        #expect(at(0, false) == (0, 1) && at(50, false) == (0.25, 1) && at(200, false) == (1, 1) && at(-50, true) == (0.75, 1))
        #expect(at(300, false).0 > 1 && at(900, false).0 < 1.07, "it gives a little")
        #expect(at(-180, false) == (0, 0.5) && at(-380, true) == (0, 0.5), "on up, it closes")
        func size(_ moved: Double, _ speed: Double = 0, _ tall: Bool = false) -> F.PhoneSize { F.size(moved: moved, speed: speed, wasTall: tall, span: 200, reach: 360) }
        #expect(size(90) == .normal && size(110) == .tall && size(30, 600) == .tall && size(150, -600) == .normal)
        #expect(size(-60) == .normal && size(-120) == .closed && size(-20, -600) == .closed, "as the header")
        #expect(size(-90, 0, true) == .tall && size(-110, 0, true) == .normal && size(-30, -900, true) == .normal)
        #expect(size(-250, 0, true) == .normal && size(-320, 0, true) == .closed && size(-60, -3000, true) == .closed, "only a long or a fast one")
    }

    /// What lies over the messages has its own colour where there are none. Over your own message it stays readable, and
    /// stands out from what's beside it more than half as much as a bubble does from the card. In every theme.
    @Test func whatLiesOverTheMessagesIsReadable() {
        typealias C = ColorSet.Colors
        func apart(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot() }
        for theme in Theme.all {
            for c in [theme.light.floating.colors, theme.dark.floating.colors] {
                let card = C.parts(c.bgRaised), own = C.parts(c.fillOver, over: card), name = "\(theme.id) \(c.dark)"
                #expect(zip(C.parts(c.surface(c.fillOver), over: card), own).allSatisfy { abs($0 - $1) < 1.5 }, "\(name)")
                let beside = zip(C.parts(c.myBubble, over: card), card).map { $0 * (1 - C.veil[4]) + $1 * C.veil[4] }
                #expect(apart(C.parts(c.surface(c.fillOver), over: c.behind), beside) >= 0.6 * apart(C.parts(c.fillArea, over: card), card), "\(name)")
                for ground in [card, c.behind] {
                    for (ink, fill) in [(c.detailActions, c.fillOver), (c.fgSecondary, c.fillOver), (c.pills, c.fillBase), (c.fgPrimary, c.fillBase)] {
                        #expect(ColorSystem.M.contrast(c.ink(ink, on: fill, least: 4.5), C.hex(C.parts(c.surface(fill), over: ground))) >= 4.5, "\(name) \(ink) on \(fill)")
                    }
                }
            }
        }
    }

    @Test func itEndsAsEachOfTheThree() {
        let button = F.Box(x: 300, y: 65, width: 86, height: 36, top: 18, bottom: 18)
        let message = F.phonePreview(width: 402, top: 110)
        let card = F.Box(x: 8, y: 110, width: 386, height: 455, top: 26, bottom: 33)
        #expect(F.shape(button: button, preview: message, card: card, open: 0, preview: 0) == button)
        #expect(F.shape(button: button, preview: message, card: card, open: 0, preview: 1) == message)
        #expect(F.shape(button: button, preview: message, card: card, open: 1, preview: 0) == card)
        // Past either end, still a shape.
        for open in stride(from: -0.1, through: 1.1, by: 0.05) {
            let s = F.shape(button: button, preview: message, card: card, open: open, preview: 0)
            #expect(s.width > 0 && s.height > 0 && s.top * 2 <= s.height && s.bottom * 2 <= s.height)
        }
    }

    @Test func theFacesTravel() {
        for s in [F.mac, F.phone] {
            #expect(F.face(1, writes: false, open: 0, preview: 0, s) == F.Face(x: s.inset + s.face - s.overlap, y: (s.button - s.face) / 2, size: s.face, opacity: 1))
            #expect(F.face(1, writes: false, open: 1, preview: 0, s) == F.Face(x: 12 + s.headerFace - 3, y: 12, size: s.headerFace, opacity: 1))
            // A new message has only its writer's.
            #expect(F.face(0, writes: false, open: 0, preview: 1, s).opacity == 0)
            #expect(F.face(2, writes: true, open: 0, preview: 1, s) == F.Face(x: s.previewInset, y: (s.preview - s.previewFace) / 2, size: s.previewFace, opacity: 1))
            #expect(F.face(0, writes: true, extra: true, open: 0, preview: 0, s).opacity == 0)
        }
    }

    @Test func whatShowsAtEachEnd() {
        let closed = F.parts(open: 0, preview: 0, previewFloats: true), said = F.parts(open: 0, preview: 1, previewFloats: true), open = F.parts(open: 1, preview: 0, previewFloats: true)
        #expect(closed == F.Parts(icon: 1, words: 0, chat: 0, controls: 0, lift: 0, chatY: -8))
        #expect(said.icon == 0 && said.words == 1 && said.chat == 0 && said.lift == 1)
        #expect(open == F.Parts(icon: 0, words: 0, chat: 1, controls: 1, lift: 1, chatY: 0))
        #expect(F.parts(open: 0, preview: 1, previewFloats: false).lift == 0, "the Mac's is flat")
        #expect(F.parts(open: 0.5, preview: 0, previewFloats: false).chat == 1 && F.parts(open: 0.25, preview: 0, previewFloats: false).icon == 0, "you can read it half way")
    }

    @Test func aSpringArrivesAndCanBeTurnedRound() {
        /// Until it's 95 % there, until it rests, and how far it went.
        func run(_ pace: F.Pace) -> (most: Double, rest: Double, far: Double) {
            var spring = F.Spring(0, pace), took = 0.0, most = 0.0, far = 0.0
            spring.target = 1
            while !spring.rests, took < 3 {
                spring.move(1.0 / 120)
                took += 1.0 / 120
                if most == 0, spring.value >= 0.95 { most = took }
                far = max(far, spring.value)
            }
            return (most, took, far)
        }
        for paces in [F.macPaces, F.phonePaces] {
            let opens = run(paces.opens), closes = run(paces.closes)
            #expect(opens.most < 0.2 && opens.rest < 0.5 && opens.far < 1.005, "\(opens)")
            #expect(closes.most < 0.21 && closes.rest < 0.5 && closes.far <= 1.0001, "\(closes)")
        }
        var spring = F.Spring(0, F.macPaces.opens)
        spring.target = 1
        for _ in 0..<8 { spring.move(1.0 / 120) }
        let (value, speed) = (spring.value, spring.speed)
        spring.target = 0
        spring.pace = F.macPaces.closes
        #expect(spring.speed == speed, "it keeps its speed")
        spring.move(1.0 / 120)
        #expect(value > 0.1 && value < 0.9 && speed > 0 && abs(spring.value - value) < 0.1, "from where it is, no jump")
        for _ in 0..<400 { spring.move(1.0 / 120) }
        #expect(spring.value == 0 && spring.rests)
    }

    @Test func aHardFlickDoesntGoPastTheEnd() {
        for (pace, end) in [(F.phonePaces.opens, 1.0), (F.phonePaces.closes, 0)] {
            for from in [0.1, 0.4, 0.8, 0.95] {
                var spring = F.Spring(from, pace), far = 0.0
                spring.target = end
                spring.speed = end == 1 ? 30 : -30
                spring.hold(within: 8)
                for _ in 0..<200 { spring.move(1.0 / 120); far = max(far, end == 1 ? spring.value - 1 : -spring.value) }
                #expect(far < 0.01 && spring.value == end, "\(from) to \(end): \(far)")
            }
        }
    }

    @Test func theFingerDecides() {
        let reach = F.reach(card: 455)
        #expect(F.dragged(from: 1, moved: -reach / 2, reach: reach) == 0.5)
        #expect(F.dragged(from: 1, moved: -1000, reach: reach) == 0)
        let pulled = F.dragged(from: 1, moved: 300, reach: reach)
        #expect(pulled > 1 && pulled < 1.02)
        #expect(F.opens(at: 0.8, speed: 0, wasOpen: true) && !F.opens(at: 0.6, speed: 0, wasOpen: true) && !F.opens(at: 0.95, speed: -500, wasOpen: true))
        #expect(F.opens(at: 0.4, speed: 0, wasOpen: false) && !F.opens(at: 0.2, speed: 0, wasOpen: false) && F.opens(at: 0.1, speed: 500, wasOpen: false))
        #expect(F.folds(moved: -30, speed: 0) && F.folds(moved: -5, speed: -300) && !F.folds(moved: -5, speed: 0) && !F.folds(moved: 40, speed: 0))
    }

    @Test func theChatIsNoScreenOfItsOwn() {
        let isChat = { (s: String) in s == "chat" }
        #expect(F.stack(["list", "chat", "task"], isChat: isChat) == ["list", "task"])
        // A to-do over the chat, and back.
        #expect(F.went(to: ["list", "task"], from: ["list", "chat"], isChat: isChat) == ["list", "chat", "task"])
        #expect(F.went(to: ["list"], from: ["list", "chat", "task"], isChat: isChat) == ["list", "chat"])
        // Out of the list, or into another: it's gone.
        #expect(F.went(to: [], from: ["list", "chat"], isChat: isChat) == [])
        #expect(F.went(to: ["other"], from: ["list", "chat"], isChat: isChat) == ["other"])
        #expect(F.went(to: ["list", "task"], from: ["list"], isChat: isChat) == ["list", "task"])
    }

    @Test func aFloatingCardIsAStepLighterInTheDark() {
        for theme in Theme.all {
            let light = theme.set(dark: false), dark = theme.set(dark: true)
            #expect(light.floating == light)
            let step = ColorSystem.M.oklch(dark.floating.colors.bgRaised).lightness - ColorSystem.M.oklch(dark.colors.bgRaised).lightness
            #expect(abs(step - 0.03) < 0.006, "\(theme.name): \(step)")
            let c = dark.floating.colors
            #expect(ColorSystem.M.contrast(c.fgPrimary, c.bgRaised) >= 4.5 && ColorSystem.M.contrast(c.fgPrimary, c.myBubble) >= 4,
                    "\(theme.name): \(ColorSystem.M.contrast(c.fgPrimary, c.bgRaised)), \(ColorSystem.M.contrast(c.fgPrimary, c.myBubble)); rows \(ColorSystem.M.contrast(dark.colors.fgPrimary, dark.colors.myBubble))")
        }
    }

    @Test func whenTheSystemShowsNotifications() {
        #expect(PushSetting.shows(permission: .allowed, serverOn: true, wanted: true, registered: true))
        #expect(!PushSetting.shows(permission: .allowed, serverOn: true, wanted: false, registered: true))
        #expect(!PushSetting.shows(permission: .denied, serverOn: true, wanted: true, registered: true))
        // Provisional ones go to Notification Center only, without a banner.
        #expect(!PushSetting.shows(permission: .quiet, serverOn: true, wanted: true, registered: true))
        #expect(!PushSetting.shows(permission: .allowed, serverOn: false, wanted: true, registered: false))
    }
}
