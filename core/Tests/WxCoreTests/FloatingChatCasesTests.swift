import Foundation
import Testing
@testable import WxCore

/// Where a floating chat is and how it moves, on the cases every client passes: fixtures/floating_chat.json.
struct FloatingChatCasesTests {
    typealias F = FloatingChat

    /// One case: its fields, and its words when something in it is wrong.
    struct Case: CustomStringConvertible {
        let fields: [String: JSONValue]
        var description: String { fields["name"]?.stringValue ?? String(decoding: (try? JSONEncoder().encode(JSONValue.object(fields))) ?? Data(), as: UTF8.self) }

        func has(_ key: String) -> Bool { fields[key] != nil }
        func string(_ key: String) throws -> String { try #require(fields[key]?.stringValue, "\(key) in \(self)") }
        func bool(_ key: String) throws -> Bool { try #require(fields[key]?.boolValue, "\(key) in \(self)") }
        func number(_ key: String) throws -> Double { try #require(fields[key].flatMap(FloatingChatCasesTests.number), "\(key) in \(self)") }
        func maybe(_ key: String) throws -> Double? { try #require(fields[key], "\(key) in \(self)") == .null ? nil : number(key) }
        func maybeString(_ key: String) throws -> String? { try #require(fields[key], "\(key) in \(self)") == .null ? nil : string(key) }
        func list(_ key: String) throws -> [JSONValue] { try #require(fields[key]?.arrayValue, "\(key) in \(self)") }
        func numbers(_ key: String) throws -> [Double] { try FloatingChatCasesTests.numbers(list(key)) }
        func cases(_ key: String) throws -> [Case] { try list(key).map { Case(fields: try #require($0.objectValue)) } }
        func group(_ key: String) throws -> Case { Case(fields: try #require(fields[key]?.objectValue, "\(key) in \(self)")) }

        func box(_ key: String) throws -> F.Box { try FloatingChatCasesTests.box(numbers(key)) }
        func sizes() throws -> F.Sizes { try string("layout") == "mac" ? F.mac : string("layout") == "pad" ? F.pad : F.phone }
    }

    static func number(_ value: JSONValue) -> Double? { if case .number(let n) = value { n } else { nil } }
    static func numbers(_ values: [JSONValue]) throws -> [Double] { try values.map { try #require(number($0)) } }
    static func box(_ n: [Double]) throws -> F.Box {
        try #require(n.count == 6)
        return F.Box(x: n[0], y: n[1], width: n[2], height: n[3], top: n[4], bottom: n[5])
    }

    let file: Case
    init() throws { file = Case(fields: try #require(try Fixtures.load("floating_chat.json", as: JSONValue.self).objectValue)) }

    func cases(_ group: String) throws -> [Case] {
        let cases = try file.group(group).cases("cases")
        try #require(!cases.isEmpty)
        return cases
    }

    /// The file's numbers are rounded.
    func same(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 0.00001 } }
    func list(_ b: F.Box) -> [Double] { [b.x, b.y, b.width, b.height, b.top, b.bottom] }

    func pace(_ name: String) throws -> F.Pace {
        let words = name.split(separator: " ")
        try #require(words.count == 2)
        let paces = words[0] == "mac" ? F.macPaces : F.phonePaces
        switch words[1] {
        case "opens": return paces.opens
        case "closes": return paces.closes
        case "preview": return paces.preview
        default:
            try #require(words[1] == "compact")
            return paces.compact
        }
    }

    /// Nothing in the file that no test here reads.
    @Test func everyGroupIsChecked() {
        #expect(Set(file.fields.keys) == ["comment", "constants", "look", "sizes", "count", "button_width", "mac_preview_width", "mac_card", "mac_tall", "mac_set", "pad_preview_width", "pad_card", "phone_card",
                                          "phone_handle", "phone_preview", "shape", "face", "parts", "step", "paces", "spring", "hold", "drag", "opens", "handle", "folds", "pull"])
    }

    @Test func theNumbers() throws {
        func check(_ group: Case, _ own: [String: Double]) throws {
            #expect(Set(group.fields.keys).subtracting(["why"]) == Set(own.keys))
            for (key, value) in own { #expect(try group.number(key) == value, "\(key)") }
        }
        try check(file.group("constants"), ["preview_for": F.previewFor, "most_faces": Double(F.mostFaces), "widest_preview": F.widestPreview, "least_preview": F.leastPreview,
                                            "mac_width": F.macWidth, "side": F.phoneSide, "compact_height": F.compactHeight, "least_set": F.leastSet, "pull": F.pull,
                                            "pull_starts": F.pullStarts, "pulls_out": F.pullsOut, "pad_width": F.padWidth, "pad_over_keyboard": F.padOverKeyboard,
                                            "widest_pad_preview": F.widestPadPreview, "after_words": F.afterWords, "control": F.control, "control_gap": F.controlGap,
                                            "least_reach": F.leastReach])
        for (name, s) in [("mac", F.mac), ("phone", F.phone), ("pad", F.pad)] {
            try check(file.group("sizes").group(name), [
                "button": s.button, "face": s.face, "overlap": s.overlap, "inset": s.inset, "before_icon": s.beforeIcon, "after_icon": s.afterIcon, "icon": s.icon,
                "count": s.count, "count_pad": s.countPad, "count_text": s.countText, "preview": s.preview, "preview_face": s.previewFace, "preview_inset": s.previewInset,
                "preview_count": s.previewCount, "header": s.header, "header_face": s.headerFace, "header_overlap": s.headerOverlap, "inside": s.inside,
                "top": s.top, "bottom": s.bottom, "least": s.least, "most": s.most,
            ])
        }
        for (name, own) in [("mac", F.macPaces), ("phone", F.phonePaces)] {
            let paces = try file.group("paces").group(name)
            #expect(paces.fields.count == 4)
            for (key, pace) in [("opens", own.opens), ("closes", own.closes), ("preview", own.preview), ("compact", own.compact)] {
                #expect(try paces.numbers(key) == [pace.response, pace.damping], "\(name) \(key)")
            }
        }
    }

    @Test func howItLooks() throws {
        typealias C = ColorSet.Colors
        let look = try file.group("look"), shadow = try look.group("shadow")
        #expect(try look.number("surface_alpha") == C.surfaceAlpha && look.number("surface_veil") == C.surfaceVeil)
        #expect(try look.numbers("veil") == C.veil && look.number("veil_soft") == C.veilSoft)
        let wide = FloatingShadow.wide, close = FloatingShadow.close
        #expect(try shadow.string("color") == FloatingShadow.color)
        #expect(try shadow.numbers("wide") == [wide.y, wide.blur, wide.spread] && shadow.numbers("close") == [close.y, close.blur, 0])
        for dark in [false, true] {
            let own = FloatingShadow.opacity(dark: dark)
            #expect(try shadow.numbers(dark ? "dark" : "light") == [own.wide, own.close])
        }
    }

    @Test func theButtonAndTheNewMessage() throws {
        for c in try cases("count") {
            let unread = Int(try c.number("unread"))
            #expect(try F.count(unread) == c.maybeString("button") && F.previewCount(unread) == c.maybeString("preview"), "\(c)")
        }
        for c in try cases("button_width") {
            let width = try F.buttonWidth(faces: Int(c.number("faces")), more: c.number("more"), count: c.maybe("count"), c.sizes())
            #expect(try same([width], [c.number("width")]), "\(c): \(width)")
        }
        for c in try cases("mac_preview_width") {
            #expect(try F.macPreviewWidth(words: c.number("words"), count: c.number("count"), room: c.number("room")) == c.maybe("width"), "\(c)")
        }
        for c in try cases("pad_preview_width") {
            #expect(try F.padPreviewWidth(words: c.number("words"), count: c.number("count"), room: c.number("room")) == c.maybe("width"), "\(c)")
        }
        for c in try cases("phone_preview") {
            #expect(try F.phonePreview(width: c.number("width"), top: c.number("top")) == c.box("box"), "\(c)")
        }
    }

    @Test func whereTheMacsCardIs() throws {
        for c in try cases("mac_card") {
            let button = try c.numbers("button")
            let box = try F.macCard(width: c.number("width"), height: c.number("height"), side: c.number("side"), button: (button[0], button[1]), title: c.number("title"), tall: c.number("tall"))
            #expect(try same(list(box), c.numbers("box")), "\(c): \(box)")
        }
        for c in try cases("mac_tall") {
            #expect(try F.macTall(content: c.number("content"), bare: c.bool("bare"), set: c.maybe("set")) == c.number("tall"), "\(c)")
        }
        for c in try cases("mac_set") {
            #expect(try F.macSet(c.number("height"), most: c.number("most")) == c.number("set"), "\(c)")
        }
    }

    @Test func whereTheIPadsCardIs() throws {
        for c in try cases("pad_card") {
            let button = try c.numbers("button")
            let box = try F.padCard(width: c.number("width"), height: c.number("height"), keyboard: c.number("keyboard"), side: c.number("side"), button: (button[0], button[1]),
                                    title: c.number("title"), under: c.number("under"), free: c.number("free"), tall: c.number("tall"))
            #expect(try same(list(box), c.numbers("box")), "\(c): \(box)")
        }
    }

    @Test func whereThePhonesCardIs() throws {
        for c in try cases("phone_card") {
            let box = try F.phoneCard(width: c.number("width"), height: c.number("height"), keyboard: c.number("keyboard"), top: c.number("top"), content: c.number("content"),
                                      box: c.number("box_height"), bare: c.bool("bare"), writing: c.bool("writing"), tall: c.number("tall"))
            #expect(try same(list(box), c.numbers("box")), "\(c): \(box)")
        }
        for c in try cases("phone_handle") {
            let height = try c.number("height"), top = try c.number("top")
            #expect(try F.phoneMost(height: height, top: top) == c.number("most") && F.phoneTall(height: height, top: top) == c.number("tallest"), "\(c)")
            let shows = try F.phoneHandle(height: height, top: top, content: c.number("content"), tall: c.bool("tall"), bare: c.bool("bare"), keyboard: c.bool("keyboard"), compact: c.bool("compact"))
            #expect(try shows == c.bool("shows"), "\(c)")
        }
    }

    @Test func whatIsBetweenThem() throws {
        /// [open, preview, what's expected there]
        func mixes(_ c: Case) throws -> [(open: Double, preview: Double, is: [Double])] {
            try c.list("mixes").map {
                let mix = try #require($0.arrayValue)
                try #require(mix.count == 3)
                return (try #require(Self.number(mix[0])), try #require(Self.number(mix[1])), try Self.numbers(try #require(mix[2].arrayValue)))
            }
        }
        for c in try cases("shape") {
            for mix in try mixes(c) {
                let box = try F.shape(button: c.box("button"), preview: c.box("preview"), card: c.box("card"), open: mix.open, preview: mix.preview)
                #expect(same(list(box), mix.is), "\(c) at \(mix.open), \(mix.preview): \(box)")
            }
        }
        for c in try cases("face") {
            for mix in try mixes(c) {
                let face = try F.face(Int(c.number("index")), writes: c.bool("writes"), extra: c.bool("extra"), open: mix.open, preview: mix.preview, c.sizes())
                #expect(same([face.x, face.y, face.size, face.opacity], mix.is), "\(c) at \(mix.open), \(mix.preview): \(face)")
            }
        }
        for c in try cases("parts") {
            let p = try F.parts(open: c.number("open"), preview: c.number("preview"), previewFloats: c.bool("preview_floats"))
            #expect(try same([p.icon, p.words, p.chat, p.controls, p.lift, p.chatY], c.numbers("parts")), "\(c): \(p)")
        }
        for c in try cases("step") {
            #expect(try same([F.step(c.number("from"), c.number("to"), c.number("at"))], [c.number("is")]), "\(c)")
        }
    }

    @Test func howItMoves() throws {
        for c in try cases("spring") {
            let turns = try c.cases("turns"), frames = try c.list("frames").map { try Self.numbers(try #require($0.arrayValue)) }
            let fps = try c.number("fps"), rests = Int(try c.number("rests"))
            var spring = F.Spring(try c.number("from"), try pace(turns[0].string("pace"))), seen = 0, rested: Int?
            if c.has("speed") { spring.speed = try c.number("speed") }
            for frame in 0...(rests + 2) {
                for turn in turns where Int(try turn.number("frame")) == frame {
                    spring.target = try turn.number("target")
                    spring.pace = try pace(turn.string("pace"))
                }
                if let wanted = frames.first(where: { Int($0[0]) == frame }) {
                    #expect(same([spring.value, spring.speed], Array(wanted.dropFirst())), "\(c), frame \(frame): \(spring.value), \(spring.speed)")
                    seen += 1
                }
                if spring.rests, rested == nil, Int(try turns[turns.count - 1].number("frame")) <= frame { rested = frame }
                spring.move(1 / fps)
            }
            #expect(seen == frames.count, "\(c)")
            #expect(abs(try #require(rested, "\(c) never rests") - rests) <= 1, "\(c)")
            #expect(try spring.value == turns[turns.count - 1].number("target"), "\(c)")
        }
        for c in try cases("hold") {
            var spring = F.Spring(try c.number("value"), try pace(c.string("pace")))
            spring.target = try c.number("target")
            spring.speed = try c.number("speed")
            spring.hold(within: try c.number("most"))
            #expect(try same([spring.speed], [c.number("held")]), "\(c): \(spring.speed)")
        }
    }

    @Test func theFingerDecides() throws {
        for c in try file.group("drag").cases("reach") { #expect(try F.reach(card: c.number("card")) == c.number("reach"), "\(c)") }
        for c in try cases("drag") {
            #expect(try same([F.dragged(from: c.number("from"), moved: c.number("moved"), reach: c.number("reach"))], [c.number("open")]), "\(c)")
        }
        for c in try cases("opens") {
            #expect(try F.opens(at: c.number("open"), speed: c.number("speed"), wasOpen: c.bool("was_open")) == c.bool("opens"), "\(c)")
        }
        let handle = try file.group("handle"), span = try handle.number("span"), reach = try handle.number("reach")
        for c in try cases("handle") {
            let moved = try c.number("moved"), wasTall = try c.bool("was_tall"), at = F.pulled(moved: moved, wasTall: wasTall, span: span, reach: reach)
            #expect(try same([at.tall, at.open], [c.number("tall"), c.number("open")]), "\(c): \(at)")
            #expect(try "\(F.size(moved: moved, speed: c.number("speed"), wasTall: wasTall, span: span, reach: reach))" == c.string("size"), "\(c)")
        }
        for c in try cases("folds") { #expect(try F.folds(moved: c.number("moved"), speed: c.number("speed")) == c.bool("folds"), "\(c)") }
        for c in try cases("pull") { #expect(try "\(F.pull(x: c.number("x"), y: c.number("y"), caught: c.bool("caught")))" == c.string("is"), "\(c)") }
    }
}
