//
//  SSDPDiscoveryProtocol.swift
//
//  Copyright (c) 2023 Katoemba Software, (https://rigelian.net/)
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//
//  Created by Berrie Kremers on 03/03/2022.
//


import Foundation
import os.log

public enum UPnPError: Error {
    case alreadyConnected
    case networkingError(String)
}

enum SSDPMessageType: String {
    case searchResponse
    case availableNotification
    case updateNotification
    case unavailableNotification
}

class SSDPDiscovery: NSObject {
    let multicastGroupAddress = "239.255.255.250"
    let multicastUDPPort: UInt16 = 1900
    var types = [String]()

    func searchRequestData(forType type: String) -> Data? {
        ["M-SEARCH * HTTP/1.1",
         "HOST: \(multicastGroupAddress):\(multicastUDPPort)",
         "MAN: \"ssdp:discover\"",
         "ST: \(type)",
         "MX: 1",
         "USER-AGENT: \(UserAgentGenerator().UAString)\r\n\r\n"].joined(separator: "\r\n").data(using: .utf8)
    }

    func handleSSDPMessage(_ messageType: SSDPMessageType, headers: [String: String]) {
        guard let device = device(from: headers, isByebye: messageType == .unavailableNotification) else { return }
        if messageType == .unavailableNotification {
            Task {
                await UPnPRegistry.shared.remove(device)
            }
        }
        else {
            Task {
                await UPnPRegistry.shared.add(device)
            }
        }
    }

    /// The device a message is about, when it is one of the types searched for (or any byebye matching a known UUID).
    func device(from headers: [String: String], isByebye: Bool = false) -> UPnPDevice? {
        guard let usnRawValue = headers["usn"] else { return nil }
        let usnComponents = usnRawValue.components(separatedBy: "::")
        guard let uuid = usnComponents.first, !uuid.isEmpty,
              let locationString = headers["location"],
              let locationURL = URL(string: locationString),
              /// NT = Notification Type - SSDP discovered from device advertisements
              /// ST = Search Target - SSDP discovered as a result of using M-SEARCH requests
              let ssdpType = (headers["st"] ?? headers["nt"]) else { return nil }

        // For alive/search responses, strictly filter by requested types.
        // For ssdp:byebye, devices often only send NT: upnp:rootdevice or NT: uuid:... on power-off,
        // so allow any NT and let UPnPRegistry match by UUID/ID.
        if !isByebye {
            guard types.contains(ssdpType) else { return nil }
        }

        let deviceId = usnComponents.count >= 2 ? usnComponents[1] : ssdpType
        return UPnPDevice(uuid: uuid, deviceId: deviceId, deviceType: ssdpType, url: locationURL, lastSeen: Date())
    }

    func processData(_ data: Data) {
        if let message = String(data: data, encoding: .utf8) {
            var httpMethodLine: String?
            var headers = [String: String]()

            message.enumerateLines(invoking: { (line, stop) -> () in
                if httpMethodLine == nil {
                    httpMethodLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let colonIndex = line.firstIndex(of: ":") {
                    let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty {
                        headers[key] = value
                    }
                }
            })

            if let httpMethodLine = httpMethodLine {
                if httpMethodLine.uppercased().hasPrefix("NOTIFY") {
                    Logger.swiftUPnP.notice("SSDP raw NOTIFY: line='\(httpMethodLine, privacy: .public)', nts='\(headers["nts"] ?? "nil", privacy: .public)', nt='\(headers["nt"] ?? "nil", privacy: .public)', usn='\(headers["usn"] ?? "nil", privacy: .public)'")
                }

                let nts = headers["nts"]?.lowercased()
                switch (httpMethodLine, nts) {
                case (let line, _) where line.hasPrefix("HTTP/1.1 200") || line.hasPrefix("HTTP/1.0 200"):
                    handleSSDPMessage(.searchResponse, headers: headers)
                case (let line, .some("ssdp:alive")) where line.uppercased().hasPrefix("NOTIFY "):
                    handleSSDPMessage(.availableNotification, headers: headers)
                case (let line, .some("ssdp:update")) where line.uppercased().hasPrefix("NOTIFY "):
                    handleSSDPMessage(.updateNotification, headers: headers)
                case (let line, .some("ssdp:byebye")) where line.uppercased().hasPrefix("NOTIFY "):
                    Logger.swiftUPnP.notice("SSDP byebye received: usn=\(headers["usn"] ?? "nil", privacy: .public), nt=\(headers["nt"] ?? "nil", privacy: .public)")
                    headers["location"] = "http://\(headers["host"] ?? "\(multicastGroupAddress):\(multicastUDPPort)")"
                    handleSSDPMessage(.unavailableNotification, headers: headers)
                default:
                    return
                }
            }
        }
    }
}
