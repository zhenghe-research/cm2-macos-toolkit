// Creator Micro 2 file access over Bluetooth or USB. Input and cm2-lightd must not be running:
// the device takes one writer at a time. Modes: list, read, write. Run it through write_keymap.sh.
import CryptoKit
import Foundation
import IOKit
import IOKit.hid

let vendorId = 0x303A, productId = 0x8298, vendorPage = 0xFF00
let reportId: UInt8 = 0x06, rpcChannel: UInt8 = 2, reportPayload = 61

var lineBuffer = [UInt8]()
var replies: [Int: [String: Any]] = [:]
var nextId = 900
let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

func fail(_ message: String) -> Never { print("ERROR \(message)"); exit(1) }
func sha1(_ data: Data) -> String { Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() }

let callback: IOHIDReportCallback = { _, _, _, _, _, report, length in
    guard length >= 3, report[0] == reportId, report[1] == rpcChannel else { return }
    let count = Int(report[2])
    guard count > 0, 3 + count <= length else { return }
    lineBuffer.append(contentsOf: UnsafeBufferPointer(start: report + 3, count: count))
    while let end = lineBuffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
        let line = Data(lineBuffer[0..<end])
        lineBuffer.removeFirst(end + 1)
        if line.isEmpty { continue }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let id = object["id"] as? Int else { continue }
        replies[id] = object
    }
}

func hasVendorPage(_ device: IOHIDDevice) -> Bool {
    let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
    return pairs.contains { ($0[kIOHIDDeviceUsagePageKey] as? Int) == vendorPage }
}

// Global so the manager outlives openDevice(); releasing it closes the device.
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

func openDevice() -> IOHIDDevice {
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorId, kIOHIDProductIDKey: productId] as CFDictionary)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    CFRunLoopRunInMode(.defaultMode, 0.4, false)
    let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>).map(Array.init) ?? []
    guard let device = all.first(where: hasVendorPage) else { fail("no vendor collection among \(all.count) interfaces") }
    let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else { fail("open failed 0x" + String(format: "%X", result)) }
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, callback, nil)
    let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? "unknown"
    print("transport=\(transport)")
    return device
}

func call(_ device: IOHIDDevice, _ method: String, _ params: [String: Any], timeout: Double = 20) -> [String: Any] {
    let id = nextId
    nextId = nextId >= 999 ? 900 : nextId + 1
    replies[id] = nil
    let body = try! JSONSerialization.data(withJSONObject: ["method": method, "params": params, "id": id], options: .withoutEscapingSlashes)
    let bytes = Array("\r\n".utf8) + Array(body) + Array("\r\n".utf8)
    var offset = 0
    while offset < bytes.count {
        let count = min(reportPayload, bytes.count - offset)
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = reportId; packet[1] = rpcChannel; packet[2] = UInt8(count)
        for i in 0..<count { packet[3 + i] = bytes[offset + i] }
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportId), packet, packet.count)
        guard result == kIOReturnSuccess else { fail("SetReport 0x" + String(format: "%X", result)) }
        offset += count
    }
    // Replies reach every reader, so another client's reply may carry the same id.
    let deadline = Date().addingTimeInterval(timeout)
    while (replies[id]?["method"] as? String) != method, Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.005, false) }
    guard let reply = replies[id], (reply["method"] as? String) == method else { fail("\(method): no reply in \(timeout)s") }
    if let error = reply["error"], !(error is NSNull) { fail("\(method): \(error)") }
    return reply
}

func fileList(_ device: IOHIDDevice) -> [[String: Any]] {
    call(device, "fs.list", ["checksum": true], timeout: 30)["result"] as? [[String: Any]] ?? []
}

func readFile(_ device: IOHIDDevice, _ name: String, chunk: Int) -> Data {
    var out = Data()
    var total = Int.max
    while out.count < total {
        let result = call(device, "fs.readbin", ["file": name, "offset": out.count, "len": min(chunk, total - out.count)])["result"] as? [String: Any]
        guard let size = result?["total_size"] as? Int, let text = result?["data"] as? String,
              let piece = Data(base64Encoded: text), !piece.isEmpty || size == 0 else { fail("bad fs.readbin reply") }
        total = size
        out.append(piece)
        if size == 0 { break }
    }
    return out
}

// The device replaces the file only when the last chunk, marked completed, arrives.
func writeFile(_ device: IOHIDDevice, _ name: String, _ data: Data, chunk: Int) {
    let started = Date()
    var offset = 0
    while offset < data.count {
        let end = min(offset + chunk, data.count)
        let piece = data[offset..<end].base64EncodedString()
        let reply = call(device, "fs.writebin", ["file": name, "data": piece, "append": true, "completed": end == data.count, "offset": offset])
        let written = (reply["result"] as? [String: Any])?["bytes_written"] as? Int ?? -1
        guard written == end - offset else { fail("chunk at \(offset): device wrote \(written) of \(end - offset)") }
        print(String(format: "offset %d/%d %.1fs", end, data.count, Date().timeIntervalSince(started)))
        offset = end
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first else { fail("mode required") }
let device = openDevice()
switch mode {
case "list":
    for file in fileList(device) { print(file["name"] ?? "?", file["size"] ?? "?", file["checksum"] ?? "-") }
case "read":
    let data = readFile(device, args[1], chunk: 480)
    try! data.write(to: URL(fileURLWithPath: args[2]))
    print("read \(data.count) bytes sha1=\(sha1(data))")
case "write":
    guard let data = FileManager.default.contents(atPath: args[1]), !data.isEmpty else { fail("no local file") }
    let name = args[2], chunk = Int(args[3]) ?? 480, expected = args[4]
    guard name == "keymap.json" else { fail("only keymap.json is writable") }
    guard (try? JSONSerialization.jsonObject(with: data)) != nil else { fail("local file is not JSON") }
    let current = fileList(device).first { ($0["name"] as? String) == name }?["checksum"] as? String
    guard current == expected else { fail("device keymap is \(current ?? "missing"), expected \(expected)") }
    writeFile(device, name, data, chunk: chunk)
    print("local sha1=\(sha1(data)) size=\(data.count)")
default:
    fail("unknown mode")
}
