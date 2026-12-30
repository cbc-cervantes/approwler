import Foundation

struct Speaker: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: Localized
    let avTransport: URL
    let rendering: URL
    let isSonos: Bool
}

// MARK: - Control UPnP

enum UPnP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        return URLSession(configuration: config)
    }()

    static func fetch(_ url: URL) async throws -> Data { try await session.data(from: url).0 }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func request(_ url: URL, _ service: String, _ action: String, _ args: [(String, String)]) -> URLRequest {
        let type = "urn:schemas-upnp-org:service:\(service):1"
        let body = args.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(type)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
        <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:\(action) xmlns:u="\(type)">\(body)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        return request
    }

    @discardableResult
    static func call(_ url: URL, _ service: String, _ action: String,
                     _ args: [(String, String)] = []) async throws -> [String: String] {
        let (data, response) = try await session.data(for: request(url, service, action, [("InstanceID", "0")] + args))
        let document = try? XMLDocument(data: data)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let code = text(document, "errorCode") ?? "?"
            Log.write("\(action) falló: UPnP \(code)")
            throw ApprowlerError("La bocina rechazó \(action) (error \(code))",
                                 "The speaker rejected \(action) (error \(code))")
        }
        var result: [String: String] = [:]
        for node in (try? document?.nodes(forXPath: "//*[local-name()='\(action)Response']/*")) ?? [] {
            if let name = node.localName { result[name] = node.stringValue }
        }
        return result
    }

    static func text(_ document: XMLNode?, _ name: String) -> String? {
        (try? document?.nodes(forXPath: ".//*[local-name()='\(name)']"))?.first?.stringValue
    }
}

extension Speaker {
    func play(_ url: String, title: String) async throws {
        let metadata = """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" \
        xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/"><item id="1" parentID="0" restricted="1">\
        <dc:title>\(UPnP.escape(title))</dc:title><upnp:class>object.item.audioItem.musicTrack</upnp:class>\
        <res protocolInfo="http-get:*:audio/wav:*">\(url)</res></item></DIDL-Lite>
        """
        try await UPnP.call(avTransport, "AVTransport", "SetAVTransportURI",
                            [("CurrentURI", url), ("CurrentURIMetaData", metadata)])
        try await UPnP.call(avTransport, "AVTransport", "Play", [("Speed", "1")])
    }

    func stop() async throws { try await UPnP.call(avTransport, "AVTransport", "Stop") }

    /// Para el cierre de la app, cuando ya no hay tiempo para tareas asíncronas.
    func stopBlocking() {
        let done = DispatchSemaphore(value: 0)
        let request = UPnP.request(avTransport, "AVTransport", "Stop", [("InstanceID", "0")])
        URLSession(configuration: .ephemeral).dataTask(with: request) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 2)
    }

    func transportState() async throws -> String {
        try await UPnP.call(avTransport, "AVTransport", "GetTransportInfo")["CurrentTransportState"] ?? ""
    }

    func currentURI() async throws -> String {
        try await UPnP.call(avTransport, "AVTransport", "GetMediaInfo")["CurrentURI"] ?? ""
    }

    func volume() async throws -> Double {
        let result = isSonos
            ? try await UPnP.call(rendering, "GroupRenderingControl", "GetGroupVolume")
            : try await UPnP.call(rendering, "RenderingControl", "GetVolume", [("Channel", "Master")])
        return Double(result["CurrentVolume"] ?? "") ?? 0
    }

    func setVolume(_ value: Int) async throws {
        if isSonos {
            try await UPnP.call(rendering, "GroupRenderingControl", "SnapshotGroupVolume")
            try await UPnP.call(rendering, "GroupRenderingControl", "SetGroupVolume", [("DesiredVolume", "\(value)")])
        } else {
            try await UPnP.call(rendering, "RenderingControl", "SetVolume",
                                [("Channel", "Master"), ("DesiredVolume", "\(value)")])
        }
    }

    /// Dirección de esta Mac en la red donde está la bocina.
    func localAddress() throws -> String {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(fd) }
        var remote = sockaddr_in()
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = UInt16(1400).bigEndian
        inet_pton(AF_INET, avTransport.host() ?? "", &remote.sin_addr)
        var local = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        } == 0 && withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        } == 0
        guard ok else { throw ApprowlerError("No hay conexión de red con la bocina", "No network connection to the speaker") }
        return String(cString: inet_ntoa(local.sin_addr))
    }
}

// MARK: - Búsqueda en la red

enum Discovery {
    static func find() async -> [Speaker] {
        let locations = await Task.detached { search() }.value
        var sonosHost: URL?
        var others: [Speaker] = []
        for location in locations {
            guard let data = try? await UPnP.fetch(location), let doc = try? XMLDocument(data: data) else { continue }
            if UPnP.text(doc, "manufacturer")?.contains("Sonos") == true {
                sonosHost = sonosHost ?? location
            } else if let speaker = generic(doc, location) {
                others.append(speaker)
            }
        }
        var found = others
        if let sonosHost { found += await sonosGroups(sonosHost) }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func generic(_ doc: XMLDocument, _ location: URL) -> Speaker? {
        func control(_ service: String) -> URL? {
            let nodes = try? doc.nodes(forXPath:
                "//*[local-name()='service'][*[local-name()='serviceType'][contains(.,':\(service):')]]")
            return UPnP.text(nodes?.first, "controlURL").flatMap { URL(string: $0, relativeTo: location)?.absoluteURL }
        }
        guard let av = control("AVTransport"), let rc = control("RenderingControl") else { return nil }
        return Speaker(id: UPnP.text(doc, "UDN") ?? location.absoluteString,
                       name: UPnP.text(doc, "friendlyName") ?? location.host() ?? "UPnP",
                       detail: Localized(same: UPnP.text(doc, "modelName") ?? "UPnP"),
                       avTransport: av, rendering: rc, isSonos: false)
    }

    /// En Sonos se reproduce por grupo, siempre a través de su coordinador.
    private static func sonosGroups(_ host: URL) async -> [Speaker] {
        guard let base = URL(string: "/ZoneGroupTopology/Control", relativeTo: host)?.absoluteURL,
              let state = try? await UPnP.call(base, "ZoneGroupTopology", "GetZoneGroupState")["ZoneGroupState"],
              let doc = try? XMLDocument(xmlString: state),
              let groups = try? doc.nodes(forXPath: "//ZoneGroup") as? [XMLElement] else { return [] }
        var speakers: [Speaker] = []
        for group in groups {
            let coordinator = group.attribute(forName: "Coordinator")?.stringValue
            let members = group.elements(forName: "ZoneGroupMember")
                .filter { $0.attribute(forName: "Invisible")?.stringValue != "1" }
            guard let main = members.first(where: { $0.attribute(forName: "UUID")?.stringValue == coordinator }),
                  let id = coordinator,
                  let location = main.attribute(forName: "Location")?.stringValue.flatMap(URL.init(string:)),
                  let av = URL(string: "/MediaRenderer/AVTransport/Control", relativeTo: location)?.absoluteURL,
                  let rc = URL(string: "/MediaRenderer/GroupRenderingControl/Control", relativeTo: location)?.absoluteURL
            else { continue }
            let names = members.compactMap { $0.attribute(forName: "ZoneName")?.stringValue }
            let model = (try? await UPnP.fetch(location)).flatMap { try? XMLDocument(data: $0) }
                .flatMap { UPnP.text($0, "modelName") }
            speakers.append(Speaker(id: id, name: names.joined(separator: " + "),
                                    detail: names.count > 1 ? Localized("Grupo Sonos", "Sonos group")
                                        : Localized(same: model ?? "Sonos"),
                                    avTransport: av, rendering: rc, isSonos: true))
        }
        return speakers
    }

    /// SSDP por todas las interfaces IPv4, para que una VPN no esconda las bocinas.
    private static func search() -> Set<URL> {
        var interfaces: [in_addr] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        getifaddrs(&list)
        defer { freeifaddrs(list) }
        var cursor = list
        while let item = cursor {
            let flags = Int32(item.pointee.ifa_flags)
            if let addr = item.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_MULTICAST != 0, flags & IFF_LOOPBACK == 0 {
                interfaces.append(addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr })
            }
            cursor = item.pointee.ifa_next
        }

        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(fd) }
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &target.sin_addr)
        var lastError: Int32 = 0
        for var interface in interfaces {
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &interface, socklen_t(MemoryLayout<in_addr>.size))
            for type in ["ZonePlayer", "MediaRenderer"] {
                let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\n"
                    + "MX: 2\r\nST: urn:schemas-upnp-org:device:\(type):1\r\n\r\n"
                for _ in 0..<2 {
                    let sent = withUnsafePointer(to: &target) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, message, message.utf8.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if sent < 0 { lastError = errno }
                }
            }
        }

        if lastError != 0 { Log.write("SSDP: error \(lastError) en alguna interfaz de red") }

        var locations: Set<URL> = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { continue }
            for line in String(decoding: buffer[0..<count], as: UTF8.self).components(separatedBy: "\r\n")
            where line.lowercased().hasPrefix("location:") {
                if let url = URL(string: line.dropFirst(9).trimmingCharacters(in: .whitespaces)) { locations.insert(url) }
            }
        }
        return locations
    }
}
