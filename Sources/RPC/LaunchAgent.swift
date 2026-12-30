import Foundation

enum Agent {
  static let label = "io.github.codex-discord-rpc.agent"
  static let domain = "gui/\(getuid())"
  static let target = domain + "/" + label
  static let url = Paths.home.appendingPathComponent("Library/LaunchAgents/" + label + ".plist")

  @discardableResult
  static func control(_ args: String...) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do {
      try p.run()
      p.waitUntilExit()
      return p.terminationStatus == 0
    } catch { return false }
  }
  static var loaded: Bool { control("print", target) }
  static var running: Bool {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["print", target]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self).split(separator: "\n").contains {
        $0.trimmingCharacters(in: .whitespaces) == "state = running"
      }
    } catch { return false }
  }
  static var installed: Bool { FileManager.default.fileExists(atPath: url.path) }
  static func stop() throws {
    if loaded {
      guard control("bootout", target) else { throw Failure.launch }
      for _ in 0..<40 where loaded { Thread.sleep(forTimeInterval: 0.1) }
    }
  }
  static func start() throws {
    guard installed else { throw Failure.install }
    guard !(try Config.read()).applicationID.isEmpty else { throw Failure.missingID }
    if !loaded {
      guard control("enable", target), control("bootstrap", domain, url.path) else {
        throw Failure.launch
      }
    } else if !running && !control("kickstart", target) {
      throw Failure.launch
    }
  }
  static func install() throws {
    try Config.create()
    let config = try Config.read()
    try stop()
    try FileManager.default.createDirectory(
      at: Paths.binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = Bundle.main.executableURL!
    if source.standardizedFileURL != Paths.binary.standardizedFileURL {
      let temp = Paths.binary.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
      try FileManager.default.copyItem(at: source, to: temp)
      defer { try? FileManager.default.removeItem(at: temp) }
      guard rename(temp.path, Paths.binary.path) == 0 else { throw Failure.install }
    }
    let plist: Object = [
      "Label": label, "ProgramArguments": [Paths.binary.path, "daemon"],
      "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false], "ProcessType": "Background",
      "ThrottleInterval": 30,
      "EnvironmentVariables": ["CODEX_HOME": Discovery.home],
    ]
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(
      to: url, options: .atomic)
    print("Installed \(Paths.binary.path)")
    if config.applicationID.isEmpty {
      print("Set applicationID in \(Paths.config.path), then run codex-rpc start.")
    } else {
      try start()
    }
  }
  static func uninstall() throws {
    try stop()
    if installed { try FileManager.default.removeItem(at: url) }
    if FileManager.default.fileExists(atPath: Paths.binary.path) {
      try FileManager.default.removeItem(at: Paths.binary)
    }
    print("Removed LaunchAgent and executable. Kept configuration and logs.")
  }
}
