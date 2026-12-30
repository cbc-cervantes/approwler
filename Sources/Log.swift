import Foundation

/// Registro sencillo en ~/Library/Logs/Approwler.log
enum Log {
    private static let queue = DispatchQueue(label: "approwler.log")
    private static let handle: FileHandle? = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Approwler.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    static func write(_ message: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(message)\n"
        queue.async { handle?.write(Data(line.utf8)) }
    }
}

struct ApprowlerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
