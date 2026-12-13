import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

/// Discovers UVC-compliant USB cameras using IOKit matching and IOUSBHost.
enum UVCDeviceDiscovery {

    private struct ReuseKey: Hashable {
        let registryEntryID: UInt64
        let vcInterfaceNumber: UInt8
    }

    private struct ParentDeviceMetadata {
        let name: String
        let locationID: UInt32
        let vendorID: UInt16
        let productID: UInt16
        let serialNumber: String?
        let configData: Data?
    }

    /// Finds all USB Video Control interfaces and returns UVCDevice instances.
    /// Existing open `UVCDevice` handles matching the same IOKit registry entry and VC interface
    /// are reused to avoid tearing down and reopening unchanged USB connections.
    static func discoverDevices(reusing existing: [UVCDevice] = []) -> [UVCDevice] {
        var devices: [UVCDevice] = []
        var reusableByKey: [ReuseKey: UVCDevice] = [:]
        reusableByKey.reserveCapacity(existing.count)
        for device in existing where device.registryEntryID != 0 {
            reusableByKey[ReuseKey(registryEntryID: device.registryEntryID,
                                   vcInterfaceNumber: device.vcInterfaceNumber)] = device
        }
        var parentMetadataCache: [UInt64: ParentDeviceMetadata] = [:]

        let matching = IOUSBHostInterface.__createMatchingDictionary(
            withVendorID: nil,
            productID: nil,
            bcdDevice: nil,
            interfaceNumber: nil,
            configurationValue: nil,
            interfaceClass: NSNumber(value: CC_VIDEO),
            interfaceSubclass: NSNumber(value: SC_VIDEOCONTROL),
            interfaceProtocol: nil,
            speed: nil,
            productIDArray: nil
        )

        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching.takeRetainedValue(), &iterator)

        guard kr == KERN_SUCCESS else {
            #if DEBUG
            print("[UVC Discovery] IOServiceGetMatchingServices failed: \(kr)")
            #endif
            return devices
        }

        defer { IOObjectRelease(iterator) }

        var count = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            count += 1
            if let device = createOrReuseDevice(
                from: service,
                reusableByKey: &reusableByKey,
                parentMetadataCache: &parentMetadataCache
            ) {
                devices.append(device)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }

        #if DEBUG
        print("[UVC Discovery] Found \(count) VC interface(s), active \(devices.count) UVCDevice(s)")
        #endif
        return devices
    }

    // MARK: - Device Creation

    private static func createOrReuseDevice(
        from interfaceService: io_service_t,
        reusableByKey: inout [ReuseKey: UVCDevice],
        parentMetadataCache: inout [UInt64: ParentDeviceMetadata]
    ) -> UVCDevice? {
        let vcInterfaceNumber = interfaceNumber(from: interfaceService)

        // Walk up to find the USB device IOKit service
        guard let deviceService = findDeviceService(from: interfaceService) else {
            #if DEBUG
            print("[UVC Discovery]   Could not find parent device service")
            #endif
            return nil
        }
        defer { IOObjectRelease(deviceService) }

        var entryID: UInt64 = 0
        let hasEntryID = IORegistryEntryGetRegistryEntryID(deviceService, &entryID) == KERN_SUCCESS

        if hasEntryID, let reused = reusableByKey.removeValue(
            forKey: ReuseKey(registryEntryID: entryID, vcInterfaceNumber: vcInterfaceNumber)
        ) {
            return reused
        }

        // Open without capturing the physical USB device. `.deviceCapture` would
        // terminate the camera's AVFoundation/USB drivers and can trigger a
        // disconnect/reconnect loop while the live preview is running.
        let hostDevice: IOUSBHostDevice
        do {
            hostDevice = try IOUSBHostDevice(
                __ioService: deviceService,
                options: [],
                queue: nil,
                interestHandler: nil
            )
        } catch {
            #if DEBUG
            print("[UVC Discovery]   IOUSBHostDevice (no capture) failed: \(error)")
            #endif
            return nil
        }

        let metadata: ParentDeviceMetadata
        if hasEntryID, let cached = parentMetadataCache[entryID] {
            metadata = cached
        } else {
            // Fetch all registry properties for the USB device node in a single IOKit IPC call.
            let props = registryProperties(deviceService)
            let name = (props?["USB Product Name"] as? String)
                ?? (props?[kUSBProductString] as? String)
                ?? "Unknown Camera"
            let locationID = UInt32((props?[kUSBDevicePropertyLocationID] as? NSNumber)?.intValue ?? 0)
            let vendorID   = UInt16((props?[kUSBVendorID] as? NSNumber)?.intValue ?? 0)
            let productID  = UInt16((props?[kUSBProductID] as? NSNumber)?.intValue ?? 0)
            let serialNumber = props?["USB Serial Number"] as? String

            // Read configuration descriptor once per physical USB device.
            var configData: Data?
            if let ptr = hostDevice.configurationDescriptor {
                let totalLength = Int(ptr.pointee.wTotalLength.littleEndian)
                if totalLength > 0 {
                    configData = Data(bytes: ptr, count: totalLength)
                }
            }
            if configData == nil {
                configData = configDescriptorFromRegistry(interfaceService)
            }

            metadata = ParentDeviceMetadata(
                name: name,
                locationID: locationID,
                vendorID: vendorID,
                productID: productID,
                serialNumber: serialNumber,
                configData: configData
            )
            if hasEntryID {
                parentMetadataCache[entryID] = metadata
            }
        }

        let device = UVCDevice(
            hostDevice: hostDevice,
            vcInterfaceNumber: vcInterfaceNumber,
            name: metadata.name,
            locationID: metadata.locationID,
            vendorID: metadata.vendorID,
            productID: metadata.productID,
            serialNumber: metadata.serialNumber,
            registryEntryID: hasEntryID ? entryID : 0
        )

        if let data = metadata.configData {
            let info = UVCDescriptorParser.parse(configurationDescriptor: data, targetVCInterface: vcInterfaceNumber)
            device.configure(
                processingUnitID: info.processingUnitID,
                cameraTerminalID: info.cameraTerminalID,
                supportedPUControls: info.puControlsBitmask,
                supportedCTControls: info.ctControlsBitmask
            )
        }

        return device
    }

    // MARK: - Device Service Lookup

    /// Walks up the IOKit service tree from an interface service to find the USB device node.
    ///
    /// Rather than matching specific class names (which vary across macOS versions and USB
    /// controller types such as Thunderbolt-attached hubs), this checks for the presence of
    /// USB device properties (VendorID + ProductID). The first ancestor that has both is the
    /// camera's USB device node regardless of what the IOKit class is called.
    private static func findDeviceService(from service: io_service_t) -> io_service_t? {
        var current: io_object_t = service
        IOObjectRetain(current)

        // Walk up to 8 levels. Devices behind a monitor hub sit 1–2 levels above the interface.
        for _ in 0..<8 {
            var parent: io_object_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
                IOObjectRelease(current)
                return nil
            }
            IOObjectRelease(current)
            current = parent

            // Accept any node that exposes VendorID + ProductID — that identifies the USB device
            // node independent of the exact IOKit class name used by this macOS version.
            if registryInt(current, key: kUSBVendorID) != nil &&
               registryInt(current, key: kUSBProductID) != nil {
                return current  // caller takes ownership
            }
        }

        IOObjectRelease(current)
        return nil
    }

    // MARK: - Config Descriptor Fallback

    /// Try to read configuration descriptor from IOKit registry properties.
    /// Walks up several levels because the property may live on the device node,
    /// which could be one or two hops above the interface node.
    private static func configDescriptorFromRegistry(_ interfaceService: io_service_t) -> Data? {
        let keys = ["USB Configuration Descriptor", "ConfigurationDescriptor", "Device Descriptor"]

        var current: io_object_t = interfaceService
        IOObjectRetain(current)

        defer { IOObjectRelease(current) }

        for _ in 0..<4 {
            for key in keys {
                if let prop = IORegistryEntryCreateCFProperty(current, key as CFString, kCFAllocatorDefault, 0) {
                    let val = prop.takeRetainedValue()
                    if let data = val as? Data, data.count > 4 {
                        return data
                    }
                }
            }

            var parent: io_object_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(current)
            current = parent
        }

        return nil
    }

    // MARK: - IOKit Registry Helpers

    private static func registryProperties(_ entry: io_object_t) -> [String: Any]? {
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = properties?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return dict
    }

    private static func interfaceNumber(from service: io_service_t) -> UInt8 {
        guard let prop = IORegistryEntryCreateCFProperty(
            service, kUSBInterfaceNumber as CFString, kCFAllocatorDefault, 0
        ) else { return 0 }
        return UInt8((prop.takeRetainedValue() as? NSNumber)?.intValue ?? 0)
    }

    private static func registryInt(_ entry: io_object_t, key: String) -> Int? {
        guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0) else {
            return nil
        }
        return (prop.takeRetainedValue() as? NSNumber)?.intValue
    }
}
