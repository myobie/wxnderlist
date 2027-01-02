#if DEBUG
import UIKit

/// Keeps XCUITest's count of animations right, and notes what puts it off for bin/touch-stall.
/// XCUITest waits before each step until as many UIKit animations have stopped as have started (a
/// "stopped" too many is dropped: its count never goes below 0). UIKit can say that one started twice,
/// and now and then says only once that it stopped: the count stays above 0, and every step waits a
/// minute though nothing moves. This counts the same calls (UIViewAnimationState's animationDidStart
/// and animationDidStop) the same way, and when nothing has moved for two seconds and the count isn't
/// 0, it says the missing "stopped" itself. Only in a touch test's launch (WX_ACTIONS, with animations).
@objc(WxAnimationsLeft) @MainActor final class AnimationsLeft: NSObject {
    private struct Added { var place = "not seen added"; var calls: [NSNumber] = [] }
    private struct Entry { let key: String; let what: Added; let at: Date; let animation: CAAnimation; let speed: Float; var times = 1; var stopped: Date? }
    private static var starts = 0
    /// XCUITest's count: it waits until this is 0.
    private static var waitingFor = 0
    /// Paused at one end only: where its count went wrong.
    private static var changed: [(String, Added)] = []
    private static var left: [ObjectIdentifier: Entry] = [:]
    /// Said to have started a second time before it stopped.
    private static var again: [(String, Added)] = []
    /// UIKit also says so without an animation. XCUITest counts those too, and more stop than start.
    private static var noneStarted = 0, noneStopped = 0
    /// How many stops were said here, and when UIKit last said anything.
    private static var settledCount = 0
    private static var heard = Date()
    /// This file's own calls, for XCUITest's count only.
    private static var settling = false
    /// Stopped without having started: the count is off the other way.
    private static var extraStops: [(String, Added)] = []
    /// What was given to a layer, by its key and the animation state it reports to.
    private static var added: [String: Added] = [:]

    private static func key(_ animation: CAAnimation) -> String {
        "\((animation as? CAPropertyAnimation)?.keyPath ?? "group") \(animation.delegate.map { "\(ObjectIdentifier($0 as AnyObject))" } ?? "none")"
    }

    static func watch() {
        guard Automation.env["WX_ACTIONS"] != nil, !Automation.noAnimations, let state = NSClassFromString("UIViewAnimationState") else { return }
        typealias Start = @convention(c) (AnyObject, Selector, CAAnimation?) -> Void
        typealias Stop = @convention(c) (AnyObject, Selector, CAAnimation?, Bool) -> Void
        typealias Add = @convention(c) (CALayer, Selector, CAAnimation, NSString?) -> Void
        let start = NSSelectorFromString("animationDidStart:"), stop = NSSelectorFromString("animationDidStop:finished:"), add = #selector(CALayer.add(_:forKey:))
        guard let a = class_getInstanceMethod(state, start), let b = class_getInstanceMethod(state, stop), let c = class_getInstanceMethod(CALayer.self, add) else { return }
        let started = unsafeBitCast(method_getImplementation(a), to: Start.self)
        let stopped = unsafeBitCast(method_getImplementation(b), to: Stop.self)
        let adding = unsafeBitCast(method_getImplementation(c), to: Add.self)
        let onStart: @convention(block) (AnyObject, CAAnimation?) -> Void = { me, animation in
            MainActor.assumeIsolated {
                heard = Date()
                starts += 1
                guard let animation else { noneStarted += 1; waitingFor += 1; return }
                if let began = left[ObjectIdentifier(animation)] {
                    left[ObjectIdentifier(animation)]?.times += 1
                    again.append(("\(Date()) \(key(animation)) speed \(animation.speed), \(String(format: "%.2f", Date().timeIntervalSince(began.at))) s after the first", began.what))
                }
                if animation.speed != 0 { waitingFor += 1 }
                if left[ObjectIdentifier(animation)] == nil { left[ObjectIdentifier(animation)] = Entry(key: key(animation), what: added[key(animation)] ?? Added(), at: Date(), animation: animation, speed: animation.speed) }
            }
            started(me, start, animation)
        }
        let onStop: @convention(block) (AnyObject, CAAnimation?, Bool) -> Void = { me, animation, finished in
            MainActor.assumeIsolated {
                guard !settling else { waitingFor = max(0, waitingFor - 1); return }
                heard = Date()
                guard let animation else { noneStopped += 1; waitingFor = max(0, waitingFor - 1); return }
                if animation.speed != 0 { waitingFor = max(0, waitingFor - 1) }
                if let began = left[ObjectIdentifier(animation)] {
                    left[ObjectIdentifier(animation)]?.times -= 1
                    left[ObjectIdentifier(animation)]?.stopped = Date()
                    if began.times == 1 { left[ObjectIdentifier(animation)] = nil }
                    if (began.speed == 0) != (animation.speed == 0) {
                        changed.append(("\(Date()) \(key(animation)) speed \(began.speed) at its start, \(animation.speed) at its stop \(String(format: "%.2f", Date().timeIntervalSince(began.at))) s later, finished \(finished)", began.what))
                    }
                } else { extraStops.append(("\(key(animation)) finished \(finished)", added[key(animation)] ?? Added())) }
            }
            stopped(me, stop, animation, finished)
        }
        let onAdd: @convention(block) (CALayer, CAAnimation, NSString?) -> Void = { layer, animation, name in
            if Thread.isMainThread, let delegate = animation.delegate, type(of: delegate as AnyObject) == state {
                MainActor.assumeIsolated {
                    var chain: [String] = [], at: CALayer? = layer
                    while let l = at, chain.count < 7 { chain.append(l.delegate.map { String(describing: type(of: $0)).prefix(60).description } ?? "CALayer"); at = l.superlayer }
                    added[key(animation)] = Added(place: "\(layer.frame) lasts \(animation.duration) in \(chain.joined(separator: " < "))", calls: Array(Thread.callStackReturnAddresses.prefix(26)))
                }
            }
            adding(layer, add, animation, name)
        }
        lookNowAndThen()
        if Automation.env["WX_LOSE_STOPS"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { loseStops() } }
        method_setImplementation(a, imp_implementationWithBlock(onStart))
        method_setImplementation(b, imp_implementationWithBlock(onStop))
        method_setImplementation(c, imp_implementationWithBlock(onAdd))
    }

    /// Says to UIKit's class, as it's hooked now (by XCUITest too, whichever came first), that an animation started or stopped.
    private static func say(started: Bool, _ animation: CAAnimation) {
        guard let state = NSClassFromString("UIViewAnimationState") as? NSObject.Type else { return }
        let name = NSSelectorFromString(started ? "animationDidStart:" : "animationDidStop:finished:")
        guard let method = class_getInstanceMethod(state, name) else { return }
        let now = method_getImplementation(method)
        if started {
            unsafeBitCast(now, to: (@convention(c) (AnyObject, Selector, CAAnimation?) -> Void).self)(state.init(), name, animation)
        } else {
            unsafeBitCast(now, to: (@convention(c) (AnyObject, Selector, CAAnimation?, Bool) -> Void).self)(state.init(), name, animation, true)
        }
    }

    private static func settle() {
        guard waitingFor > 0, Date().timeIntervalSince(heard) > 2, left.values.allSatisfy({ $0.stopped != nil }) else { return }
        settling = true
        defer { settling = false }
        settledCount += waitingFor
        for _ in 0..<waitingFor { say(started: false, CABasicAnimation(keyPath: "opacity")) }
        left = [:]
    }

    /// What UIKit does now and then, for a test (TouchTests.testLostStopsHoldNothingUp). Several: the
    /// stops UIKit says too many of would make up for one.
    private static func loseStops() {
        for _ in 0..<40 {
            let animation = CABasicAnimation(keyPath: "opacity")
            say(started: true, animation)
            say(started: true, animation)
            say(started: false, animation)
        }
    }

    /// (Named only here: looking names up while the app runs would slow what's being tested.)
    private static func described(_ added: Added) -> String {
        added.place + " | by " + added.calls.dropFirst(3).map { address in
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let name = info.dli_sname else { return "?" }
            return String(String(cString: name).prefix(110))
        }.joined(separator: " < ")
    }

    /// Animations long over that never said so go in a file for this launch: a test may start the
    /// app again before bin/touch-stall looks, and a debugger slows the animations it looks at.
    private static let file = FileManager.default.temporaryDirectory.appendingPathComponent("animations-left-\(ProcessInfo.processInfo.processIdentifier).txt")
    private static var written = ""

    private static func lookNowAndThen() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            settle()
            let late = left.values.filter { Date().timeIntervalSince($0.at) > $0.animation.duration + 5 }
            let now = late.map { "\($0.at) \($0.key)" }.sorted().joined() + "\(extraStops.count) \(changed.count) \(settledCount)"
            if now != written, !late.isEmpty || !extraStops.isEmpty || !changed.isEmpty || settledCount > 0 {
                written = now
                try? "\(Date())\n\(report())\n".write(to: file, atomically: true, encoding: .utf8)
            }
            lookNowAndThen()
        }
    }

    @objc static func report() -> String {
        (["XCUITest waits for \(waitingFor). \(starts) started: \(left.count) never stopped, \(extraStops.count) stopped and never started, \(again.count) started twice, \(settledCount) stops said here; without an animation \(noneStarted) started and \(noneStopped) stopped"]
            + left.values.sorted { $0.at < $1.at }.map { "left \(String(format: "%.1f", Date().timeIntervalSince($0.at))) s ago: \($0.key): \(described($0.what))" }
            + changed.suffix(10).map { "changed \($0.0): \(described($0.1))" }
            + again.suffix(10).map { "again \($0.0): \(described($0.1))" }
            + extraStops.suffix(10).map { "extra \($0.0): \(described($0.1))" }).joined(separator: "\n")
    }
}
#endif
