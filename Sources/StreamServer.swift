import Foundation
import Network

/// Servidor HTTP mínimo que ofrece un WAV sin fin a la bocina.
final class StreamServer {
    private let queue = DispatchQueue(label: "approwler.server", qos: .userInteractive)
    private let sampleRate: Int
    /// Ruta aleatoria: sin conocerla, nadie más en la red puede escuchar.
    let path = "/\(UUID().uuidString.lowercased()).wav"

    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var lastStall = Date.distantPast

    /// Cuánto audio cabe en el WAV antes de llegar al tamaño máximo del formato (unas 6 horas).
    var maximumDuration: TimeInterval { Double(UInt32.max) / Double(bytesPerSecond) }

    /// Indica si hace poco la bocina dejó de recibir audio, señal de una falla de red.
    func stalledRecently() -> Bool { queue.sync { Date().timeIntervalSince(lastStall) < 60 } }

    private final class Client {
        let connection: NWConnection
        var streaming = false
        var pending = 0
        init(_ connection: NWConnection) { self.connection = connection }
    }

    init(sampleRate: Double) { self.sampleRate = Int(sampleRate) }

    private var bytesPerSecond: Int { sampleRate * 4 }

    func start() async throws -> UInt16 {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let listener = try NWListener(using: NWParameters(tls: nil, tcp: options))
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            clients.values.forEach { $0.connection.cancel() }
            clients = [:]
        }
    }

    func send(_ data: Data) {
        queue.async { [self] in
            for client in clients.values where client.streaming {
                if client.pending > bytesPerSecond * 3 { lastStall = Date() }
                // Si la bocina deja de leer, se descarta audio en vez de acumular memoria.
                guard client.pending < bytesPerSecond * 8 else { continue }
                push(data, to: client)
            }
        }
    }

    private func push(_ data: Data, to client: Client) {
        client.pending += data.count
        client.connection.send(content: data, completion: .contentProcessed { [weak client] _ in
            client?.pending -= data.count
        })
    }

    private func accept(_ connection: NWConnection) {
        let client = Client(connection)
        let id = ObjectIdentifier(client)
        clients[id] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                if self?.clients.removeValue(forKey: id)?.streaming == true { Log.write("La bocina cerró el stream") }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client, Data())
    }

    private func receive(_ client: Client, _ buffer: Data) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if !client.streaming, buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(client, String(decoding: buffer, as: UTF8.self))
                buffer = Data()
            }
            if done || error != nil || buffer.count > 16384 { client.connection.cancel(); return }
            self.receive(client, buffer)
        }
    }

    private func respond(_ client: Client, _ request: String) {
        let parts = request.prefix { $0 != "\r\n" }.split(separator: " ")
        guard parts.count >= 2, parts[1] == path, parts[0] == "GET" || parts[0] == "HEAD" else {
            finish(client, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        }
        Log.write("La bocina pidió el stream (\(parts[0]))")
        let head = "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        guard parts[0] == "GET" else { finish(client, head); return }
        client.streaming = true
        // Segundo y medio de silencio inicial, como colchón contra cortes del WiFi.
        push(Data(head.utf8) + wavHeader() + Data(count: bytesPerSecond * 3 / 8 * 4), to: client)
    }

    private func finish(_ client: Client, _ response: String) {
        client.connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            client.connection.cancel()
        })
    }

    private func wavHeader() -> Data {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); u32(.max)
        data.append(contentsOf: "WAVEfmt ".utf8); u32(16)
        u16(1); u16(2); u32(UInt32(sampleRate)); u32(UInt32(bytesPerSecond)); u16(4); u16(16)
        data.append(contentsOf: "data".utf8); u32(.max - 36)
        return data
    }
}
