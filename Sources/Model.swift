import AppKit
import SwiftUI

struct SourceApp: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: NSImage
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor
final class Model: ObservableObject {
    enum Status: Equatable { case idle, connecting(String), playing(String), reconnecting(String) }

    @Published var apps: [SourceApp] = []
    @Published var speakers: [Speaker] = []
    @Published var volumes: [String: Double] = [:]
    @Published var status: Status = .idle
    @Published var searching = false
    @Published var error: Localized?
    @Published var language = Language.current {
        didSet {
            Language.current = language
            UserDefaults.standard.set(language.rawValue, forKey: "language")
        }
    }
    @Published var level: Float = 0
    @Published var sourceID: String {
        didSet {
            guard sourceID != oldValue else { return }
            UserDefaults.standard.set(sourceID, forKey: "source")
            followSource()
            // Cambiar de app a media reproducción reconecta con la nueva.
            if let speaker = activeSpeaker { connect(speaker) }
        }
    }

    let nowPlaying = NowPlaying()
    private var capture: AppCapture?
    private var activeSpeaker: Speaker?
    private var session: Task<Void, Never>?
    private var volumeTasks: [String: Task<Void, Never>] = [:]
    private var observers: [NSObjectProtocol] = []

    init() {
        sourceID = UserDefaults.standard.string(forKey: "source") ?? "com.apple.Music"
        refreshApps()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshApps() }
            })
        }
        Task {
            await search()
            // Reintenta mientras no haya bocinas, por ejemplo hasta que se acepte el permiso de red local.
            while speakers.isEmpty {
                try? await Task.sleep(for: .seconds(3))
                await search()
            }
        }
    }

    func refreshApps() {
        var seen: Set<String> = [Bundle.main.bundleIdentifier ?? ""]
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return SourceApp(id: id, name: app.localizedName ?? id, icon: app.icon ?? NSImage())
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        followSource()
    }

    private func followSource() {
        nowPlaying.follow(sourceID, running: apps.contains { $0.id == sourceID })
    }

    func search() async {
        guard !searching else { return }
        searching = true
        defer { searching = false }
        speakers = await Discovery.find()
        Log.write("Bocinas encontradas: \(speakers.count)")
        for speaker in speakers {
            if let volume = try? await speaker.volume() { volumes[speaker.id] = volume }
        }
    }

    func setVolume(_ value: Double, for speaker: Speaker) {
        volumes[speaker.id] = value
        volumeTasks[speaker.id]?.cancel()
        volumeTasks[speaker.id] = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            do {
                try await speaker.setVolume(Int(value))
            } catch {
                // Mover el control cancela el ajuste anterior; eso no es una falla.
                if !Task.isCancelled { self.error = Localized(error) }
            }
        }
    }

    // MARK: Conexión

    func toggle(_ speaker: Speaker) {
        if activeSpeaker?.id == speaker.id { disconnect() } else { connect(speaker) }
    }

    private func connect(_ speaker: Speaker) {
        disconnect(stopSpeaker: activeSpeaker?.id != speaker.id)
        error = nil
        guard let app = apps.first(where: { $0.id == sourceID }) else {
            error = Localized("Abre primero la app que quieres escuchar.", "First open the app you want to listen to.")
            return
        }
        activeSpeaker = speaker
        status = .connecting(speaker.id)
        session = Task { await run(app, speaker) }
    }

    func disconnect(stopSpeaker: Bool = true) {
        session?.cancel()
        session = nil
        if stopSpeaker, let speaker = activeSpeaker { Task { try? await speaker.stop() } }
        release()
    }

    private func release() {
        capture?.stop()
        capture = nil
        activeSpeaker = nil
        status = .idle
        level = 0
    }

    private struct Taken: DescribedError {
        let text = Localized("La bocina se detuvo o empezó a reproducir otra cosa.",
                             "The speaker stopped or started playing something else.")
    }

    /// Corte que se puede recuperar solo: falla de red, reposo de la Mac o fin del stream.
    private struct Dropped: DescribedError {
        let text: Localized
        var needsCapture = false
        var slept = false
    }

    /// Mantiene la sesión: transmite y, si se corta por una falla, vuelve a conectar.
    /// La captura sigue activa mientras tanto para que la música no salga de golpe por la Mac.
    private func run(_ app: SourceApp, _ target: Speaker) async {
        var speaker = target
        let relay = Relay()
        var pendingLevel: Float = 0
        var lastUpdate = Date.distantPast
        let capture = AppCapture(bundleID: app.id) { [weak self] data, peak in
            relay.server?.send(data)
            pendingLevel = max(pendingLevel, peak)
            guard Date().timeIntervalSince(lastUpdate) > 0.08 else { return }
            lastUpdate = Date()
            let value = pendingLevel
            pendingLevel = 0
            Task { @MainActor in if self?.capture != nil { self?.level = value } }
        }
        self.capture = capture

        var hasPlayed = false
        var rebuild = false
        var attempt = 0
        var outage: Date?
        do {
            try capture.start()
            while true {
                do {
                    if rebuild { try capture.restart(); rebuild = false }
                    try await stream(app, speaker, capture, relay) { hasPlayed = true; attempt = 0; outage = nil }
                } catch {
                    try Task.checkCancellation()
                    guard hasPlayed, !(error is Taken) else { throw error }
                    Log.write("Se cortó: \(error.localizedDescription) Reconectando…")
                    status = .reconnecting(speaker.id)
                    if let dropped = error as? Dropped {
                        rebuild = rebuild || dropped.needsCapture
                        // La Mac despierta a ratos con la pantalla apagada; ahí no se toca la bocina.
                        while dropped.slept, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
                            try await Task.sleep(for: .seconds(2))
                        }
                    }
                    let start = outage ?? Date()
                    outage = start
                    guard Date().timeIntervalSince(start) < 300 else {
                        throw ApprowlerError("No pude reconectar con la bocina después de 5 minutos.",
                                             "Couldn't reconnect to the speaker after 5 minutes.")
                    }
                    attempt += 1
                    try await Task.sleep(for: .seconds(min(attempt * 2, 10)))
                    // La bocina pudo cambiar de dirección al reiniciarse el router.
                    if attempt >= 3, let moved = await Discovery.find().first(where: { $0.id == speaker.id }) {
                        try Task.checkCancellation()
                        speaker = moved
                        activeSpeaker = moved
                        speakers = speakers.map { $0.id == moved.id ? moved : $0 }
                    }
                    // Si mientras tanto alguien puso otra cosa, no se le quita la bocina.
                    if let state = try? await speaker.transportState(), state == "PLAYING",
                       let uri = try? await speaker.currentURI(), uri != relay.url { throw Taken() }
                    try Task.checkCancellation()
                }
            }
        } catch {
            // Si se canceló, `disconnect` ya liberó todo y quizá hay otra sesión en marcha.
            guard !Task.isCancelled else { return }
            Log.write("Sesión terminada: \(error.localizedDescription)")
            self.error = Localized(error)
            release()
            if !(error is Taken) { try? await speaker.stop() }
        }
    }

    private func stream(_ app: SourceApp, _ speaker: Speaker, _ capture: AppCapture, _ relay: Relay,
                        onPlaying: () -> Void) async throws {
        let server = StreamServer(sampleRate: capture.sampleRate)
        relay.server = server
        defer {
            relay.server = nil
            server.stop()
        }
        let port = try await server.start()
        try Task.checkCancellation()
        let url = "http://\(try speaker.localAddress()):\(port)\(server.path)"
        relay.url = url
        try await speaker.play(url, title: "\(app.name) (Approwler)")
        try Task.checkCancellation()
        try await monitor(speaker, url, capture, server, onPlaying)
    }

    /// Vigila la bocina. Distingue entre un corte (se reconecta) y que alguien la detenga
    /// o la use desde otra app (la Mac recupera su sonido).
    private func monitor(_ speaker: Speaker, _ url: String, _ capture: AppCapture, _ server: StreamServer,
                         _ onPlaying: () -> Void) async throws {
        let started = Date()
        var playing = false
        var failures = 0
        var lastFailure = Date.distantPast
        var lastTick = Date()
        while true {
            try await Task.sleep(for: .seconds(playing ? 2 : 0.5))
            // Un hueco tan largo entre revisiones significa que la Mac estuvo en reposo.
            guard Date().timeIntervalSince(lastTick) < 25 else {
                throw Dropped(text: Localized("La Mac estuvo en reposo.", "The Mac was asleep."),
                              needsCapture: true, slept: true)
            }
            lastTick = Date()
            do { try capture.refreshIfNeeded() } catch {
                throw Dropped(text: Localized(error), needsCapture: true)
            }
            do {
                let state = try await speaker.transportState()
                let uri = try await speaker.currentURI()
                try Task.checkCancellation()
                failures = 0
                if uri != url, playing || state == "PLAYING" {
                    // Una bocina que se reinició queda detenida y sin nada cargado.
                    if uri.isEmpty, state != "PLAYING" { throw Dropped(text: Localized("La bocina se reinició.", "The speaker restarted.")) }
                    throw Taken()
                }
                if state == "PLAYING" {
                    if !playing {
                        Log.write("Reproduciendo en \(speaker.name)")
                        playing = true
                        status = .playing(speaker.id)
                        onPlaying()
                    }
                } else if playing, state != "TRANSITIONING" {
                    let ended = Date().timeIntervalSince(started) > server.maximumDuration - 60
                    if ended || server.stalledRecently() || Date().timeIntervalSince(lastFailure) < 60 {
                        throw Dropped(text: ended ? Localized("El stream llegó a su límite.", "The stream reached its limit.")
                            : Localized("Falló la red.", "The network failed."))
                    }
                    throw Taken()
                } else if !playing, Date().timeIntervalSince(started) > 15 {
                    throw ApprowlerError("La bocina no empezó a reproducir. Revisa que el firewall permita a Approwler.",
                                         "The speaker didn't start playing. Check that the firewall allows Approwler.")
                }
            } catch let error as URLError {
                try Task.checkCancellation()
                failures += 1
                lastFailure = Date()
                if failures >= 3 { throw Dropped(text: Localized("La bocina no responde (\(error.code.rawValue)).",
                                                                      "The speaker isn't responding (\(error.code.rawValue)).")) }
            }
        }
    }

    func shutDown() {
        guard let speaker = activeSpeaker else { return }
        session?.cancel()
        release()
        speaker.stopBlocking()
    }
}

/// Conecta el hilo de audio con el servidor, que se crea después de iniciar la captura.
private final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private var value: StreamServer?
    var server: StreamServer? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    /// Última dirección enviada a la bocina. Solo se usa desde el hilo principal.
    var url = ""
}
