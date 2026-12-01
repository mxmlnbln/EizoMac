import Foundation
import IOKit

// MARK: - Private IOAVService API (Apple Silicon DDC/CI over I2C)

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ offset: UInt32,
                                _ outputBuffer: UnsafeMutableRawPointer, _ outputBufferSize: UInt32) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ dataAddress: UInt32,
                                 _ inputBuffer: UnsafeMutableRawPointer, _ inputBufferSize: UInt32) -> IOReturn

/// One external monitor reachable via DDC/CI.
final class DDCDisplay {
    static let chipAddress: UInt32 = 0x37
    static let dataAddress: UInt32 = 0x51
    static let vcpBrightness: UInt8 = 0x10

    let avService: CFTypeRef
    let registryID: UInt64
    let name: String
    /// Serial queue so writes to one monitor never overlap (DDC needs ~50 ms between commands).
    let queue: DispatchQueue

    private var pendingValue: Int?
    private var writing = false
    private let lock = NSLock()

    init(avService: CFTypeRef, registryID: UInt64, name: String) {
        self.avService = avService
        self.registryID = registryID
        self.name = name
        self.queue = DispatchQueue(label: "ddc.\(registryID)")
    }

    // MARK: Low-level

    @discardableResult
    func write(vcp: UInt8, value: UInt16) -> Bool {
        var packet: [UInt8] = [0x84, 0x03, vcp, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        packet[5] = packet[0..<5].reduce(UInt8(0x6E) ^ UInt8(Self.dataAddress), ^)
        var ok = false
        // Monitors occasionally drop a packet; sending twice is what most DDC tools do.
        for _ in 0..<2 {
            usleep(10_000)
            let r = packet.withUnsafeMutableBytes {
                IOAVServiceWriteI2C(avService, Self.chipAddress, Self.dataAddress, $0.baseAddress!, UInt32($0.count))
            }
            if r == kIOReturnSuccess { ok = true }
        }
        return ok
    }

    func read(vcp: UInt8) -> (current: Int, max: Int)? {
        for _ in 0..<4 {
            var request: [UInt8] = [0x82, 0x01, vcp, 0]
            request[3] = request[0..<3].reduce(UInt8(0x6E) ^ UInt8(Self.dataAddress), ^)
            let w = request.withUnsafeMutableBytes {
                IOAVServiceWriteI2C(avService, Self.chipAddress, Self.dataAddress, $0.baseAddress!, UInt32($0.count))
            }
            guard w == kIOReturnSuccess else { usleep(50_000); continue }
            usleep(60_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let r = reply.withUnsafeMutableBytes {
                IOAVServiceReadI2C(avService, Self.chipAddress, Self.dataAddress, $0.baseAddress!, UInt32($0.count))
            }
            // Reply: 6E 88 02 <result> <vcp> <type> <maxHi> <maxLo> <curHi> <curLo> <chk>
            if r == kIOReturnSuccess, reply[2] == 0x02, reply[3] == 0x00, reply[4] == vcp {
                let maxV = Int(reply[6]) << 8 | Int(reply[7])
                let cur = Int(reply[8]) << 8 | Int(reply[9])
                if maxV > 0 { return (cur, maxV) }
            }
            usleep(50_000)
        }
        return nil
    }

    // MARK: Coalesced brightness

    /// Queue a brightness change (0...100). Rapid calls are coalesced: only the newest value is sent.
    func setBrightness(_ value: Int) {
        lock.lock()
        pendingValue = max(0, min(100, value))
        let start = !writing
        writing = true
        lock.unlock()
        guard start else { return }
        queue.async { [weak self] in self?.drain() }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let v = pendingValue else { writing = false; lock.unlock(); return }
            pendingValue = nil
            lock.unlock()
            write(vcp: Self.vcpBrightness, value: UInt16(v))
            usleep(40_000)
        }
    }
}

enum DDC {
    /// Finds all external displays exposed as DCPAVServiceProxy (Apple Silicon).
    static func externalDisplays() -> [DDCDisplay] {
        var result: [DDCDisplay] = []
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var index = 1
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let location = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            guard location == "External",
                  let av = IOAVServiceCreateWithService(kCFAllocatorDefault, service)?.takeRetainedValue() else { continue }
            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &entryID)
            result.append(DDCDisplay(avService: av, registryID: entryID, name: "Monitor \(index)"))
            index += 1
        }
        return result
    }
}

extension DDCDisplay: BrightnessTarget {
    func setBrightness(_ percent: Double) { setBrightness(Int(percent.rounded())) }
}
