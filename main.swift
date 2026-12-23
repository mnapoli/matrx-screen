// Sends the volume, CPU, memory, battery and time of this Mac to the screen of the matrx v3, and the Claude limits and
// the Discord voice state to the keyboard with the dog. Protocol: see CLAUDE.md.
//
//   matrx-screen              run until stopped
//   matrx-screen --print      print what would be sent, without the keyboard
//   matrx-screen --discord    connect to Discord, once
//
// To try the dog: --date 2027-01-01 (another day), --voice off|open|muted|deaf|speaking (instead of Discord)

import AudioToolbox
import CoreAudio
import Foundation
import IOKit.hid
import IOKit.ps

// MARK: - Keyboard

final class Keyboard {
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var devices: [IOHIDDevice] = []
    var onConnect: () -> Void = {}
    var onDisconnect: () -> Void = {}

    static let plain = 0x0B04
    static let dog = 0x0B05

    var hasDog: Bool {
        devices.contains { IOHIDDeviceGetProperty($0, kIOHIDProductIDKey as CFString) as? Int == Self.dog }
    }

    func start() {
        // The Raw HID interface only, not the one that carries the keystrokes
        let matches = [Self.plain, Self.dog].map { product -> [String: Any] in [
            kIOHIDVendorIDKey: 0xFEED,
            kIOHIDProductIDKey: product,
            kIOHIDDeviceUsagePageKey: 0xFF60,
            kIOHIDDeviceUsageKey: 0x61,
        ] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)

        let this = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            let keyboard = Unmanaged<Keyboard>.fromOpaque(context!).takeUnretainedValue()
            keyboard.devices.append(device)
            log("keyboard connected")
            keyboard.onConnect()
        }, this)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            let keyboard = Unmanaged<Keyboard>.fromOpaque(context!).takeUnretainedValue()
            keyboard.devices.removeAll { $0 == device }
            log("keyboard disconnected")
            if keyboard.devices.isEmpty {
                keyboard.onDisconnect()
            }
        }, this)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess {
            log("cannot open the keyboard: \(hex(result))")
        }
    }

    func send(type: UInt8, _ payload: [UInt8]) {
        var report: [UInt8] = [0x4D, 1, type] + payload
        report += [UInt8](repeating: 0, count: 32 - report.count)
        for device in devices {
            let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, report, report.count)
            if result != kIOReturnSuccess {
                log("cannot send to the keyboard: \(hex(result))")
            }
        }
    }
}

// MARK: - Volume

/// Follows the volume of the current sound output. macOS calls back on each change: no polling.
final class Volume {
    private let queue = DispatchQueue.main
    private var device = AudioObjectID(kAudioObjectUnknown)
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onChange() }
    var onChange: () -> Void = {}

    private var volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    private var muteAddress = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
    private var deviceAddress = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func start() {
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, queue) { [weak self] _, _ in
            self?.followDefaultDevice()
            self?.onChange()
        }
        followDefaultDevice()
    }

    private func followDefaultDevice() {
        if device != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(device, &volumeAddress, queue, listener)
            AudioObjectRemovePropertyListenerBlock(device, &muteAddress, queue, listener)
        }
        device = Self.read(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
        AudioObjectAddPropertyListenerBlock(device, &volumeAddress, queue, listener)
        AudioObjectAddPropertyListenerBlock(device, &muteAddress, queue, listener)
    }

    private static func read<T>(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress, _ initial: T) -> T? {
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    /// nil when the output has no volume control (some screens and sound cards).
    var percent: Int? {
        Self.read(device, &volumeAddress, Float32(0)).map { Int(($0 * 100).rounded()) }
    }

    var muted: Bool {
        Self.read(device, &muteAddress, UInt32(0)) == 1
    }
}

// MARK: - Stats

final class Stats {
    private let host = mach_host_self()
    private var lastBusy: UInt64 = 0
    private var lastTotal: UInt64 = 0

    /// CPU use since the previous call, all cores together.
    func cpu() -> Int {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let (user, system, idle, nice) = info.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        let total = busy + UInt64(idle)
        defer { (lastBusy, lastTotal) = (busy, total) }
        // The 32-bit counters of the kernel can wrap around
        guard total > lastTotal, busy >= lastBusy else { return 0 }
        return Int((busy - lastBusy) * 100 / (total - lastTotal))
    }

    /// "Memory Used" of Activity Monitor: apps + wired + compressed.
    func memory() -> Int {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let pages = UInt64(info.internal_page_count) - min(UInt64(info.purgeable_count), UInt64(info.internal_page_count))
            + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return min(100, Int(pages * UInt64(vm_kernel_page_size) * 100 / ProcessInfo.processInfo.physicalMemory))
    }

    /// nil on a Mac without a battery.
    func battery() -> Int? {
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let capacity = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return capacity * 100 / max
        }
        return nil
    }
}

// MARK: - Main

private enum Log { static var last = "" }

/// Installed, this goes to ~/Library/Logs/matrx-screen.log: the same line is not repeated each second.
func log(_ message: String) {
    if !CommandLine.arguments.contains("--print") {
        guard message != Log.last else { return }
        Log.last = message
    }
    print(message)
    fflush(stdout)
}

func hex(_ value: IOReturn) -> String {
    "0x" + String(UInt32(bitPattern: value), radix: 16)
}

func option(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}

if CommandLine.arguments.contains("--discord") {
    Discord.setUp() // does not return
}

let printOnly = CommandLine.arguments.contains("--print")
let fakeDate = option("--date").map { $0.split(separator: "-").compactMap { Int($0) } }.flatMap { $0.count == 3 ? $0 : nil }
let fakeVoice = option("--voice")
let keyboard = Keyboard()
let volume = Volume()
let stats = Stats()
let claude = ClaudeLimits()
let discord = Discord()

func sendVolume() {
    if printOnly {
        log("volume \(volume.percent.map(String.init) ?? "unknown")\(volume.muted ? ", muted" : "")")
    }
    keyboard.send(type: 1, [UInt8(volume.percent ?? 255), volume.muted ? 1 : 0])
}

func sendStats() {
    let (cpu, memory, battery) = (stats.cpu(), stats.memory(), stats.battery())
    let time = Calendar(identifier: .gregorian).dateComponents([.hour, .minute, .day, .month, .year], from: Date())
    let (year, month, day) = (fakeDate?[0] ?? time.year!, fakeDate?[1] ?? time.month!, fakeDate?[2] ?? time.day!)
    if printOnly {
        log("cpu \(cpu), memory \(memory), battery \(battery.map(String.init) ?? "none"), \(year)-\(month)-\(day) \(time.hour!):\(time.minute!)")
    }
    keyboard.send(type: 2, [UInt8(cpu), UInt8(memory), UInt8(battery ?? 255), UInt8(time.hour!), UInt8(time.minute!),
                            UInt8(day), UInt8(month), UInt8(clamping: year - 2000)])
}

func sendClaude() {
    guard let limits = claude.limits else { return }
    let (session, week) = (limits.session.minutesLeft, limits.week.minutesLeft)
    if printOnly {
        log("claude: 5 hours \(limits.session.percent) % (\(session) min left), week \(limits.week.percent) % (\(week) min left)")
    }
    keyboard.send(type: 3, [UInt8(limits.session.percent), UInt8(limits.week.percent),
                            UInt8(session >> 8), UInt8(session & 255), UInt8(week >> 8), UInt8(week & 255)])
}

func sendDiscord() {
    var (voice, speaking) = (discord.voice, discord.speaking)
    if let fakeVoice {
        voice = ["open": .open, "speaking": .open, "muted": .muted, "deaf": .deaf][fakeVoice] ?? .off
        speaking = fakeVoice == "speaking"
    }
    if printOnly {
        log("discord: \(voice)\(speaking ? ", speaking" : "")")
    }
    keyboard.send(type: 4, [voice.rawValue, speaking ? 1 : 0])
}

// Nothing runs while the keyboard is unplugged. Claude and Discord are for the dog only.
var timer: Timer?

func start() {
    stop()
    let dog = printOnly || keyboard.hasDog
    if dog {
        claude.start()
        if fakeVoice == nil {
            discord.start()
        }
    }
    let send = {
        sendStats()
        sendVolume() // the keyboard forgets it when the Mac sleeps
        if dog {
            sendClaude()
            sendDiscord()
        }
    }
    send()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in send() }
    timer?.tolerance = 0.1
}

func stop() {
    timer?.invalidate()
    timer = nil
    claude.stop()
    discord.stop()
}

volume.onChange = sendVolume
volume.start()
discord.onChange = sendDiscord
_ = stats.cpu() // the first value needs a starting point

if printOnly {
    start()
} else {
    keyboard.onConnect = start
    keyboard.onDisconnect = stop
    keyboard.start()
}
RunLoop.main.run()
