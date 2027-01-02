import Foundation
import Testing
@testable import WxCore

/// What the shared cases don't say (FloatingChatCasesTests, fixtures/floating_chat.json): the Mac's window, the colours, and
/// what's true of every spring.
struct FloatingChatTests {
    typealias F = FloatingChat

    @Test func shareIsBesideTheNameOfAListNobodyElseIsOn() {
        #expect(F.offersShare(inbox: false, others: 0, invited: false))
        #expect(!F.offersShare(inbox: true, others: 0, invited: false))
        #expect(!F.offersShare(inbox: false, others: 1, invited: false))
        #expect(!F.offersShare(inbox: false, others: 0, invited: true))
    }

    @Test func theWindowItBecomes() {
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
