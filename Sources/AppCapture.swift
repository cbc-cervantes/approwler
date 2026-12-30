import AVFoundation
import AppKit
import CoreAudio

// MARK: - Acceso a propiedades de Core Audio

private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

private func check(_ status: OSStatus, _ es: String, _ en: String) throws {
    guard status == noErr else { throw ApprowlerError("\(es) (error \(status))", "\(en) (error \(status))") }
}

private func readValue<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<T>.size)
    var value = initial
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
    return status == noErr ? value : nil
}

private func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var value: Unmanaged<CFString>?
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
    return status == noErr ? value?.takeRetainedValue() as String? : nil
}

// MARK: - Procesos con audio

enum AudioProcesses {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    /// Relaciona los procesos auxiliares (por ejemplo, los de un navegador) con su app.
    private static let responsible: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    static func all() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func belonging(to bundleID: String) -> [AudioObjectID] {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        return all().filter { object in
            guard let pid = readValue(object, kAudioProcessPropertyPID, pid_t(-1)), pid > 0 else { return false }
            if pids.contains(pid) { return true }
            if let owner = responsible?(pid), pids.contains(owner) { return true }
            return readString(object, kAudioProcessPropertyBundleID)?.hasPrefix(bundleID + ".") ?? false
        }.sorted()
    }
}

// MARK: - Captura

/// Captura el audio de una sola app y la silencia en la Mac mientras dura la captura.
/// Entrega PCM estéreo de 16 bits a `sampleRate`. Usar desde el hilo principal.
final class AppCapture {
    let bundleID: String
    private(set) var sampleRate: Double = 0
    private let onAudio: (Data, Float) -> Void

    private let queue = DispatchQueue(label: "approwler.capture", qos: .userInteractive)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var processes: [AudioObjectID] = []
    private var outputDevice = AudioObjectID(kAudioObjectUnknown)

    init(bundleID: String, onAudio: @escaping (Data, Float) -> Void) {
        self.bundleID = bundleID
        self.onAudio = onAudio
    }

    deinit { tearDown() }

    private static func defaultOutput() -> AudioObjectID {
        readValue(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                  AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
    }

    func start() throws {
        do { try build() } catch { tearDown(); throw error }
    }

    func stop() { tearDown() }

    /// Rehace la captura, por ejemplo después de que la Mac estuvo en reposo.
    func restart() throws {
        tearDown()
        try start()
    }

    /// Rehace la captura si la app abrió otro proceso de audio o si cambió la salida de la Mac.
    func refreshIfNeeded() throws {
        let current = AudioProcesses.belonging(to: bundleID)
        // Sin procesos (app en pausa larga) se conserva la captura, que sigue entregando silencio.
        guard !current.isEmpty, current != processes || Self.defaultOutput() != outputDevice else { return }
        Log.write("Rehaciendo la captura: \(current.count) procesos de audio")
        try restart()
    }

    private func build() throws {
        processes = AudioProcesses.belonging(to: bundleID)
        outputDevice = Self.defaultOutput()
        guard !processes.isEmpty else {
            throw ApprowlerError("La app todavía no abre el audio. Reproduce algo en ella y vuelve a intentar.",
                                 "The app hasn't opened its audio yet. Play something in it and try again.")
        }

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "Approwler"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tapID), "No se pudo capturar la app", "Couldn't capture the app")

        guard var format = readValue(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              let input = AVAudioFormat(streamDescription: &format) else {
            throw ApprowlerError("No se pudo leer el formato del audio", "Couldn't read the audio format")
        }
        guard let outputUID = readString(outputDevice, kAudioDevicePropertyDeviceUID) else {
            throw ApprowlerError("La Mac no tiene una salida de sonido activa", "This Mac has no active sound output")
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Approwler",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID),
                  "No se pudo preparar la captura", "Couldn't prepare the capture")

        // La frecuencia queda fija durante la sesión, porque va en el encabezado del stream.
        if sampleRate == 0 { sampleRate = [44100, 48000].contains(input.sampleRate) ? input.sampleRate : 48000 }
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                         channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw ApprowlerError("Formato de audio no compatible", "Unsupported audio format")
        }
        Log.write("Captura: \(processes.count) procesos, \(input.sampleRate) Hz -> \(sampleRate) Hz")

        let deliver = onAudio
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { _, inputData, _, _, _ in
            Self.convert(inputData, input: input, output: output, converter: converter, deliver: deliver)
        }, "No se pudo leer el audio", "Couldn't read the audio")
        try check(AudioDeviceStart(deviceID, procID), "No se pudo iniciar la captura", "Couldn't start the capture")
    }

    private static func convert(_ list: UnsafePointer<AudioBufferList>, input: AVAudioFormat, output: AVAudioFormat,
                                converter: AVAudioConverter, deliver: (Data, Float) -> Void) {
        // Los streams del tap van al final, después de las entradas que tenga el dispositivo.
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let needed = input.isInterleaved ? 1 : Int(input.channelCount)
        guard buffers.count >= needed else { return }
        let source = Array(buffers.suffix(needed))
        let frames = source[0].mDataByteSize / input.streamDescription.pointee.mBytesPerFrame
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames) else { return }
        pcm.frameLength = frames
        let target = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        for i in 0..<needed {
            guard let from = source[i].mData, let to = target[i].mData else { return }
            memcpy(to, from, Int(min(source[i].mDataByteSize, target[i].mDataByteSize)))
        }

        let capacity = AVAudioFrameCount(Double(frames) * output.sampleRate / input.sampleRate) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return pcm
        }
        guard error == nil, converted.frameLength > 0, let samples = converted.int16ChannelData?[0] else { return }

        let count = Int(converted.frameLength) * 2
        var peak: Int32 = 0
        for i in 0..<count { peak = max(peak, abs(Int32(samples[i]))) }
        deliver(Data(bytes: samples, count: count * 2), Float(peak) / 32768)
    }

    private func tearDown() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}
