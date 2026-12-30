import Foundation

struct DiagLog: Sendable {
  static let shared = DiagLog(fileURL: LocalFiles().root.appending(path: "airtape.log"))
  private static let queue = DispatchQueue(label: "AirTape.diagnostics")
  let fileURL: URL

  func write(_ event: String) {
    Self.queue.sync {
      do {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(),
          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let message = event.components(separatedBy: .newlines).joined(separator: " ")
        let line = Data("\(Date().ISO8601Format()) \(message)\n".utf8)
        if !fm.fileExists(atPath: fileURL.path) {
          try line.write(to: fileURL, options: .atomic)
          try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
          return
        }
        let file = try FileHandle(forWritingTo: fileURL)
        defer { try? file.close() }
        if try file.seekToEnd() + UInt64(line.count) > 256 * 1024 {
          try file.truncate(atOffset: 0)
          try file.seek(toOffset: 0)
        }
        try file.write(contentsOf: line)
      } catch {
        // Diagnostics must never interrupt recording.
      }
    }
  }
}
