import Foundation

struct Log {
  let level: Config.Level
  func write(_ message: String, _ severity: Config.Level = .info) {
    if level == .error && severity != .error || level != .debug && severity == .debug { return }
    let path = Paths.log
    let line =
      ISO8601DateFormatter().string(from: Date()) + " " + severity.rawValue + " " + message + "\n"
    do {
      if ((try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 262144 {
        let old = path.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: old)
        try FileManager.default.moveItem(at: path, to: old)
      }
      if !FileManager.default.fileExists(atPath: path.path) {
        try Data().write(to: path, options: .withoutOverwriting)
      }
      let file = try FileHandle(forWritingTo: path)
      defer { try? file.close() }
      try file.seekToEnd()
      try file.write(contentsOf: Data(line.utf8))
    } catch { fputs("Unable to write the service log.\n", stderr) }
  }
}
