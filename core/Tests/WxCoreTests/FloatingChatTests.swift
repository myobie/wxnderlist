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
        func card(_ width: Double, height: Double = 800, title: Double = 200, content: Double = 2000, bare: Bool = false) -> F.Box {
            F.macCard(width: width, height: height, side: 16, button: (width - 58, 24), title: title, content: content, box: 57, bare: bare)
        }
        // Where the button was, beside the title.
        #expect(card(700) == F.Box(x: 266, y: 24, width: 376, height: 496, top: 22, bottom: 22))
        // No taller than its messages, nor the window.
        #expect(card(700, content: 250).height == 48 + 250 + 57)
        #expect(card(700, content: 20).height == 260 && card(700, content: 120, bare: true).height == 225)
        #expect(card(700, height: 400).maxY == 384)
        // A narrow list: under the title, as wide as it allows.
        let narrow = card(360)
        #expect(narrow.x == 16 && narrow.maxX == 344 && narrow.y == 68)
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
    }

    @Test func aSpringArrivesAndCanBeTurnedRound() {
        var spring = F.Spring(0)
        spring.target = 1
        var took = 0.0
        while !spring.rests, took < 3 { spring.move(1.0 / 120); took += 1.0 / 120 }
        #expect(spring.value == 1 && took > 0.3 && took < 1)
        spring = F.Spring(0)
        spring.target = 1
        for _ in 0..<12 { spring.move(1.0 / 120) }
        let (value, speed) = (spring.value, spring.speed)
        spring.target = 0
        spring.move(1.0 / 120)
        #expect(value > 0.1 && value < 0.9 && speed > 0 && abs(spring.value - value) < 0.1, "from where it is, no jump")
        for _ in 0..<400 { spring.move(1.0 / 120) }
        #expect(spring.value == 0 && spring.rests)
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
