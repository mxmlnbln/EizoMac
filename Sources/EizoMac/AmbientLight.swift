import Foundation
import IOKit
import IOKit.hid

// MARK: - Private IOHIDEventSystem API for the built-in ambient light sensor

@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func IOHIDEventSystemClientSetMatching(_ client: AnyObject, _ matching: CFDictionary) -> Void

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func IOHIDEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValue(_ event: AnyObject, _ field: Int32) -> Double

/// Reads the Mac's ambient light sensor (MacBooks, iMacs). Returns nil on Macs without one (e.g. Mac mini).
final class AmbientLightSensor {
    private static let eventTypeALS: Int64 = 12
    private static let fieldLevel: Int32 = 12 << 16

    private let client: AnyObject?
    private let service: AnyObject?

    init() {
        guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else {
            self.client = nil; self.service = nil; return
        }
        let matching = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 4] as CFDictionary
        IOHIDEventSystemClientSetMatching(client, matching)
        let services = IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []
        self.client = client
        self.service = services.first
    }

    var isAvailable: Bool { lux() != nil }

    func lux() -> Double? {
        guard let service,
              let event = IOHIDServiceClientCopyEvent(service, Self.eventTypeALS, 0, 0)?.takeRetainedValue() else { return nil }
        return IOHIDEventGetFloatValue(event, Self.fieldLevel)
    }
}
