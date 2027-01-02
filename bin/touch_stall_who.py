# For lldb (bin/touch-stall uses it): "who" says who asks SwiftUI for another frame, for up to 16
# seconds. Each line has how often, the last timed view or animation worked out (its type's name has
# our views in it), and the calls that asked. Calm, there are next to none.
import lldb, collections, time, threading
OPTIONS = lldb.SBExpressionOptions(); OPTIONS.SetLanguage(lldb.eLanguageTypeObjC_plus_plus); OPTIONS.SetTimeoutInMicroSeconds(1000000); OPTIONS.SetIgnoreBreakpoints(True); OPTIONS.SetTryAllThreads(False)
def type_name(frame, process, address):
    if address < 0x100000000 or address % 8: return None
    error = lldb.SBError(); kind = process.ReadUnsignedFromMemory(address, 8, error)
    if error.Fail() or not (0x200 <= kind <= 0x202): return None
    target = process.GetTarget()
    named = target.FindSymbols("swift_getTypeName", lldb.eSymbolTypeCode).GetContextAtIndex(0).GetSymbol().GetStartAddress().GetLoadAddress(target)
    v = frame.EvaluateExpression("((const char*(*)(void*, bool))%dUL)((void*)%dUL, true)" % (named, address), OPTIONS)
    if v.GetError().Fail(): return "? " + str(v.GetError()).replace("\n", " ")[:300]
    text = process.ReadCStringFromMemory(v.GetValueAsUnsigned(), 3000, error)
    return text
def who(debugger, command, result, internal):
    target = debugger.GetSelectedTarget(); process = target.GetProcess()
    debugger.SetAsync(False)
    ask = target.BreakpointCreateByRegex(r"NextUpdate\.(at|interval|maxVelocity)")
    values = target.BreakpointCreateByRegex(r"^SwiftUI(Core)?\.(TimelineView.*UpdateFilter|AnimatableAttribute)\.updateValue\(\)")
    result.AppendMessage("asks: %s" % sorted({ask.GetLocationAtIndex(i).GetAddress().GetSymbol().GetName()[:140] for i in range(ask.GetNumLocations())}))
    seen = collections.Counter(); last = ()
    stop = threading.Timer(18, process.SendAsyncInterrupt); stop.daemon = True; stop.start()
    end = time.time() + 16; hits = 0
    while time.time() < end and hits < 500:
        process.Continue()
        th = process.GetSelectedThread()
        if th.GetStopReason() != lldb.eStopReasonBreakpoint: break
        hits += 1; f = th.GetFrameAtIndex(0)
        if th.GetStopReasonDataAtIndex(0) == values.GetID():
            last = tuple(f.FindRegister(r).GetValueAsUnsigned() for r in ("x0", "x1", "x2"))
            seen[("value " + f.GetFunctionName()[:60], last, "")] += 1
        else:
            by = " < ".join((th.GetFrameAtIndex(i).GetFunctionName() or "?")[:130] for i in range(1, min(6, th.GetNumFrames())))
            seen[("asks " + f.GetFunctionName()[:80] + ", last value", last, " | by " + by)] += 1
    stop.cancel(); target.DeleteAllBreakpoints()
    result.AppendMessage("%d hits" % hits)
    # The types' names only now: the debugger's first look-up takes many seconds.
    frame = process.GetSelectedThread().GetFrameAtIndex(0); names = {(): "none"}
    for (what, at, by), c in seen.most_common(20):
        if at not in names: names[at] = next((n for n in (type_name(frame, process, a) for a in at) if n), "?")
        result.AppendMessage("%d x %s | %s%s" % (c, what, names[at][:1500], by))
def __lldb_init_module(d, _): d.HandleCommand("command script add -f %s.who who" % __name__)
