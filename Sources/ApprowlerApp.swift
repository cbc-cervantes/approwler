import SwiftUI

/// La app vive en la barra de menús: cerrar la ventana o quitarla del Dock no detiene la música.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: Model?
    static var openMainWindow: (() -> Void)?
    private static var quitting = false

    static func showWindow() {
        NSApp.setActivationPolicy(.regular)
        openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    static func quit() {
        quitting = true
        NSApp.terminate(nil)
    }

    private static func isMain(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && window.canBecomeMain
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, Self.isMain(window) else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // macOS indica un motivo cuando se apaga, se reinicia o se cierra la sesión: ahí sí hay que salir.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason)
        if Self.quitting || reason != nil { return .terminateNow }
        sender.windows.filter(Self.isMain).forEach { $0.close() }
        sender.setActivationPolicy(.accessory)
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { Self.model?.shutDown() }
}

@main
struct ApprowlerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model = Model()

    private var isPlaying: Bool { if case .playing = model.status { true } else { false } }

    var body: some Scene {
        Window("Approwler", id: "main") {
            ContentView().environmentObject(model).onAppear {
                AppDelegate.model = model
                AppDelegate.openMainWindow = { openWindow(id: "main") }
            }
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            VStack(spacing: 0) {
                ContentView()
                Divider()
                HStack {
                    Button("Abrir ventana") { AppDelegate.showWindow() }
                    Spacer()
                    Button("Salir de Approwler") { AppDelegate.quit() }
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .environmentObject(model)
        } label: {
            Image(nsImage: isPlaying ? MenuIcon.playing : MenuIcon.idle)
                .accessibilityLabel(isPlaying ? "Approwler, reproduciendo" : "Approwler")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("App").font(.headline)
                SourcePicker()
                NowPlayingView(player: model.nowPlaying).padding(.top, 4)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Bocinas").font(.headline)
                    Spacer()
                    if model.searching {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { Task { await model.search() } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Buscar bocinas otra vez")
                            .accessibilityLabel("Buscar bocinas otra vez")
                    }
                }
                if model.speakers.isEmpty {
                    Text(model.searching ? "Buscando en tu red…"
                         : "No encontré bocinas. Revisa que la Mac esté en el mismo WiFi y que Approwler tenga permiso de Red local en Configuración del Sistema.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.speakers) { SpeakerRow(speaker: $0) }
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct SourcePicker: View {
    @EnvironmentObject private var model: Model

    private var selected: SourceApp? { model.apps.first { $0.id == model.sourceID } }

    var body: some View {
        Menu {
            ForEach(model.apps) { app in
                Button { model.sourceID = app.id } label: {
                    Image(nsImage: sized(app.icon, 16))
                    Text(app.name)
                }
            }
        } label: {
            HStack(spacing: 8) {
                if let selected {
                    Image(nsImage: sized(selected.icon, 20))
                    Text(selected.name)
                } else {
                    Text("Elige una app abierta")
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .background { LevelFill(level: model.level) }
        .accessibilityLabel("App que se va a escuchar")
    }

    private func sized(_ icon: NSImage, _ side: CGFloat) -> NSImage {
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: side, height: side)
        return copy
    }
}

/// Nivel del audio capturado, como relleno del selector de app.
struct LevelFill: View {
    @Environment(\.colorScheme) private var colorScheme
    let level: Float

    /// La raíz cuadrada hace visible el movimiento también con sonido bajo.
    private var fraction: CGFloat { CGFloat(min(max(level, 0), 1)).squareRoot() }

    var body: some View {
        GeometryReader { geometry in
            Rectangle().fill(.quaternary)
                .overlay(alignment: .leading) {
                    // Relleno sólido, para que se vea igual sobre el fondo translúcido del menú,
                    // y oscurecido (o aclarado) para que el nombre de la app se lea encima.
                    Rectangle().fill(.tint)
                        .overlay(colorScheme == .dark ? Color.black.opacity(0.3) : Color.white.opacity(0.5))
                        .frame(width: geometry.size.width * fraction)
                }
        }
        .clipShape(Capsule())
        .animation(.linear(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}

struct SpeakerRow: View {
    @EnvironmentObject private var model: Model
    let speaker: Speaker

    private var isPlaying: Bool { model.status == .playing(speaker.id) }
    private var isReconnecting: Bool { model.status == .reconnecting(speaker.id) }
    private var isConnecting: Bool { model.status == .connecting(speaker.id) || isReconnecting }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: isPlaying ? "hifispeaker.fill" : "hifispeaker")
                    .font(.title2)
                    .foregroundStyle(isPlaying ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(speaker.name)
                    Text(isPlaying ? "Reproduciendo" : isReconnecting ? "Reconectando…" : isConnecting ? "Conectando…" : speaker.detail)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isConnecting { ProgressView().controlSize(.small) }
                Toggle("Enviar a \(speaker.name)", isOn: Binding(
                    get: { isPlaying || isConnecting }, set: { _ in model.toggle(speaker) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            if let volume = model.volumes[speaker.id] {
                Slider(value: Binding(get: { volume }, set: { model.setVolume($0, for: speaker) }), in: 0...100) {
                    Text("Volumen")
                } minimumValueLabel: { Image(systemName: "speaker.fill") } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill")
                }
                .labelsHidden()
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
