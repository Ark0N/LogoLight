// plugwake: can the logo light when the charger is connected while the Mac sleeps behind its lid?
//
// Issue #11, second report (2026-12-20): with Lit with Lid Closed on, a charger connected to a Mac
// that already sleeps behind its closed lid lit the logo "for a fraction of a second", and then it
// stayed dark. A plug-in wakes the Mac only into a dark wake (`pmset -g log`: "DarkWake from Deep
// Idle ... USB-C_plug"), and LogoLight 1.4.1 then holds it there.
//
// This waits for the lid to be closed on battery (the Mac sleeps) and for the charger to be
// connected, holds the Mac as LogoLight 1.4.1 does (its two assertions and lid sleep off), and then
// tries, a few seconds apart, reading the LEDs from the I/O Registry and the Mac's wake state:
//   A  held as 1.4.1 holds it            B  + the lid override (ClamshellUpdate = false)
//   C  + Blank -> Unblank                F  + user activity declared (a full wake, if it works)
//   G  the lid override and Blank -> Unblank again, as LogoLight does after a wake
//   H  + DisplayPowerStateEvent = 2 (DidWake), only if the logo is still dark
//   I  left alone for 15 s               J  a slow fade out and in
// Every line is written to the log at once with the time since the start, so a sleep shows as a gap.
//
//   ./plugwake [logfile]     # asks aloud for each step, says when done (about a minute after the plug-in)
//   ./plugwake --dry         # prints the readings for 3 s and changes nothing
//
// Quit LogoLight first, and Codeman's desktop app if it keeps the Mac awake behind the lid. It puts
// the lid state, lid sleep and normal lighting back at the end, also when interrupted.
import CoreGraphics
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - corebrightnessd

dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
guard let clientType = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else {
    print("BrightnessSystemClient is missing"); exit(1)
}
let client = clientType.init()
typealias CopyFn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
typealias SetFn = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Bool
typealias SetKbdFn = @convention(c) (AnyObject, Selector, AnyObject, NSString, UInt64) -> Bool
let copySel = NSSelectorFromString("copyPropertyForKey:")
let setSel = NSSelectorFromString("setProperty:forKey:")
let kbdSel = NSSelectorFromString("setProperty:withKey:keyboardID:")
let copyImp = unsafeBitCast(client.method(for: copySel), to: CopyFn.self)
let setImp = unsafeBitCast(client.method(for: setSel), to: SetFn.self)
let kbdImp: SetKbdFn? = clientType.instancesRespond(to: kbdSel)
    ? unsafeBitCast(client.method(for: kbdSel), to: SetKbdFn.self) : nil
let keyboardIDs: [UInt64] = {
    let sel = NSSelectorFromString("copyKeyboardBacklightIDs")
    guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type,
          type.instancesRespond(to: sel) else { return [] }
    return (type.init().perform(sel)?.takeRetainedValue() as? [NSNumber])?.map(\.uint64Value) ?? []
}()

func get(_ key: String) -> Any? { copyImp(client, copySel, key as NSString)?.takeRetainedValue() }

// MARK: - The log

let arguments = Array(CommandLine.arguments.dropFirst())
let isDry = arguments.contains("--dry")
let logPath = arguments.first { !$0.hasPrefix("--") } ?? "plugwake.log"
let logFile: FileHandle? = {
    guard !isDry else { return nil }
    FileManager.default.createFile(atPath: logPath, contents: nil)
    return FileHandle(forWritingAtPath: logPath)
}()
let clock0 = Date()
let logLock = NSLock()
/// Every line goes to the file at once, with the time since the start, so a sleep shows as a gap.
func say(_ line: String) {
    let stamped = String(format: "[%7.2f] ", Date().timeIntervalSince(clock0)) + line
    logLock.lock(); defer { logLock.unlock() }
    print(stamped)
    logFile?.write((stamped + "\n").data(using: .utf8)!); try? logFile?.synchronize()
}

func set(_ key: String, _ value: NSNumber) {
    let ok = setImp(client, setSel, value, key as NSString)
    say("    set \(key) = \(value)\(ok ? "" : "  (NOT delivered)")")
}
func setKeyboards(_ key: String, _ value: NSNumber) {
    guard let kbdImp, !keyboardIDs.isEmpty else { say("    (no keyboard route; skipped keyboard-only \(key))"); return }
    for id in keyboardIDs { _ = kbdImp(client, kbdSel, value, key as NSString, id) }
    say("    set \(key) = \(value) on keyboards \(keyboardIDs) only")
}

// MARK: - Readings

func registryProperties(name: String) -> [String: Any] {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching(name))
    guard service != IO_OBJECT_NULL else { return [:] }
    defer { IOObjectRelease(service) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
    return props?.takeRetainedValue() as? [String: Any] ?? [:]
}

func led(_ name: String) -> (enabled: Bool?, duty: Double?) {
    let p = registryProperties(name: name)
    let hi = (p["high-period"] as? NSNumber)?.doubleValue, lo = (p["low-period"] as? NSNumber)?.doubleValue
    let duty = hi.flatMap { h in lo.flatMap { l in h + l > 0 ? h / (h + l) : nil } }
    return (p["enabled"] as? Bool, duty)
}

func rootDomain(_ key: String) -> Any? {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

func isLidClosed() -> Bool? { rootDomain("AppleClamshellState") as? Bool }

/// Whether the Mac runs on the charger, from the power sources (as `pmset -g batt` says it).
func isOnPower() -> Bool? {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? else { return nil }
    return type == kIOPMACPowerKey
}

/// What the Mac has powered: powerd's capability bits (IOPMLibPrivate.h). A full wake has video
/// (0x02) and audio (0x04) with the CPU (0x01), network (0x08) and disk (0x10); a dark wake hasn't.
let capabilitiesFn: (@convention(c) () -> UInt32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPMConnectionGetSystemCapabilities")
    .map { unsafeBitCast($0, to: (@convention(c) () -> UInt32).self) }
func capabilities() -> UInt32? { capabilitiesFn?() }
func isFullWake() -> Bool? { capabilities().map { $0 & 0x02 != 0 } }

func builtInState() -> String {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return "displays=?" }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return "displays=?" }
    let builtIn = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    return "online=\(count) builtIn=\(builtIn.map { "asleep=\(CGDisplayIsAsleep($0)) active=\(CGDisplayIsActive($0))" } ?? "gone")"
}

struct Sample {
    var lidClosed: Bool?, onPower: Bool?
    var logoEnabled: Bool?, logoDuty: Double?
    var kbdEnabled: Bool?, kbdDuty: Double?
    var factor: Double?, appliedNits: Double?, finalNits: Double?
    var logicalState: Int?
    var caps: UInt32?, userActive: Bool?
    var logoLit: Bool { logoEnabled == true && (logoDuty ?? 0) > 0.005 }
    var kbdLit: Bool { kbdEnabled == true && (kbdDuty ?? 0) > 0.005 }
    var fullWake: Bool? { caps.map { $0 & 0x02 != 0 } }
}

func sample() -> Sample {
    let st = get("LEPWMState") as? [String: Any] ?? [:]
    func num(_ k: String) -> Double? { (st[k] as? NSNumber)?.doubleValue }
    let logo = led("bklb-backlight"), kbd = led("kbd-backlight")
    return Sample(lidClosed: isLidClosed(), onPower: isOnPower(), logoEnabled: logo.enabled, logoDuty: logo.duty,
                  kbdEnabled: kbd.enabled, kbdDuty: kbd.duty, factor: num("Factor"),
                  appliedNits: num("AppliedNits"), finalNits: num("FinalNits"),
                  logicalState: (get("DisplayLogicalState") as? NSNumber)?.intValue,
                  caps: capabilities(), userActive: rootDomain("IOPMUserIsActive") as? Bool)
}

func describe(_ s: Sample) -> String {
    func f(_ v: Double?, _ fmt: String) -> String { v.map { String(format: fmt, $0) } ?? "?" }
    func onOff(_ v: Bool?) -> String { v.map { $0 ? "on " : "off" } ?? "?  " }
    return "lid=\(s.lidClosed.map { $0 ? "closed" : "OPEN  " } ?? "?     ")"
        + " \(s.onPower.map { $0 ? "AC  " : "batt" } ?? "?   ")"
        + " wake=\(s.fullWake.map { $0 ? "FULL" : "dark" } ?? "?   ")(\(s.caps.map { "0x" + String($0, radix: 16) } ?? "?"))"
        + " user=\(s.userActive.map { $0 ? "1" : "0" } ?? "?")"
        + "  logo=\(onOff(s.logoEnabled)) \(f(s.logoDuty.map { $0 * 100 }, "%5.1f"))%"
        + "  kbd=\(onOff(s.kbdEnabled)) \(f(s.kbdDuty.map { $0 * 100 }, "%5.1f"))%"
        + "  factor=\(f(s.factor, "%.3f"))  appliedNits=\(f(s.appliedNits, "%.1f"))  finalNits=\(f(s.finalNits, "%.1f"))"
        + "  logical=\(s.logicalState.map(String.init) ?? "?")"
}

// MARK: - Stopping

let stopLock = NSLock()
var stopRequested = false
var stopping: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopRequested }
var signalSources: [DispatchSourceSignal] = []
for number in [SIGINT, SIGTERM, SIGHUP] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { stopLock.lock(); stopRequested = true; stopLock.unlock() }
    source.resume()
    signalSources.append(source)
}

/// Samples every 0.25 s for `seconds`, printing each, and returns them.
func watch(_ seconds: Double) -> [Sample] {
    var out: [Sample] = []
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds, !stopping {
        let s = sample()
        out.append(s)
        say(String(format: "    +%4.1fs  ", Date().timeIntervalSince(t0)) + describe(s))
        Thread.sleep(forTimeInterval: 0.25)
    }
    return out
}

func pause(_ seconds: Double) {
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds, !stopping { Thread.sleep(forTimeInterval: 0.05) }
}

setvbuf(stdout, nil, _IOLBF, 0)
func speak(_ words: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = [words]; try? p.run()
}

say("plug-wake probe, \(Date()); keyboards \(keyboardIDs); LEBacklightMode=\(get("LEBacklightMode") ?? "?")")
say("now: " + describe(sample()) + "  " + builtInState())
say("     Wake Type=\(rootDomain("Wake Type") ?? "?")  CBClamshellState=\(get("CBClamshellState") ?? "?")")

if isDry {
    _ = watch(3)
    say("(--dry: nothing was changed)")
    exit(0)
}

// MARK: - Holding the Mac as LogoLight does

func setClamshellSleepDisabled(_ disabled: Bool) -> kern_return_t {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != IO_OBJECT_NULL else { return KERN_FAILURE }
    defer { IOObjectRelease(root) }
    var connect: io_connect_t = 0
    let kr = IOServiceOpen(root, mach_task_self_, 0, &connect)
    guard kr == KERN_SUCCESS else { return kr }
    defer { IOServiceClose(connect) }
    var input: UInt64 = disabled ? 1 : 0
    return IOConnectCallScalarMethod(connect, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil)
}

var assertionIDs: [IOPMAssertionID] = []
/// Takes the two assertions LogoLight holds, then releases the ones taken before (`LidSleepBlocker.renew()`).
func takeAssertions() {
    let held = assertionIDs
    assertionIDs = []
    for type in ["PreventSystemSleep", "PreventUserIdleSystemSleep"] {
        var id: IOPMAssertionID = 0
        let r = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "LogoLight plug probe" as CFString, &id)
        say("    assertion \(type): \(r == kIOReturnSuccess ? "taken" : "FAILED \(r)")")
        if r == kIOReturnSuccess { assertionIDs.append(id) }
    }
    held.forEach { IOPMAssertionRelease($0) }
}

/// Lid sleep is written off again every second while the probe holds: powerd turns it back on 5 s
/// after a full wake (docs/corebrightnessd.md, "Lid sleep"), as LogoLight's own timer covers.
let keepQueue = DispatchQueue(label: "plugwake.keep")
var keepTimer: DispatchSourceTimer?
func startHolding() {
    takeAssertions()
    say("    lid sleep off: kr=\(setClamshellSleepDisabled(true))")
    let timer = DispatchSource.makeTimerSource(queue: keepQueue)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler {
        let kr = setClamshellSleepDisabled(true)
        if kr != KERN_SUCCESS { say("    (lid sleep off again FAILED: kr=\(kr))") }
    }
    timer.resume()
    keepTimer = timer
}

func stopHolding() {
    keepTimer?.cancel()
    keepQueue.sync {}
    keepTimer = nil
    say("lid sleep on again: kr=\(setClamshellSleepDisabled(false))")
    assertionIDs.forEach { IOPMAssertionRelease($0) }
    assertionIDs = []
}

/// Back to normal, as in tools/probes/README.md, then the real lid state, so every module agrees with it.
func restoreNormal() {
    say("== Restoring normal lighting")
    set("LEPWMFactorFadeDuration", NSNumber(value: 0.5)); Thread.sleep(forTimeInterval: 0.05)
    set("DisplayLogicalState", NSNumber(value: 1)); Thread.sleep(forTimeInterval: 0.05)
    set("DisplayLogicalState", NSNumber(value: 2)); Thread.sleep(forTimeInterval: 1)
    set("LEPWMFactorFadeDuration", NSNumber(value: 0)); Thread.sleep(forTimeInterval: 0.3)
    let closed = isLidClosed() ?? true
    set("ClamshellUpdate", NSNumber(value: closed))
    Thread.sleep(forTimeInterval: 1)
    say("    after restore: " + describe(sample()))
}

// MARK: - Waiting for the lid and the charger

/// Waits, sampling every 0.2 s, until `done` says so. Returns false after `limit` seconds awake, or
/// when stopped. A gap between two looks is a sleep, and is logged.
func waitUntil(_ what: String, limit: Double, cue: String, _ done: () -> Bool) -> Bool {
    say("Waiting for \(what) (up to \(Int(limit)) s awake)...")
    var awake = 0.0, last = Date(), lastCue = Date.distantPast
    while !stopping {
        if done() { return true }
        if awake >= limit { return false }
        if !cue.isEmpty, Date().timeIntervalSince(lastCue) >= 25 { speak(cue); lastCue = Date() }
        Thread.sleep(forTimeInterval: 0.2)
        let now = Date(), step = now.timeIntervalSince(last)
        if step > 2 {
            say(String(format: "    (asleep for %.1f s; now ", step) + describe(sample()) + ")")
        } else {
            awake += step
        }
        last = now
    }
    return false
}

if isLidClosed() == true, isOnPower() == true {
    say("The lid is closed and the charger is in already: unplug it, or open the lid, and start again.")
    exit(2)
}
guard waitUntil("the lid closed on battery", limit: 600,
                cue: "Unplug the charger, close the lid, and plug the charger in again after half a minute.",
                { isLidClosed() == true && isOnPower() == false }) else {
    say("The lid wasn't closed on battery; nothing was changed.")
    speak("Nothing was changed.")
    exit(1)
}
say("Lid closed on battery: " + describe(sample()))
say("     CBClamshellState=\(get("CBClamshellState") ?? "?")  \(builtInState())")
guard waitUntil("the charger, with the lid closed", limit: 600, cue: "",
                { isOnPower() == true }) else {
    say("The charger wasn't connected; nothing was changed.")
    exit(1)
}
let lidAtPlugIn = isLidClosed()
say("Charger connected: " + describe(sample()))
say("     Wake Type=\(rootDomain("Wake Type") ?? "?")  Wake Reason=\(rootDomain("Wake Reason") ?? "?")")
say("     CBClamshellState=\(get("CBClamshellState") ?? "?")  \(builtInState())")
guard lidAtPlugIn == true else {
    say("The lid was open when the charger was connected: nothing was changed. Close it first.")
    speak("The lid was open. Nothing was changed.")
    exit(1)
}

// MARK: - The attempts

struct Result { var name: String; var samples: [Sample] }
var results: [Result] = []
@discardableResult
func attempt(_ name: String, _ seconds: Double, _ body: () -> Void) -> [Sample] {
    guard !stopping else { return [] }
    say("== \(name)   [\(builtInState()) CBClamshellState=\(get("CBClamshellState") ?? "?")]")
    body()
    let samples = watch(seconds)
    results.append(Result(name: name, samples: samples))
    return samples
}
/// Whether the logo ended up lit: in the last second of the samples.
func endedLit(_ samples: [Sample]) -> Bool { samples.suffix(4).contains(where: \.logoLit) }
func overrideLid() {
    set("ClamshellUpdate", NSNumber(value: false))
    setKeyboards("ClamshellUpdate", NSNumber(value: true))
}
func blankUnblank() {
    set("LEPWMFactorFadeDuration", NSNumber(value: 0.3))
    set("DisplayLogicalState", NSNumber(value: 1)); pause(0.5)
    set("DisplayLogicalState", NSNumber(value: 2))
}

attempt("A held as LogoLight 1.4.1 holds it (two assertions, lid sleep off)", 4) { startHolding() }
attempt("B + the lid override (ClamshellUpdate = 0, keyboards told closed)", 3) { overrideLid() }
attempt("C + Blank -> Unblank", 3) { blankUnblank() }

var activityID: IOPMAssertionID = 0
let afterActivity = attempt("F + user activity declared (IOPMAssertionDeclareUserActivity)", 6) {
    let r = IOPMAssertionDeclareUserActivity("LogoLight plug probe" as CFString, kIOPMUserActiveLocal, &activityID)
    say("    declared: \(r == kIOReturnSuccess ? "ok" : "FAILED \(r)")")
}
say("    -> the Mac is in a \(afterActivity.last?.fullWake == true ? "FULL" : "dark") wake")
// As LogoLight does after a wake (`LidSleepBlocker.renew()`, then `displayDidWake()` a second later).
var lit = endedLit(attempt("G the assertions taken anew, the lid override again", 4) { takeAssertions(); overrideLid() })
if !lit { lit = endedLit(attempt("G2 + Blank -> Unblank", 4) { blankUnblank() }) }
if !lit {
    lit = endedLit(attempt("H + DisplayPowerStateEvent = 2 (DidWake)", 5) { set("DisplayPowerStateEvent", NSNumber(value: 2)) })
    if !lit { lit = endedLit(attempt("H2 + the lid override and Blank -> Unblank after DidWake", 5) { overrideLid(); blankUnblank() }) }
    if !lit {
        lit = endedLit(attempt("H3 WillWake, then DidWake", 5) {
            set("DisplayPowerStateEvent", NSNumber(value: 1)); pause(0.3)
            set("DisplayPowerStateEvent", NSNumber(value: 2))
        })
    }
}
attempt("I left alone for 15 s: does it stay as it is, does the Mac stay awake", 15) { set("LEPWMFactorFadeDuration", NSNumber(value: 0)) }
attempt("J slow fade out (1.5 s)", 3) { set("LEPWMFactorFadeDuration", NSNumber(value: 1.5)); set("DisplayLogicalState", NSNumber(value: 1)) }
attempt("J2 slow fade in (1.5 s)", 4) { set("DisplayLogicalState", NSNumber(value: 2)) }

say("== Putting things back")
restoreNormal()
say("after: " + describe(sample()) + "  " + builtInState())
say("")
say("== Summary")
for r in results {
    let litSamples = r.samples.filter(\.logoLit)
    let full = r.samples.filter { $0.fullWake == true }.count
    say(r.name.padding(toLength: 70, withPad: " ", startingAt: 0) + String(
        format: " logo %@ (%d/%d lit, max duty %.1f%%, max factor %.3f) keyboard %@, full wake %d/%d, lid closed %d/%d",
        (litSamples.isEmpty ? "dark" : "LIT ") as NSString, litSamples.count, r.samples.count,
        (r.samples.compactMap(\.logoDuty).max() ?? 0) * 100, r.samples.compactMap(\.factor).max() ?? 0,
        (r.samples.contains(where: \.kbdLit) ? "lit" : "dark") as NSString, full, r.samples.count,
        r.samples.filter { $0.lidClosed == true }.count, r.samples.count))
}
if activityID != 0 { IOPMAssertionRelease(activityID) }
speak("Done. You can open the lid.")
pause(5)
stopHolding()
say("done")
