//
//  SSDPDiscoveryTests.swift
//

import XCTest
@testable import SwiftUPnP

/// Records which devices the received messages are about, instead of handing them to the registry.
private final class RecordingDiscovery: SSDPDiscovery {
    var messages: [(SSDPMessageType, UPnPDevice?)] = []

    override func handleSSDPMessage(_ messageType: SSDPMessageType, headers: [String: String]) {
        messages.append((messageType, device(from: headers, isByebye: messageType == .unavailableNotification)))
    }
}

final class SSDPDiscoveryTests: XCTestCase {
    private let sourceType = "urn:av-openhome-org:device:Source:1"
    private let rendererType = "urn:schemas-upnp-org:device:MediaRenderer:1"
    private let uuid = "uuid:4c494e4e-0026-0f21-cc2c-01303402013f"
    private let usn = "uuid:4c494e4e-0026-0f21-cc2c-01303402013f::urn:av-openhome-org:device:Source:1"

    private func message(_ lines: [String]) -> Data {
        Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    func testAByebyeIsAboutTheDeviceThatLeaves() throws {
        let discovery = RecordingDiscovery()
        discovery.types = [sourceType]

        discovery.processData(message(["NOTIFY * HTTP/1.1",
                                       "HOST: 239.255.255.250:1900",
                                       "NT: \(sourceType)",
                                       "NTS: ssdp:byebye",
                                       "USN: \(usn)"]))

        let (type, device) = try XCTUnwrap(discovery.messages.first)
        XCTAssertEqual(type, .unavailableNotification)
        // The device is removed by its id/uuid; a byebye has no location, which must not make it unreadable.
        XCTAssertEqual(device?.id, "uuid:4c494e4e-0026-0f21-cc2c-01303402013f::urn:av-openhome-org:device:Source:1")
        XCTAssertEqual(device?.uuid, uuid)
    }

    func testAByebyeWithRootOrDifferentNTStillResolvesDeviceByUUID() throws {
        let discovery = RecordingDiscovery()
        discovery.types = [rendererType]

        // Renderers such as LG webOS often send ssdp:byebye only for upnp:rootdevice or service types on power-off.
        discovery.processData(message(["NOTIFY * HTTP/1.1",
                                       "HOST: 239.255.255.250:1900",
                                       "NT: upnp:rootdevice",
                                       "NTS: ssdp:byebye",
                                       "USN: \(uuid)::upnp:rootdevice"]))

        let (type, device) = try XCTUnwrap(discovery.messages.first)
        XCTAssertEqual(type, .unavailableNotification)
        XCTAssertEqual(device?.uuid, uuid)
    }

    func testAByebyeWithBareUUIDAndCompactHeadersIsParsed() throws {
        let discovery = RecordingDiscovery()
        discovery.types = [rendererType]

        discovery.processData(message(["NOTIFY * HTTP/1.1",
                                       "HOST:239.255.255.250:1900",
                                       "NT:\(uuid)",
                                       "NTS:ssdp:byebye",
                                       "USN:\(uuid)"]))

        let (type, device) = try XCTUnwrap(discovery.messages.first)
        XCTAssertEqual(type, .unavailableNotification)
        XCTAssertEqual(device?.uuid, uuid)
    }

    func testAnAliveIsAboutTheDeviceAtItsLocation() throws {
        let discovery = RecordingDiscovery()
        discovery.types = [sourceType]

        discovery.processData(message(["NOTIFY * HTTP/1.1",
                                       "HOST: 239.255.255.250:1900",
                                       "LOCATION: http://192.168.1.20:55178/Ds/device.xml",
                                       "NT: \(sourceType)",
                                       "NTS: ssdp:alive",
                                       "USN: \(usn)"]))

        let (type, device) = try XCTUnwrap(discovery.messages.first)
        XCTAssertEqual(type, .availableNotification)
        XCTAssertEqual(device?.url, URL(string: "http://192.168.1.20:55178/Ds/device.xml"))
    }

    func testAliveMessagesAboutOtherTypesAreIgnored() throws {
        let discovery = RecordingDiscovery()
        discovery.types = ["urn:schemas-upnp-org:device:MediaServer:1"]

        discovery.processData(message(["NOTIFY * HTTP/1.1",
                                       "HOST: 239.255.255.250:1900",
                                       "LOCATION: http://192.168.1.20:55178/Ds/device.xml",
                                       "NT: \(sourceType)",
                                       "NTS: ssdp:alive",
                                       "USN: \(usn)"]))

        XCTAssertNil(try XCTUnwrap(discovery.messages.first).1)
    }
}
