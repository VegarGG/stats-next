//
//  Disk.swift
//  Tests
//
//  Created by Serhiy Mytrovtsiy on 11/10/2026.
//  Using Swift 6.0.
//  Running on macOS 27.0.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import XCTest

@testable import Disk

class DiskTests: XCTestCase {
    func testDiskCounterValidation() {
        for value: Any? in [nil, "123", NSNumber(value: true), NSNumber(value: -1), NSNumber(value: 1.5), NSNumber(value: Double.nan), NSNumber(value: Double.infinity)] {
            let activity = ActivityReader.activity(value, previous: 0, elapsed: 1)
            XCTAssertNil(activity.bytes)
            XCTAssertEqual(activity.rate, 0)
        }
        XCTAssertEqual(ActivityReader.activity(NSNumber(value: UInt64.max), previous: nil, elapsed: 1).bytes, UInt64.max)
    }
    
    func testDiskRatesUseElapsedTimeAndAcceptZeroBaseline() {
        let first = ActivityReader.activity(NSNumber(value: 0), previous: nil, elapsed: 0)
        XCTAssertEqual(first.bytes, 0)
        let second = ActivityReader.activity(NSNumber(value: 5_000), previous: first.bytes, elapsed: 2.5)
        XCTAssertEqual(second.rate, 2_000)
        XCTAssertEqual(second.bytes, 5_000)
    }
    
    func testDiskIdleZeroIsValid() {
        let activity = ActivityReader.activity(NSNumber(value: 0), previous: 0, elapsed: 1)
        XCTAssertEqual(activity.rate, 0)
    }
    
    func testDiskCounterFailureRecoversIndependently() {
        let failed = ActivityReader.activity(nil, previous: 100, elapsed: 1)
        let write = ActivityReader.activity(NSNumber(value: 200), previous: 100, elapsed: 1)
        XCTAssertEqual(write.rate, 100)
        
        let recovering = ActivityReader.activity(NSNumber(value: 1_000), previous: failed.bytes, elapsed: 1)
        XCTAssertEqual(recovering.rate, 0)
        let recovered = ActivityReader.activity(NSNumber(value: 1_100), previous: recovering.bytes, elapsed: 1)
        XCTAssertEqual(recovered.rate, 100)
    }
    
    func testDiskCounterRegressionRebaselines() {
        let reset = ActivityReader.activity(NSNumber(value: 50), previous: 1_000, elapsed: 1)
        XCTAssertEqual(reset.rate, 0)
        let activity = ActivityReader.activity(NSNumber(value: 100), previous: reset.bytes, elapsed: 1)
        XCTAssertEqual(activity.rate, 50)
    }
    
    func testDiskInvalidElapsedTimeRebaselines() {
        for elapsed in [0, -1, Double.nan, Double.infinity] {
            let activity = ActivityReader.activity(NSNumber(value: 200), previous: 100, elapsed: elapsed)
            XCTAssertEqual(activity.bytes, 200)
            XCTAssertEqual(activity.rate, 0)
        }
    }
    
    func testDiskNewDriverStartsWithBaseline() {
        let activity = ActivityReader.activity(NSNumber(value: 10_000), previous: nil, elapsed: 1)
        XCTAssertEqual(activity.rate, 0)
    }
    
    func testDiskLargeCountersDoNotOverflow() {
        let read = ActivityReader.activity(NSNumber(value: UInt64.max), previous: UInt64.max - 100, elapsed: 0.000000001)
        let write = ActivityReader.activity(NSNumber(value: UInt64.max), previous: 0, elapsed: 0.000000001)
        XCTAssertEqual(read.rate, 100_000_000_000)
        XCTAssertEqual(write.rate, Int64.max)
    }
    
    func testDiskOldCachedDriveIgnoresRegistryHandle() throws {
        let data = try JSONEncoder().encode(drive(uuid: "volume", BSDName: "disk10s1"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["parent"] = 123
        let decoded = try JSONDecoder().decode(drive.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.uuid, "volume")
        XCTAssertEqual(decoded.BSDName, "disk10s1")
    }
    
    func testPortPowerUsesLiveCurrentAndVoltageFromOnePort() throws {
        let sensors = ["D2JV": 5.2, "D2JI": 0.625, "D2Ji": 3000, "D1JI": 1]
        let power = try XCTUnwrap(ExternalSSD.PortPower(port: 2) { sensors[$0] })
        XCTAssertEqual(power.watts, 3.25, accuracy: 0.001)
        XCTAssertNil(ExternalSSD.PortPower(port: 1) { sensors[$0] })
        XCTAssertNil(ExternalSSD.PortPower(port: 5) { _ in 5.0 })
        for value in [-1, 3000, Double.nan, Double.infinity] {
            XCTAssertNil(ExternalSSD.PortPower(port: 2) { $0 == "D2JV" ? 5.2 : value })
        }
    }
    
    func testExternalReadingsMatchAttachmentsAndDoNotPersist() throws {
        let activity = Disks()
        let health = Disks()
        let device = ExternalSSD.Device(id: 42, model: "NVMe", bsdName: "disk4", capacity: 750_000_000_000, port: nil)
        activity.externalSSDs[42] = ExternalSSD(device: device, read: 1024, write: 0, power: nil, volumes: ["a": "A", "b": "B"])
        health.smartByDriver[41] = smart_t(temperature: 67, totalRead: 9000)
        let fresh = try XCTUnwrap(activity.externalReadings(smart: health).first)
        XCTAssertNil(fresh.smart)
        XCTAssertEqual(fresh.formatted(.temperature), "—")
        XCTAssertEqual(fresh.formatted(.power), "—")
        XCTAssertEqual(fresh.formatted(.lifetimeRead), "—")
        
        health.smartByDriver[42] = smart_t(temperature: 43, totalRead: 5000, totalWritten: 7000)
        let readings = activity.externalReadings(smart: health)
        XCTAssertEqual(readings.count, 1)
        XCTAssertEqual(readings.first?.volumes.count, 2)
        XCTAssertEqual(readings.first?.read, 1024)
        XCTAssertEqual(readings.first?.smart?.temperature, 43)
        XCTAssertEqual(readings.first?.smart?.totalWritten, 7000)
        XCTAssertNil(activity.externalReadings(smart: nil).first?.smart)
        for source in [activity, health] {
            let decoded = try JSONDecoder().decode(Disks.self, from: JSONEncoder().encode(source))
            XCTAssertTrue(decoded.externalSSDs.isEmpty)
            XCTAssertTrue(decoded.smartByDriver.isEmpty)
        }
    }
    
    func testExternalTextSeparatesVolumeAndDeviceValues() {
        let volume = drive(uuid: "a", size: 100_000_000_000, free: 25_000_000_000)
        let device = ExternalSSD.Device(id: 42, model: "NVMe", bsdName: "disk4", capacity: 750_000_000_000, port: 2)
        let power = ExternalSSD.PortPower(port: 2) { $0 == "D2JV" ? 5.2 : 0.625 }
        let ssd = ExternalSSD(device: device, read: 2_000_000, write: nil, power: power)
        let template = "$capacity.total $percentage.free $ssd.capacity $ssd.power $ssd.write"
        XCTAssertEqual(volume.renderText(template, ssd: ssd), "100.0 GB 25% 750.0 GB 3.25 W —")
        XCTAssertEqual(volume.renderText(template, ssd: nil), "100.0 GB 25% — — —")
        XCTAssertEqual(volume.renderText("$ssd.read $unknown", ssd: ssd), "\(ssd.formatted(.read)) $unknown")
    }
}
