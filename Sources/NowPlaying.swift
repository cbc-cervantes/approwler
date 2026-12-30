import AppKit
import SwiftUI

/// Canción actual y controles de Música o Spotify, mediante AppleScript.
@MainActor
final class NowPlaying: ObservableObject {
    struct Track: Equatable {
        var title: String
        var artist: String
        var album: String
        var isPlaying: Bool
        var duration: Double
        func isSameSong(as other: Track?) -> Bool {
            title == other?.title && artist == other?.artist && album == other?.album
        }
    }

    /// Posición leída en un momento dado; entre lecturas avanza con el reloj.
    struct Position {
        var seconds = 0.0
        var date = Date()
    }

    enum Command: String { case playPause = "playpause", next = "next track", previous = "previous track" }

    private static let notifications = [
        "com.apple.Music": "com.apple.Music.playerInfo",
        "com.spotify.client": "com.spotify.client.PlaybackStateChanged",
    ]

    @Published private(set) var track: Track?
    @Published private(set) var position = Position()
    @Published private(set) var artwork: NSImage?
    @Published private(set) var needsPermission = false

    private var source: String?
    private var artworkSong: Track?
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        for (app, name) in Self.notifications {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.source == app { self?.refresh() } }
            })
        }
    }

    /// `running` evita que AppleScript abra una app que está cerrada.
    func follow(_ app: String, running: Bool) {
        let next = running && Self.notifications[app] != nil ? app : nil
        guard next != source else { return }
        source = next
        clear()
        needsPermission = false
        refreshTask?.cancel()
        if next != nil { refresh() }
    }

    func send(_ command: Command) {
        guard let source else { return }
        Task {
            _ = await Script.run("tell application id \"\(source)\" to \(command.rawValue)")
            refresh()
        }
    }

    func elapsed(at date: Date) -> Double {
        guard let track else { return 0 }
        let moved = track.isPlaying ? date.timeIntervalSince(position.date) : 0
        return min(max(position.seconds + moved, 0), track.duration)
    }

    func seek(to seconds: Double) {
        guard let source else { return }
        refreshTask?.cancel()
        position = Position(seconds: seconds)
        Task {
            _ = await Script.run("tell application id \"\(source)\" to set player position to \(Int(seconds))")
            refresh()
        }
    }

    private func clear() {
        track = nil
        artwork = nil
        artworkSong = nil
    }

    func refresh() {
        guard let source else { return }
        refreshTask?.cancel()
        refreshTask = Task {
            // Agrupa los avisos seguidos que llegan al cambiar de canción.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = await Script.run("""
            if application id "\(source)" is not running then return {}
            with timeout of 60 seconds
                tell application id "\(source)"
                    if player state is stopped then return {}
                    set t to current track
                    return {name of t, artist of t, album of t, (player state is playing), duration of t, player position}
                end tell
            end timeout
            """)
            guard !Task.isCancelled else { return }
            switch result {
            case .failure(let error):
                Log.write("Canción actual: error \(error.code)")
                needsPermission = error.code == -1743
                clear()
            case .success(let value):
                needsPermission = false
                guard value.numberOfItems == 6 else { clear(); return }
                let text = (1...3).map { value.atIndex($0)?.stringValue ?? "" }
                // Spotify da la duración en milisegundos y Música en segundos.
                let duration = (value.atIndex(5)?.doubleValue ?? 0) / (source == "com.spotify.client" ? 1000 : 1)
                let new = Track(title: text[0], artist: text[1], album: text[2],
                                isPlaying: value.atIndex(4)?.booleanValue ?? false, duration: duration)
                position = Position(seconds: value.atIndex(6)?.doubleValue ?? 0)
                if track != new { track = new }
                guard !new.isSameSong(as: artworkSong) else { return }
                artwork = nil
                var image = await Self.loadArtwork(source)
                if image == nil {
                    // Al empezar una canción, la portada puede tardar un momento.
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    image = await Self.loadArtwork(source)
                }
                guard !Task.isCancelled else { return }
                artwork = image
                artworkSong = new
            }
        }
    }

    private static func loadArtwork(_ source: String) async -> NSImage? {
        if source == "com.apple.Music" {
            let script = "tell application id \"\(source)\" to return raw data of artwork 1 of current track"
            guard case .success(let value) = await Script.run(script) else { return nil }
            return NSImage(data: value.data)
        }
        guard case .success(let value) = await Script.run(
            "tell application id \"\(source)\" to return artwork url of current track"),
              let url = value.stringValue.flatMap(URL.init(string:)), url.scheme == "https",
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return NSImage(data: data)
    }
}

private enum Script {
    struct Failure: Error { let code: Int }
    private static let queue = DispatchQueue(label: "approwler.applescript")

    static func run(_ source: String) async -> Result<NSAppleEventDescriptor, Failure> {
        await withCheckedContinuation { continuation in
            queue.async {
                var info: NSDictionary?
                let value = NSAppleScript(source: source)?.executeAndReturnError(&info)
                if let value, info == nil {
                    continuation.resume(returning: .success(value))
                } else {
                    continuation.resume(returning: .failure(Failure(
                        code: info?[NSAppleScript.errorNumber] as? Int ?? 0)))
                }
            }
        }
    }
}

struct NowPlayingView: View {
    @ObservedObject var player: NowPlaying

    var body: some View {
        if let track = player.track {
            VStack(spacing: 10) {
                song(track)
                if track.duration > 0 { SongProgress(player: player, duration: track.duration) }
            }
            // Corrige la posición por si se movió desde la otra app.
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { player.refresh() }
                }
            }
        } else if player.needsPermission {
            Text(t("Para ver la canción, permite a Approwler controlar esta app en Configuración del Sistema > Privacidad y seguridad > Automatización.",
                   "To see the song, allow Approwler to control this app in System Settings > Privacy & Security > Automation."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func song(_ track: NowPlaying.Track) -> some View {
        HStack(spacing: 12) {
            Group {
                if let artwork = player.artwork {
                    Image(nsImage: artwork).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).fontWeight(.medium).help(track.title)
                Text(track.artist).font(.callout).foregroundStyle(.secondary).help(track.artist)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                button("backward.fill", t("Anterior", "Previous"), .previous)
                button(track.isPlaying ? "pause.fill" : "play.fill", track.isPlaying ? t("Pausar", "Pause") : t("Reproducir", "Play"),
                       .playPause).font(.title2).frame(width: 22)
                button("forward.fill", t("Siguiente", "Next"), .next)
            }
        }
    }

    private func button(_ symbol: String, _ label: String, _ command: NowPlaying.Command) -> some View {
        Button { player.send(command) } label: { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// Barra de progreso que se puede arrastrar para adelantar o regresar.
private struct SongProgress: View {
    @ObservedObject var player: NowPlaying
    let duration: Double
    @State private var dragged: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = dragged ?? player.elapsed(at: context.date)
            HStack(spacing: 8) {
                Text(time(elapsed)).frame(minWidth: 32, alignment: .leading)
                bar(elapsed / duration)
                Text("-" + time(duration - elapsed)).frame(minWidth: 36, alignment: .trailing)
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("Progreso de la canción", "Song progress"))
            .accessibilityValue("\(time(elapsed)) \(t("de", "of")) \(time(duration))")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 10.0 : -10.0
                player.seek(to: min(max(elapsed + step, 0), duration))
            }
        }
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.secondary).frame(width: width * min(max(fraction, 0), 1))
                }
                .clipShape(Capsule())
                .frame(height: 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragged = min(max($0.location.x / width, 0), 1) * duration }
                    .onEnded { _ in
                        if let dragged { player.seek(to: dragged) }
                        dragged = nil
                    })
        }
        .frame(height: 16)
    }

    private func time(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
