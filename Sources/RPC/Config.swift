import Foundation

enum Failure: String, Error {
  case config =
    "Invalid config. Check required keys, types, ranges and applicationID against config.example.json."
  case missingID = "Set applicationID in config.json first."
  case launch = "launchctl failed. Run doctor from a logged-in macOS GUI session."
  case install = "Run scripts/install.sh first."
  case ipc = "Discord IPC disconnected or rejected the request."
}

enum Paths {
  static let home = URL(fileURLWithPath: NSHomeDirectory())
  static let folder = home.appendingPathComponent("Library/Application Support/CodexRPC")
  static let config = folder.appendingPathComponent("config.json")
  static let log = folder.appendingPathComponent("service.log")
  static let binary = home.appendingPathComponent(".local/bin/codex-rpc")
  static func prepare() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
}

struct Config: Codable {
  enum Strategy: String, Codable { case latest, activeFirst, appFirst, cliFirst }
  enum Level: String, Codable { case error, info, debug }
  struct Fields: Codable {
    var project = true, model = true, effort = true, branch = true, elapsed = true, logo = true,
      activity = true
  }
  var applicationID = ""
  var show = Fields()
  var blacklist = [String]()
  var updateSeconds = 5
  var idleSeconds = 300
  var showWhenOpen: Bool? = true
  var strategy = Strategy.activeFirst
  var githubButton = false
  var logLevel = Level.info

  static func decode(_ data: Data) throws -> Config {
    guard let c = try? JSONDecoder().decode(Self.self, from: data),
      (5...300).contains(c.updateSeconds), (10...86400).contains(c.idleSeconds),
      c.blacklist.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
      c.applicationID.isEmpty
        || (c.applicationID.range(of: "^[1-9][0-9]{16,19}$", options: .regularExpression) != nil
          && UInt64(c.applicationID) != nil)
    else { throw Failure.config }
    return c
  }
  static func read() throws -> Config { try decode(Data(contentsOf: Paths.config)) }
  static func create() throws {
    try Paths.prepare()
    if !FileManager.default.fileExists(atPath: Paths.config.path) {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try encoder.encode(Config()).write(to: Paths.config, options: .withoutOverwriting)
    }
  }
}
