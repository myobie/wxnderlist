import Foundation
import Testing
@testable import WxCore

/// The floating chat as Android draws it: from its state, a finger and the time. (Its sizes and places: FloatingChatCasesTests.)
struct FloatingChatMotionTests {
    typealias F = FloatingChat
    typealias M = FloatingChat.Motion

    let room = M.Room(width: 411, height: 914, top: 110, button: F.Box(x: 280, y: 40, width: 90, height: 36, top: 18, bottom: 18))

    func run(_ m: inout M, seconds: Double = 2) { for _ in 0..<Int(seconds * 60) where !m.rests { m.move(1.0 / 60) } }

    func opened(messages: Double = 900) -> M {
        var m = M()
        m.measured(messages: messages, box: 60)
        m.go(.init(open: true))
        run(&m)
        return m
    }

    @Test func itGrowsOutOfItsButtonAndBack() {
        var m = M()
        #expect(!m.active && m.rests)
        #expect(m.frame(room, faces: 2).box == room.button)
        m = opened()
        let card = F.phoneCard(width: 411, height: 914, keyboard: 0, top: 110, content: 960, box: 0, bare: false, writing: false)
        #expect(m.rests && m.active && m.frame(room, faces: 2).box == card)
        m.go(.init())
        m.move(1.0 / 60)
        let between = m.frame(room, faces: 2).box
        #expect(between.width < card.width && between.width > room.button.width)
        run(&m)
        #expect(m.rests && !m.active && m.frame(room, faces: 2).box == room.button)
    }

    /// Held on its way, it stays under the finger; let go, it goes on from there.
    @Test func aFingerCatchesItHalfway() {
        var m = M()
        m.go(.init(open: true))
        for _ in 0..<5 { m.move(1.0 / 60) }
        let at = m.open.value
        #expect(at > 0.1 && at < 0.95)
        m.hold(reach: F.pull)
        for _ in 0..<30 { m.move(1.0 / 60) }
        #expect(m.open.value == at && !m.rests)
        m.drag(-20, room)
        #expect(m.open.value < at)
        // (Told where to go meanwhile, it waits for the finger.)
        m.go(.init())
        #expect(m.open.value > 0 && m.isHeld)
        m.go(.init(open: true))
        #expect(m.letGo(200, speed: 900, room) == .open || m.open.value < 0.7)
        run(&m)
        #expect(m.open.value == 1)
    }

    @Test func pulledFromTheButtonOrPushedByTheHeader() {
        var m = M()
        m.hold(reach: F.pull)
        m.drag(30, room)
        #expect(m.active)
        #expect(m.letGo(30, speed: 0, room) == .closed)
        run(&m)
        #expect(!m.active)
        m.hold(reach: F.pull)
        m.drag(140, room)
        #expect(m.letGo(140, speed: 0, room) == .open)
        m = opened()
        m.hold(reach: F.reach(card: 455))
        m.drag(-200, room)
        #expect(m.letGo(-200, speed: 0, room) == .closed)
    }

    @Test func theHandleHasTwoHeightsAndCloses() {
        var m = opened()
        #expect(m.frame(room, faces: 2).handle != nil)
        m.holdHandle(room)
        m.drag(300, room)
        #expect(m.letGo(300, speed: 0, room) == .tall(true))
        m.go(.init(open: true, tall: true))
        run(&m)
        #expect(m.frame(room, faces: 2).box.height == F.phoneTall(height: 914, top: 110))
        m.holdHandle(room)
        m.drag(-300, room)
        #expect(m.letGo(-300, speed: 0, room) == .tall(false))
        m.go(.init(open: true))
        run(&m)
        m.holdHandle(room)
        m.drag(-250, room)
        #expect(m.letGo(-250, speed: 0, room) == .closed)
        // With few messages there's nothing to pull.
        #expect(opened(messages: 100).frame(room, faces: 2).handle == nil)
    }

    @Test func theKeyboardTakesItsRoom() {
        let m = opened()
        var writing = room
        (writing.keyboardFull, writing.keyboard) = (330, 330)
        let up = m.frame(writing, faces: 2)
        #expect(up.box.maxY == 914 - 330 - F.phoneSide && up.handle == nil)
        writing.keyboard = 165
        let half = m.frame(writing, faces: 2).box.height
        #expect(abs(half - (up.box.height + m.frame(room, faces: 2).box.height) / 2) < 0.01)
    }

    @Test func aNewMessageOpensOrFoldsAway() {
        var m = M()
        m.go(.init(preview: true))
        run(&m)
        let f = m.frame(room, faces: 2, writer: 1)
        #expect(f.box == F.phonePreview(width: 411, top: 110) && f.faces[1].opacity == 1 && f.faces[0].opacity == 0)
        #expect(m.frame(room, faces: 2, extra: true).faces.count == 3)
        m.hold(reach: F.pull)
        m.drag(-25, room)
        #expect(m.letGo(-25, speed: 0, room) == .folded)
        m.hold(reach: F.pull)
        m.drag(150, room)
        #expect(m.letGo(150, speed: 0, room) == .open)
    }

    @Test func smallWhileAToDoIsAdded() {
        var m = opened()
        m.go(.init(open: true, compact: true))
        run(&m)
        let f = m.frame(room, faces: 2)
        #expect(f.box.height == F.compactHeight && f.parts.chat == 0 && f.small == 1 && f.handle == nil)
    }

    /// A few more words in it: an open one moves to its new height, a closed one is there at once.
    @Test func itGrowsWithItsMessages() {
        var m = opened(messages: 250)
        let before = m.frame(room, faces: 2).box.height
        m.measured(messages: 300, box: 60)
        #expect(m.frame(room, faces: 2).box.height == before && !m.rests)
        run(&m)
        #expect(m.frame(room, faces: 2).box.height == before + 50)
    }

    @Test func aWideOneIsAsTallAsYouDragIt() {
        var m = M()
        m.wide = true
        m.measured(messages: 900, box: 60)
        m.go(.init(open: true))
        run(&m)
        #expect(m.frame(room, faces: 2).box.width == 379 && m.frame(room, faces: 2).box.height == 600)
        m.holdHandle(room)
        m.drag(-200, room)
        #expect(m.frame(room, faces: 2).box.height == 400)
        #expect(m.letGo(-200, speed: 0, room) == .height(400) && m.set == 400)
        run(&m)
        #expect(m.frame(room, faces: 2).box.height == 400)
    }

    @Test func backShowsItClosing() {
        var m = opened()
        m.hold(reach: F.pull)
        m.back(0.5)
        #expect(m.open.value == 0.85)
        // Not gone back after all.
        #expect(m.letGo(0, speed: 0, room) == .open)
        run(&m)
        #expect(m.open.value == 1)
    }

    @Test func stillDevicesJump() {
        var m = M()
        m.go(.init(open: true), still: true)
        #expect(m.rests && m.open.value == 1)
    }
}
