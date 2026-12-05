// Creator Micro 2 probe. Only the methods in `allowed` can be sent: nothing here
// writes the keymap or the device filesystem, and lights.preview is non-persistent.
// Modes: status, show, green, blue, layer, watch. watch sends nothing; it prints the
// joystick sector and any chord held with Cmd or Ctrl, so plain typing is not recorded.
import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

let allowed: Set<String> = ["sys.version", "device.status", "lights.preview"]
let vendorId = 0x303A, productId = 0x8298, vendorPage = 0xFF00
let reportId: UInt8 = 0x06, rpcChannel: UInt8 = 2, chunk = 61

var lineBuffer = [UInt8]()
var replies: [Int: [String: Any]] = [:]
var foreign: [String: Int] = [:]
var nextId = 900
var watching = false
var lastSector = ""
let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

func stamp() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    return f.string(from: Date())
}

func printSector(_ object: [String: Any]) {
    var params = object["p"] as? [String: Any]
    if params == nil, let text = object["p"] as? String, let data = text.data(using: .utf8) {
        params = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    guard let p = params else { return }
    let sector = "\(p["s"] ?? "-")"
    guard sector != lastSector else { return }
    lastSector = sector
    print("\(stamp()) sector \(sector) angle=\(p["a"] ?? "-") distance=\(p["d"] ?? "-")")
}

func onLine(_ line: String) {
    guard let data = line.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
    if watching, (object["m"] as? String) == "kb.radial" { printSector(object) }
    if let id = object["id"] as? Int, (900..<1000).contains(id) {
        replies[id] = object
    } else {
        let name = (object["method"] as? String) ?? (object["m"] as? String) ?? "unknown"
        foreign[name, default: 0] += 1
    }
}

let callback: IOHIDReportCallback = { _, _, _, _, _, report, length in
    guard length >= 3, report[1] == rpcChannel else { return }
    let count = Int(report[2])
    guard count > 0, 3 + count <= length else { return }
    lineBuffer.append(contentsOf: UnsafeBufferPointer(start: report + 3, count: count))
    while let end = lineBuffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
        let line = String(decoding: lineBuffer[0..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        lineBuffer.removeFirst(end + 1)
        if !line.isEmpty { onLine(line) }
    }
}

func hasVendorPage(_ device: IOHIDDevice) -> Bool {
    let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
    return pairs.contains { ($0[kIOHIDDeviceUsagePageKey] as? Int) == vendorPage }
}

// Global so the manager outlives openDevice(); releasing it closes the device.
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

func openDevice() -> IOHIDDevice {
    // hasVendorPage picks the collection, which Bluetooth exposes on one device.
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorId, kIOHIDProductIDKey: productId] as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    CFRunLoopRunInMode(.defaultMode, 0.4, false)
    let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>).map(Array.init) ?? []
    guard let device = all.first(where: hasVendorPage) else {
        print("ERROR no vendor collection found among \(all.count) interfaces"); exit(2)
    }
    let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else {
        print("ERROR open failed 0x" + String(format: "%X", result)); exit(4)
    }
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, callback, nil)
    let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? "unknown"
    let pid = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
    print("transport=\(transport) pid=0x" + String(format: "%X", pid))
    return device
}

func send(_ device: IOHIDDevice, _ method: String, _ params: String?) -> Int {
    precondition(allowed.contains(method), "method not allowed")
    let id = nextId; nextId = nextId >= 999 ? 900 : nextId + 1
    let body = params.map { "\"params\":\($0)," } ?? ""
    let bytes = Array("\r\n{\"method\":\"\(method)\",\(body)\"id\":\(id)}\r\n".utf8)
    var offset = 0
    while offset < bytes.count {
        let count = min(chunk, bytes.count - offset)
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = reportId; packet[1] = rpcChannel; packet[2] = UInt8(count)
        for i in 0..<count { packet[3 + i] = bytes[offset + i] }
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportId), packet, packet.count)
        guard result == kIOReturnSuccess else {
            print("ERROR SetReport 0x" + String(format: "%X", result)); exit(5)
        }
        offset += count
    }
    return id
}

func call(_ device: IOHIDDevice, _ method: String, _ params: String? = nil, timeout: Double = 2) {
    let started = Date()
    let id = send(device, method, params)
    let deadline = started.addingTimeInterval(timeout)
    while replies[id] == nil, Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.005, false) }
    guard let reply = replies[id] else { print("\(stamp()) \(method): NO REPLY in \(timeout)s"); return }
    print("\(stamp()) \(method): \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    let shown = reply["error"] ?? reply["result"] ?? "null"
    let text = (try? JSONSerialization.data(withJSONObject: ["v": shown])).map { String(decoding: $0, as: UTF8.self) } ?? "\(shown)"
    print("\(stamp()) \(method): \(reply["error"] != nil ? "ERROR " : "")\(text)")
}

func zone(_ effect: String, _ brightness: Double, _ speed: Double, _ color: Int) -> String {
    "{\"effect\":\"\(effect)\",\"brightness\":\(brightness),\"speed\":\(speed),\"magic\":1,\"color\":\(color)}"
}

let looks: [(String, String, Double, Double, Int)] = [
    ("1 running: blue breath", "breath", 1, 0.5, 0x0A84FF),
    ("2 waiting: amber breath", "breath", 1, 0.8, 0xFF9F0A),
    ("3 done: green solid", "solid", 1, 0.5, 0x30D058),
    ("4 error: red solid", "solid", 1, 0.5, 0xFF2020),
    ("5 idle: dim white", "solid", 0.15, 0.5, 0xFFFFFF),
]

let mode = CommandLine.arguments.dropFirst().first ?? "status"
let hold = Double(CommandLine.arguments.dropFirst(2).first ?? "") ?? 8
let device = openDevice()
print("\(stamp()) opened vendor collection")
switch mode {
case "status":
    call(device, "sys.version")
    call(device, "device.status")
    CFRunLoopRunInMode(.defaultMode, hold, false)
case "show":
    for look in looks {
        print("\(stamp()) showing \(look.0) for \(hold)s")
        let z = zone(look.1, look.2, look.3, look.4)
        call(device, "lights.preview", "{\"backlight\":\(z),\"underglow\":\(z)}")
        CFRunLoopRunInMode(.defaultMode, hold, false)
    }
    call(device, "device.status")
case "green", "blue":
    let z = zone("solid", 1, 0.5, mode == "green" ? 0x30D058 : 0x0A84FF)
    call(device, "lights.preview", "{\"backlight\":\(z),\"underglow\":\(z)}", timeout: 3)
case "layer":
    // Hold amber, poll the active layer, and resend the preview when it changes.
    let z = zone("breath", 1, 0.8, 0xFF9F0A)
    let params = "{\"backlight\":\(z),\"underglow\":\(z)}"
    call(device, "lights.preview", params)
    var last = -1
    let end = Date().addingTimeInterval(hold)
    while Date() < end {
        let id = send(device, "device.status", nil)
        let deadline = Date().addingTimeInterval(1)
        while replies[id] == nil, Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.02, false) }
        let layer = (replies[id]?["result"] as? [String: Any])?["layer_index"] as? Int ?? -1
        if layer != -1, layer != last {
            print("\(stamp()) layer_index \(last) -> \(layer)")
            if last != -1 { call(device, "lights.preview", params) }
            last = layer
        }
        CFRunLoopRunInMode(.defaultMode, 0.25, false)
    }
case "watch":
    let chords: CGEventTapCallBack = { _, type, event, _ in
        let f = event.flags
        if type == .keyDown, f.contains(.maskCommand) || f.contains(.maskControl) {
            var mods = [String]()
            if f.contains(.maskControl) { mods.append("ctrl") }
            if f.contains(.maskAlternate) { mods.append("alt") }
            if f.contains(.maskShift) { mods.append("shift") }
            if f.contains(.maskCommand) { mods.append("cmd") }
            print("\(stamp()) chord \(mods.joined(separator: "+")) keycode=\(event.getIntegerValueField(.keyboardEventKeycode))")
        }
        return Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                      eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                      callback: chords, userInfo: nil) else {
        print("ERROR no event access"); exit(3)
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    watching = true
    print("\(stamp()) watching for \(hold)s")
    CFRunLoopRunInMode(.defaultMode, hold, false)
default:
    print("ERROR unknown mode"); exit(1)
}
print("\(stamp()) traffic from other clients: \(foreign)")
