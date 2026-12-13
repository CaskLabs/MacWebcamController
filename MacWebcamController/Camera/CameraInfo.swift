import Foundation

/// Information about a detected camera, combining AVFoundation metadata with the UVC device.
struct CameraInfo: Identifiable, Sendable, Equatable {
    static func == (lhs: CameraInfo, rhs: CameraInfo) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.manufacturer == rhs.manufacturer &&
        lhs.usbConnectionStatus == rhs.usbConnectionStatus &&
        lhs.uvcDevice?.identity == rhs.uvcDevice?.identity
    }

    let id: String          // AVCaptureDevice.uniqueID (persistent key for UserDefaults)
    let name: String        // User-facing device name
    let modelID: String     // Model identifier (may contain vendor:product)
    let manufacturer: String
    let deviceTypeName: String
    let transportTypeName: String
    let locationID: UInt32  // USB location ID for IOKit matching
    let vendorID: UInt16
    let productID: UInt16
    let usbConnectionStatus: USBConnectionStatus
    /// Optional pre-populated video formats (used by tests or cached metadata).
    let videoFormats: [CameraVideoFormat]
    /// The associated UVC device, nil if no IOKit match was found.
    let uvcDevice: (any CameraControlling)?

    init(
        id: String,
        name: String,
        modelID: String,
        manufacturer: String = "",
        deviceTypeName: String = "Unknown",
        transportTypeName: String = "Unknown",
        locationID: UInt32,
        vendorID: UInt16,
        productID: UInt16,
        usbConnectionStatus: USBConnectionStatus? = nil,
        videoFormats: [CameraVideoFormat] = [],
        uvcDevice: (any CameraControlling)?
    ) {
        self.id = id
        self.name = name
        self.modelID = modelID
        self.manufacturer = manufacturer
        self.deviceTypeName = deviceTypeName
        self.transportTypeName = transportTypeName
        self.locationID = locationID
        self.vendorID = vendorID
        self.productID = productID
        if let usbConnectionStatus {
            self.usbConnectionStatus = usbConnectionStatus
        } else if let uvcDevice {
            self.usbConnectionStatus = (uvcDevice.processingUnitID != 0 || uvcDevice.cameraTerminalID != 0)
                ? .connectedUVC
                : .connectedUVCIncompleteDescriptor
        } else {
            self.usbConnectionStatus = .uvcMatchMissing
        }
        self.videoFormats = videoFormats
        self.uvcDevice = uvcDevice
    }

    func withUVCDevice(
        _ device: (any CameraControlling)?,
        usbConnectionStatus: USBConnectionStatus? = nil
    ) -> CameraInfo {
        CameraInfo(
            id: id,
            name: name,
            modelID: modelID,
            manufacturer: manufacturer,
            deviceTypeName: deviceTypeName,
            transportTypeName: transportTypeName,
            locationID: locationID,
            vendorID: vendorID,
            productID: productID,
            usbConnectionStatus: usbConnectionStatus,
            videoFormats: videoFormats,
            uvcDevice: device
        )
    }

    /// Best-available USB Vendor ID (prefers IOKit UVC device when non-zero).
    var resolvedVendorID: UInt16 {
        if let uvcVendor = uvcDevice?.vendorID, uvcVendor != 0 {
            return uvcVendor
        }
        return vendorID
    }

    /// Best-available USB Product ID (prefers IOKit UVC device when non-zero).
    var resolvedProductID: UInt16 {
        if let uvcProduct = uvcDevice?.productID, uvcProduct != 0 {
            return uvcProduct
        }
        return productID
    }

    /// Best-available manufacturer name (prefers IOKit USB vendor string, falls back to AVFoundation).
    var resolvedManufacturer: String? {
        if let usbVendor = uvcDevice?.manufacturerName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !usbVendor.isEmpty {
            return usbVendor
        }
        let avManufacturer = manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
        return avManufacturer.isEmpty ? nil : avManufacturer
    }
}
