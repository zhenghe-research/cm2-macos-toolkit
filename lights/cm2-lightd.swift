// Creator Micro 2 status light. Reads the session states written by the Claude Code hook
// (~/.claude/hooks/cm2-state.sh) and shows the most urgent one with lights.preview.
// lights.preview is the only method sent: nothing here writes the keymap or device files.
// Build, install and removal: see README.md.
import Foundation
import IOKit
import IOKit.hid

let vendorId = 0x303A, productId = 0x8298, vendorPage = 0xFF00
let reportId: UInt8 = 0x06, rpcChannel: UInt8 = 2, chunk = 61
let scanEvery = 1.0, resendEvery = 30.0, openRetryEvery = 10.0, maxSendDelay = 60.0
let forgetAfter = 24.0 * 60 * 60, maxLogBytes: off_t = 1_000_000
// Each send keeps the device from its own inactivity standby, so idle is resent only this long.
let idleResendFor = 2.0 * 60
// How long a state stays on screen without a new event. Interrupts send no event, so these end them.
let lifetimes = ["done": 5.0 * 60, "running": 15.0 * 60]
let defaultLifetime = 30.0 * 60

struct Look { let effect: String; let brightness: Double; let speed: Double; let color: Int }

// Most urgent first.
let priority = ["waiting", "error", "running", "done"]
let activeBrightness = 0.4, idleBrightness = 0.08
let looks: [String: Look] = [
    "running": Look(effect: "breath", brightness: activeBrightness, speed: 0.5, color: 0x0A84FF),
    "waiting": Look(effect: "breath", brightness: activeBrightness, speed: 0.8, color: 0xFF9F0A),
    "done": Look(effect: "solid", brightness: activeBrightness, speed: 0.5, color: 0x30D058),
    "error": Look(effect: "solid", brightness: activeBrightness, speed: 0.5, color: 0xFF2020),
    "idle": Look(effect: "solid", brightness: idleBrightness, speed: 0.5, color: 0xFFFFFF),
]

let sessionsDir = NSHomeDirectory() + "/.local/state/cm2-lights/sessions"
var device: IOHIDDevice?
var pending: IOHIDDevice?
var lastOpenTry = Date.distantPast
var openFailureLogged = false
var askedForAccess = false
var shown: String?
var lastSent = Date.distantPast
var nextSendAt = Date.distantPast
var sendDelay = 0.0
var sendFailureLogged = false
var nextId = 900
var idleSince: Date?

func log(_ message: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write(Data("\(f.string(from: Date())) \(message)\n".utf8))
}

func currentState(now: Date) -> String {
    let files = FileManager.default
    var seen = Set<String>()
    for name in (try? files.contentsOfDirectory(atPath: sessionsDir)) ?? [] {
        let path = sessionsDir + "/" + name
        guard let modified = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
        let age = now.timeIntervalSince(modified)
        // Old dot files are wait markers and temp files left by hooks that were killed.
        if age > forgetAfter { try? files.removeItem(atPath: path); continue }
        guard !name.hasPrefix("."), let state = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        if age < (lifetimes[state] ?? defaultLifetime) { seen.insert(state) }
    }
    return priority.first(where: seen.contains) ?? "idle"
}

func zone(_ look: Look) -> String {
    "{\"effect\":\"\(look.effect)\",\"brightness\":\(look.brightness),\"speed\":\(look.speed),\"magic\":1,\"color\":\(look.color)}"
}

func push(_ state: String, to target: IOHIDDevice) -> Bool {
    guard let look = looks[state] else { return false }
    let z = zone(look)
    let id = nextId; nextId = nextId >= 999 ? 900 : nextId + 1
    let message = "\r\n{\"method\":\"lights.preview\",\"params\":{\"backlight\":\(z),\"underglow\":\(z)},\"id\":\(id)}\r\n"
    let bytes = Array(message.utf8)
    var offset = 0
    while offset < bytes.count {
        let count = min(chunk, bytes.count - offset)
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = reportId; packet[1] = rpcChannel; packet[2] = UInt8(count)
        for i in 0..<count { packet[3 + i] = bytes[offset + i] }
        let result = IOHIDDeviceSetReport(target, kIOHIDReportTypeOutput, CFIndex(reportId), packet, packet.count)
        guard result == kIOReturnSuccess else {
            if !sendFailureLogged { log("send failed 0x" + String(format: "%X", result)) }
            sendFailureLogged = true
            return false
        }
        offset += count
    }
    return true
}

func tick() {
    let now = Date()
    if device == nil, now.timeIntervalSince(lastOpenTry) >= openRetryEvery {
        if let waiting = pending { tryOpen(waiting) } else { rescan() }
    }
    let state = currentState(now: now)
    if state != "idle" { idleSince = nil } else if idleSince == nil { idleSince = now }
    guard let target = device else { return }
    let resend = now.timeIntervalSince(lastSent) >= resendEvery
        && now.timeIntervalSince(idleSince ?? now) < idleResendFor
    guard state != shown || resend, now >= nextSendAt else { return }
    lastSent = now
    if push(state, to: target) {
        if sendFailureLogged { log("send recovered") }
        sendFailureLogged = false
        sendDelay = 0
        if state != shown { log("state \(state)") }
        shown = state
    } else {
        // The removal callback may not have run yet, so keep retrying, more slowly each time.
        shown = nil
        sendDelay = min(max(sendDelay * 2, 2), maxSendDelay)
        nextSendAt = now.addingTimeInterval(sendDelay)
    }
}

func hasVendorPage(_ candidate: IOHIDDevice) -> Bool {
    let pairs = IOHIDDeviceGetProperty(candidate, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
    return pairs.contains { ($0[kIOHIDDeviceUsagePageKey] as? Int) == vendorPage }
}

func tryOpen(_ candidate: IOHIDDevice) {
    lastOpenTry = Date()
    let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else {
        if !openFailureLogged { log("open failed 0x" + String(format: "%X", result)) }
        openFailureLogged = true
        // Bluetooth shares one device with the keyboard, so opening it needs Input Monitoring.
        if result == kIOReturnNotPermitted, !askedForAccess {
            askedForAccess = true
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        return
    }
    pending = nil
    device = candidate
    shown = nil
    // A new connection sends at once instead of waiting out the backoff of the old one.
    sendDelay = 0
    nextSendAt = .distantPast
    openFailureLogged = false
    let transport = IOHIDDeviceGetProperty(candidate, kIOHIDTransportKey as CFString) as? String ?? "unknown"
    log("connected \(transport)")
}

let matched: IOHIDDeviceCallback = { _, _, _, candidate in
    guard device == nil, hasVendorPage(candidate) else { return }
    pending = candidate
    tryOpen(candidate)
}

let removed: IOHIDDeviceCallback = { _, _, _, candidate in
    if let waiting = pending, CFEqual(waiting, candidate) { pending = nil }
    guard let current = device, CFEqual(current, candidate) else { return }
    device = nil
    log("disconnected")
    rescan(excluding: candidate)
}

// Global so the manager outlives setup; releasing it closes the device.
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

// A device matched while another was open gets no second callback, so look again after a removal.
// The removed device can still be listed during its removal callback, so it is skipped.
func rescan(excluding gone: IOHIDDevice? = nil) {
    lastOpenTry = Date()
    let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>).map(Array.init) ?? []
    let usable = { (d: IOHIDDevice) in hasVendorPage(d) && !(gone.map { g in CFEqual(g, d) } ?? false) }
    if let candidate = all.first(where: usable) {
        pending = candidate
        tryOpen(candidate)
    }
}

var logInfo = stat()
if fstat(STDERR_FILENO, &logInfo) == 0, logInfo.st_size > maxLogBytes { ftruncate(STDERR_FILENO, 0) }

// The matched callback picks the vendor collection, which Bluetooth exposes on one device.
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorId, kIOHIDProductIDKey: productId] as CFDictionary)
IOHIDManagerRegisterDeviceMatchingCallback(manager, matched, nil)
IOHIDManagerRegisterDeviceRemovalCallback(manager, removed, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

log("started")
let timer = Timer(timeInterval: scanEvery, repeats: true) { _ in tick() }
RunLoop.current.add(timer, forMode: .default)
CFRunLoopRun()
