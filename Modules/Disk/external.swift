//
//  external.swift
//  Disk
//

import Cocoa
import Kit
import IOKit.storage

// A physical disk may back several APFS volumes and partitions. Registry IDs
// identify this attachment only and are never persisted or sent to Remote.
internal struct ExternalSSD {
    struct Device: Equatable {
        let id: UInt64
        let model: String
        let bsdName: String
        let capacity: Int64
        let port: Int?
    }
    
    struct PortPower {
        let volts: Double
        let amps: Double
        var watts: Double { self.volts * self.amps }
        
        init?(port: Int, read: (String) -> Double?) {
            guard (1...4).contains(port),
                  let volts = read("D\(port)JV"), (4...5.5).contains(volts),
                  let amps = read("D\(port)JI"), (0...5.5).contains(amps) else { return nil }
            
            self.volts = volts
            self.amps = amps
        }
    }
    
    let device: Device
    let read: Int64?
    let write: Int64?
    let power: PortPower?
    var volumes: [String: String] = [:]
    var smart: smart_t?
    
    enum Field: String {
        case read, write, capacity, temperature, lifetimeRead, lifetimeWrite, power
    }
    
    func formatted(_ field: Field) -> String {
        switch field {
        case .read, .write:
            guard let rate = field == .read ? self.read : self.write else { return "—" }
            let base = DataSizeBase(rawValue: Store.shared.string(key: "Disk_base", defaultValue: "byte")) ?? .byte
            let unit = networkSpeedUnit(from: Store.shared.string(key: "Disk_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
            return Units(bytes: rate).getReadableSpeed(base: base, unit: unit)
        case .capacity:
            return DiskSize(self.device.capacity).getReadableMemory()
        case .temperature:
            guard let degrees = self.smart?.temperature, degrees > 0 else { return "—" }
            return temperature(Double(degrees))
        case .lifetimeRead, .lifetimeWrite:
            guard let smart = self.smart else { return "—" }
            let bytes = field == .lifetimeRead ? smart.totalRead : smart.totalWritten
            return bytes > 0 ? Units(bytes: bytes).getReadableMemory() : "—"
        case .power:
            return self.power.map { String(format: "%.2f W", $0.watts) } ?? "—"
        }
    }
}

extension ExternalSSD.Device {
    static func resolve(driver: io_registry_entry_t, id: UInt64) -> Self? {
        var device: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(device) }
        guard let connection = self.property(device, kIOPropertyProtocolCharacteristicsKey) as? [String: Any],
              connection[kIOPropertyPhysicalInterconnectLocationKey] as? String == kIOPropertyExternalKey,
              let details = self.property(device, kIOPropertyDeviceCharacteristicsKey) as? [String: Any],
              details[kIOPropertyMediumTypeKey] as? String == kIOPropertyMediumTypeSolidStateKey || IOObjectConformsTo(device, "IONVMeBlockStorageDevice") != 0 else { return nil }
        
        var media: io_registry_entry_t = 0
        guard IORegistryEntryGetChildEntry(driver, kIOServicePlane, &media) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(media) }
        guard self.property(media, kIOMediaWholeKey) as? Bool == true,
              let name = self.property(media, kIOBSDNameKey) as? String,
              let size = self.property(media, kIOMediaSizeKey) as? Int64, size > 0 else { return nil }
        
        let model = (details[kIOPropertyProductNameKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(id: id, model: model.isEmpty ? name : model, bsdName: name, capacity: size, port: self.usbPort(device))
    }
    
    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    
    // The M5 Max Studio exposes the rear USB-C ports as D1...D4 on the SMC.
    // Match the PCIe tunnel's GUID to its active USB4 transport. A bus index or
    // a disk number alone is not a reliable way to select a power sensor.
    private static func usbPort(_ device: io_registry_entry_t) -> Int? {
        guard SystemKit.shared.device.model.id == "Mac17,14" else { return nil }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let key = "Tunnel Endpoint GUID" as CFString
        guard let data = IORegistryEntrySearchCFProperty(device, kIOServicePlane, key, kCFAllocatorDefault, options) as? Data,
              data.count == 8 else { return nil }
        
        let guid = data.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var iterator: io_iterator_t = 0
        guard guid != 0, IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateCIO"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var match: Int?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard self.property(entry, "UID") as? UInt64 == guid,
                  self.property(entry, "Active") as? Bool == true,
                  self.property(entry, "ParentBuiltInPortTypeDescription") as? String == "USB-C",
                  let port = self.property(entry, "ParentBuiltInPortNumber") as? Int else { continue }
            guard match == nil, (1...4).contains(port) else { return nil }
            match = port
        }
        return IOIteratorIsValid(iterator) != 0 ? match : nil
    }
}

extension Disks {
    func externalReadings(smart: Disks?) -> [ExternalSSD] {
        self.externalSSDs.values.map { sample in
            var reading = sample
            reading.smart = smart?.smartByDriver[sample.device.id]
            return reading
        }.sorted { $0.device.bsdName.localizedStandardCompare($1.device.bsdName) == .orderedAscending }
    }
}

// Both the menu and the Disk preview present one row per physical SSD.
internal final class ExternalSSDSection: NSStackView {
    private var rows: [ExternalSSDRow] = []
    private var devices: [ExternalSSD.Device] = []
    
    init(popup: Bool) {
        super.init(frame: .zero)
        self.orientation = .vertical
        self.alignment = .width
        self.spacing = Constants.Popup.margins
        self.isHidden = true
        if popup {
            self.addArrangedSubview(SeparatorView(label: localizedString("External SSDs")))
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @discardableResult
    func update(_ samples: [ExternalSSD]) -> Bool {
        let devices = samples.map { $0.device }
        let changed = devices != self.devices
        if changed {
            self.rows.forEach { $0.removeFromSuperview() }
            self.rows = samples.map { ExternalSSDRow(device: $0.device) }
            self.rows.forEach { self.addArrangedSubview($0) }
            self.devices = devices
            self.isHidden = samples.isEmpty
        }
        for (row, sample) in zip(self.rows, samples) {
            row.update(sample)
        }
        return changed
    }
}

private final class ExternalSSDRow: NSStackView {
    private let volumes = LabelField("", size: 11)
    private let temperature = ValueField("—", size: 12)
    private let read = ValueField("—")
    private let write = ValueField("—")
    private let totalRead = ValueField("—")
    private let totalWrite = ValueField("—")
    private let electrical = LabelField("", size: 11)
    private let power = ValueField("—")
    
    init(device: ExternalSSD.Device) {
        super.init(frame: .zero)
        self.orientation = .vertical
        self.alignment = .width
        self.spacing = 4
        let margin = Constants.Popup.margins
        self.edgeInsets = NSEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        self.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.06).cgColor
        
        let model = ValueField(device.model, size: 12)
        model.alignment = .natural
        model.lineBreakMode = .byTruncatingTail
        model.toolTip = "\(device.model) · \(device.bsdName)"
        model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let capacity = LabelField(DiskSize(device.capacity).getReadableMemory(), size: 11)
        capacity.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.addArrangedSubview(model)
        self.volumes.lineBreakMode = .byTruncatingTail
        self.volumes.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.temperature.toolTip = localizedString("Temperature")
        self.addArrangedSubview(self.line([self.volumes, NSView(), capacity, self.temperature]))
        
        let grid = NSGridView(views: [
            [NSView(), LabelField(localizedString("Read"), size: 11), LabelField(localizedString("Write"), size: 11)],
            [LabelField(localizedString("Speed"), size: 11), self.read, self.write],
            [LabelField(localizedString("Lifetime"), size: 11), self.totalRead, self.totalWrite]
        ])
        grid.rowSpacing = 3
        grid.columnSpacing = 6
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .trailing
        grid.column(at: 2).xPlacement = .trailing
        grid.column(at: 1).width = 86
        grid.column(at: 2).width = 86
        self.addArrangedSubview(grid)
        
        for field in [self.read, self.write, self.totalRead, self.totalWrite, self.temperature, self.power] {
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        if let port = device.port {
            let label = LabelField("USB-C \(port)", size: 11)
            let row = self.line([label, NSView(), self.electrical, self.power])
            row.toolTip = localizedString("USB-C port power")
            self.power.setAccessibilityLabel(row.toolTip)
            self.addArrangedSubview(row)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func line(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .centerY
        row.spacing = 6
        return row
    }
    
    func update(_ sample: ExternalSSD) {
        let names = sample.volumes.values.sorted().joined(separator: " · ")
        self.volumes.stringValue = names
        self.volumes.toolTip = names
        self.temperature.stringValue = sample.formatted(.temperature)
        self.read.stringValue = sample.formatted(.read)
        self.write.stringValue = sample.formatted(.write)
        self.totalRead.stringValue = sample.formatted(.lifetimeRead)
        self.totalWrite.stringValue = sample.formatted(.lifetimeWrite)
        self.electrical.stringValue = sample.power.map { String(format: "%.2f V × %.3f A", $0.volts, $0.amps) } ?? ""
        self.power.stringValue = sample.formatted(.power)
    }
}
