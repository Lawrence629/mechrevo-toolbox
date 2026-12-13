import Foundation
import IOKit
import IOKit.hid

/// RGB color triple (0..255 per channel) for Mechrevo keyboard lighting.
public struct LEDColor: Codable, Equatable, Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        self.r = UInt8((value >> 16) & 0xFF)
        self.g = UInt8((value >> 8) & 0xFF)
        self.b = UInt8(value & 0xFF)
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public static let white  = LEDColor(r: 255, g: 255, b: 255)
    public static let cyan   = LEDColor(r: 0, g: 210, b: 255)
    public static let blue   = LEDColor(r: 40, g: 120, b: 255)
    public static let green  = LEDColor(r: 30, g: 220, b: 120)
    public static let orange = LEDColor(r: 255, g: 120, b: 20)
    public static let purple = LEDColor(r: 170, g: 70, b: 255)
    public static let red    = LEDColor(r: 255, g: 45, b: 45)
}

/// Native macOS IOHIDManager driver for Tongfang / Mechrevo ITE 4-Zone USB RGB keyboards
/// (VID `0x048D`, PID `0xCE00`, UsagePage `0xFF12`).
///
/// Protocol notes (cross-verified with OpenRevo & L-Mechrevo):
/// - Feature reports are 8 payload bytes with Report ID 0 (Windows HidD_SetFeature prepends
///   a 0x00 report ID byte for 9 bytes total; macOS IOHIDDeviceSetReport passes `reportID: 0`
///   separately with the 8-byte payload).
/// - Always sets `save = 0` (RAM only) to avoid eFlash wear/corruption on sleep transitions.
/// - Paces writes by 20 ms to prevent ITE MCU USB FIFO overrun.
public final class IteHidKeyboardController: @unchecked Sendable {
    public static let vendorID: Int  = 0x048D
    public static let productID: Int = 0xCE00
    public static let usagePage: Int = 0xFF12

    private static let cmdControl: UInt8      = 0x08
    private static let cmdZoneColor: UInt8    = 0x14
    private static let controlKeyboard: UInt8 = 0x02
    private static let blankKeyboard: UInt8   = 0x00

    private static let brightnessMap: [UInt8] = [0, 8, 22, 36, 50]
    private static let speedMap: [UInt8]      = [10, 7, 5, 3, 1]
    private static let rainbowPalette: [(UInt8, UInt8, UInt8)] = [
        (255, 0, 0),
        (0, 180, 0),
        (0, 0, 255),
        (255, 0, 255),
    ]

    private let lock = NSLock()

    public init() {}

    /// Returns true if a physical ITE 048D:CE00 (UsagePage 0xFF12) keyboard HID interface is attached.
    public func isAvailable() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return withMatchedDevice { _ in true } ?? false
    }

    public func setOff() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return withMatchedDevice { dev in
            _ = self.sendFeature(dev, [Self.cmdControl, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
            return self.sendFeature(dev, [Self.cmdControl, Self.controlKeyboard, 0xFF, 0x01, 0x32, 0x00, 0x00, 0x00])
        } ?? false
    }

    /// Sets all 4 zones to the given color (or 4 distinct zone colors) in static mode.
    /// `brightnessLevel`: 0 (off) .. 4 (max).
    public func setStatic(color: LEDColor, brightnessLevel: Int) -> Bool {
        setStatic(zones: [color, color, color, color], brightnessLevel: brightnessLevel)
    }

    public func setStatic(zones: [LEDColor], brightnessLevel: Int) -> Bool {
        let lvl = min(4, max(0, brightnessLevel))
        if lvl == 0 { return setOff() }
        let light = Self.brightnessMap[lvl]

        lock.lock(); defer { lock.unlock() }
        return withMatchedDevice { dev in
            for idx in 0..<4 {
                let c = idx < zones.count ? zones[idx] : (zones.first ?? .white)
                _ = self.sendFeature(dev, [Self.cmdZoneColor, Self.blankKeyboard, UInt8(idx + 1), c.r, c.g, c.b, 0x00, 0x00])
            }
            return self.sendFeature(dev, [Self.cmdControl, Self.controlKeyboard, 0x01, 0x05, light, 0x08, 0x00, 0x00])
        } ?? false
    }

    public func setBreathing(color: LEDColor, brightnessLevel: Int, speedIndex: Int = 2) -> Bool {
        let lvl = min(4, max(0, brightnessLevel))
        if lvl == 0 { return setOff() }
        let light = Self.brightnessMap[lvl]
        let speed = Self.speedMap[min(4, max(0, speedIndex))]

        lock.lock(); defer { lock.unlock() }
        return withMatchedDevice { dev in
            for zone in UInt8(1)...UInt8(4) {
                _ = self.sendFeature(dev, [Self.cmdZoneColor, Self.blankKeyboard, zone, color.r, color.g, color.b, 0x00, 0x00])
            }
            return self.sendFeature(dev, [Self.cmdControl, Self.controlKeyboard, 0x02, speed, light, 0x08, 0x00, 0x00])
        } ?? false
    }

    public func setRainbow(brightnessLevel: Int, speedIndex: Int = 2) -> Bool {
        let lvl = min(4, max(0, brightnessLevel))
        if lvl == 0 { return setOff() }
        let light = Self.brightnessMap[lvl]
        let speed = Self.speedMap[min(4, max(0, speedIndex))]

        lock.lock(); defer { lock.unlock() }
        return withMatchedDevice { dev in
            for (idx, rgb) in Self.rainbowPalette.enumerated() {
                _ = self.sendFeature(dev, [Self.cmdZoneColor, Self.blankKeyboard, UInt8(idx + 1), rgb.0, rgb.1, rgb.2, 0x00, 0x00])
            }
            // Effect 0x03 = smooth RGB wave across all 4 zones
            return self.sendFeature(dev, [Self.cmdControl, Self.controlKeyboard, 0x03, speed, light, 0x08, 0x01, 0x00])
        } ?? false
    }

    // MARK: - Private IOHID helpers

    private func withMatchedDevice<T>(_ body: (IOHIDDevice) -> T) -> T? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.vendorID,
            kIOHIDProductIDKey as String: Self.productID,
            kIOHIDPrimaryUsagePageKey as String: Self.usagePage,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let openKr = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openKr == kIOReturnSuccess else { return nil }
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let cfSet = IOHIDManagerCopyDevices(manager) else { return nil }
        let devices = (cfSet as NSSet).allObjects.compactMap { obj -> IOHIDDevice? in
            let ref = obj as AnyObject
            return CFGetTypeID(ref) == IOHIDDeviceGetTypeID() ? (ref as! IOHIDDevice) : nil
        }
        guard let dev = devices.first else { return nil }

        let devOpen = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        guard devOpen == kIOReturnSuccess else { return nil }
        defer { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone)) }

        return body(dev)
    }

    private func sendFeature(_ dev: IOHIDDevice, _ payload: [UInt8]) -> Bool {
        let kr = payload.withUnsafeBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0, base, buf.count)
        }
        // Safe pacing interval to prevent ITE MCU USB FIFO overrun.
        usleep(20_000)
        return kr == kIOReturnSuccess
    }
}
