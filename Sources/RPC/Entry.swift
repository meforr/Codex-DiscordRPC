import AppKit

private func status() {
  print("LaunchAgent: " + (Agent.installed ? "installed" : "not installed"))
  print("Service: " + (Agent.running ? "running" : Agent.loaded ? "loaded, inactive" : "stopped"))
}

private func doctor() -> Bool {
  let fm = FileManager.default
  let monitor = Monitor()
  let sessions = monitor.refresh()
  let scan = monitor.discovery
  let apps = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
  let binaries =
    [
      "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
      "/Applications/Codex.app", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
    ]
    + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":").map {
      $0 + "/codex"
    }
  let codex = !scan.pids.isEmpty || binaries.contains(where: fm.fileExists(atPath:))
  let ipc = Discord.probe()
  let discord =
    ipc || apps.contains { $0.contains("discord") }
    || fm.fileExists(atPath: "/Applications/Discord.app")
  print(
    "Codex: \(codex ? "found" : "not found"), \(scan.pids.count) processes, \(scan.writers.count) open rollouts, \(sessions.count) supported sessions"
  )
  print("Discord: \(discord ? "found" : "not found"), IPC: \(ipc ? "reachable" : "unavailable")")
  let config = try? Config.read()
  print(
    "Configuration: "
      + (config == nil
        ? "missing or invalid"
        : config!.applicationID.isEmpty ? "applicationID missing" : "valid syntax"))
  if let config, let s = Session.select(sessions, config: config, now: Date()) {
    print(
      "Selected session: \(s.desktop ? "desktop/editor" : "CLI"), model \(s.model == nil ? "unavailable" : "found"), effort \(s.effort == nil ? "unavailable" : "found"), start \(s.start == nil ? "unavailable" : "found")"
    )
  }
  status()
  return codex && ipc && config?.applicationID.isEmpty == false && Agent.running
}

public func run() {
  umask(0o077)
  let args = Array(CommandLine.arguments.dropFirst())
  do {
    switch args.first {
    case "install": try Agent.install()
    case "uninstall": try Agent.uninstall()
    case "start":
      try Agent.start()
      status()
    case "stop":
      try Agent.stop()
      status()
    case "restart":
      try Agent.stop()
      try Agent.start()
      status()
    case "status": status()
    case "doctor": if !doctor() { exit(1) }
    case "config":
      try Config.create()
      if args.count == 2 {
        var config = try Config.read()
        config.applicationID = args[1]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        _ = try Config.decode(data)
        try data.write(to: Paths.config, options: .atomic)
      }
      print(Paths.config.path)
    case "logs":
      let data = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? ""
      print(
        data.isEmpty
          ? "No log entries." : data.split(separator: "\n").suffix(100).joined(separator: "\n"))
    case "hook": try? Hook.record()
    case "daemon":
      guard let config = try? Config.read(), !config.applicationID.isEmpty else {
        Log(level: .error).write(
          "Missing applicationID or invalid configuration. Run doctor.", .error)
        return
      }
      Service(config).run()
    default:
      print(
        "Usage: codex-rpc install | uninstall | start | stop | restart | status | config [APPLICATION_ID] | doctor | logs"
      )
      if let first = args.first, !["--help", "-h", "help"].contains(first) { exit(2) }
    }
  } catch {
    fputs(
      ((error as? Failure)?.rawValue
        ?? "File operation failed. Check permissions and the configuration path.") + "\n", stderr)
    exit(1)
  }
}
