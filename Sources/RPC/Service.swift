import AppKit

final class Monitor {
  private var files = [String: DispatchSourceFileSystemObject]()
  private var processes = [pid_t: DispatchSourceProcess]()
  private var tails = [String: Tail]()
  private var lastScan = Date.distantPast
  private(set) var discovery = Discovery()
  private(set) var desktopWriters = Set<pid_t>()
  var notify: () -> Void = {}
  func refresh() -> [Session] {
    // Bursts of writes only require reading the tails, not another process table walk.
    if abs(lastScan.timeIntervalSinceNow) >= 2 {
      discovery = Discovery.scan()
      lastScan = Date()
    }
    for pid in processes.keys where !discovery.pids.contains(pid) {
      processes.removeValue(forKey: pid)?.cancel()
    }
    for pid in discovery.pids where processes[pid] == nil {
      let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
      source.setEventHandler { [weak self] in
        self?.lastScan = .distantPast
        self?.notify()
      }
      processes[pid] = source
      source.resume()
    }
    desktopWriters.formIntersection(discovery.pids)
    let paths = Set(discovery.writers.keys)
    let watched = paths.union([Discovery.home + "/thread-writer-locks", Paths.folder.path])
    for path in files.keys where !watched.contains(path) {
      files.removeValue(forKey: path)?.cancel()
      if let id = tails.removeValue(forKey: path)?.parser.session?.id {
        try? FileManager.default.removeItem(at: Hook.url(id))
      }
    }
    for path in watched where files[path] == nil {
      let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
      guard fd >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
      source.setCancelHandler { close(fd) }
      source.setEventHandler { [weak self] in
        if path.hasSuffix("/thread-writer-locks") { self?.lastScan = .distantPast }
        self?.notify()
      }
      files[path] = source
      source.resume()
    }
    tails = tails.filter { paths.contains($0.key) }
    return paths.compactMap { path in
      let tail = tails[path] ?? Tail()
      tails[path] = tail
      do {
        try tail.update(path)
        if tail.parser.session?.desktop == true, let pid = discovery.writers[path] {
          desktopWriters.insert(pid)
        }
        return tail.parser.session.map(Hook.apply)
      } catch { return nil }
    }
  }
}

final class Service {
  let config: Config
  let log: Log
  let monitor = Monitor()
  private let socketPaths: [String]
  private let sessionSource: (() -> [Session])?
  let discord = Discord()
  var visibility = Visibility()
  private var gitCache: (String, Date, Git)?
  private var timer: Timer?
  private var signals = [DispatchSourceSignal]()
  private var sleeping = false
  private var scheduled = false
  private var retry = Date.distantPast
  private var delay = 5.0
  private var nextUpdate = Date.distantPast
  private var previous = Date()
  private var updating = false
  init(_ config: Config, sockets: [String] = Discord.sockets, sessions: (() -> [Session])? = nil) {
    socketPaths = sockets
    sessionSource = sessions
    self.config = config
    log = Log(level: config.logLevel)
  }
  func run() -> Never {
    log.write("Service started.")
    monitor.notify = { [weak self] in self?.schedule() }
    discord.changed = { [weak self] in
      guard let self else { return }
      if self.discord.acknowledged && self.discord.sent != nil {
        self.log.write("Discord acknowledged SET_ACTIVITY.", .debug)
      } else if self.discord.ready && self.discord.sent == nil {
        self.log.write("Discord connected.")
      }
      self.schedule()
    }
    discord.failed = { [weak self] in self?.backoff() }
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
      NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
        guard let self else { return }
        switch note.name {
        case NSWorkspace.willSleepNotification:
          self.sleep()
        case NSWorkspace.didWakeNotification:
          self.wake()
        default:
          if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.bundleIdentifier?.lowercased().contains("discord") == true
          {
            self.retry = .distantPast
          }
          self.schedule()
        }
      }
    }
    for sig in [SIGTERM, SIGINT] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { [self] in
        discord.disconnect()
        log.write("Service stopped.")
        exit(0)
      }
      signals.append(source)
      source.resume()
    }
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tick()
    }
    timer?.tolerance = 0.5
    tick()
    RunLoop.main.run()
    exit(0)
  }
  func sleep() {
    sleeping = true
    reset()
  }
  func wake() {
    sleeping = false
    reset()
    schedule()
  }
  private func reset() {
    discord.disconnect()
    visibility = Visibility()
    gitCache = nil
    retry = .distantPast
    nextUpdate = .distantPast
    delay = 5
  }
  private func backoff() {
    discord.disconnect()
    log.write("Discord unavailable or RPC rejected. Retrying in \(Int(delay))s.", .error)
    retry = Date().addingTimeInterval(delay)
    delay = min(60, delay * 2)
  }
  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.scheduled = false
      self?.tick()
    }
  }
  private func clear() {
    if discord.connected {
      discord.disconnect()
      log.write("Presence cleared.")
    }
  }
  func tick() {
    guard !sleeping, !updating else { return }
    updating = true
    defer { updating = false }
    let now = Date()
    if now.timeIntervalSince(previous) > 30 || now < previous { reset() }
    previous = now
    let session = Session.select(sessionSource?() ?? monitor.refresh(), config: config, now: now)
    var metadata: Git?
    if let s = session {
      if Privacy.blocked(Git(root: s.cwd), cwd: s.cwd, config: config) {
        clear()
        return
      }
      if gitCache?.0 != s.cwd || (gitCache?.1 ?? .distantPast) <= now {
        gitCache = (s.cwd, now.addingTimeInterval(s.state == .idle ? 60 : 15), Git.read(s.cwd))
      }
      guard let git = gitCache?.2, !Privacy.blocked(git, cwd: s.cwd, config: config) else {
        clear()
        return
      }
      metadata = git
    } else if config.showWhenOpen == false || !config.blacklist.isEmpty
      || monitor.desktopWriters.isEmpty
    {
      clear()
      return
    }
    guard now >= retry else { return }
    do {
      try discord.check()
      guard !sleeping else { return }
      if !discord.connected {
        try discord.connect(config.applicationID, paths: socketPaths)
        log.write("Connecting to Discord.", .debug)
        return
      }
      guard discord.ready else { return }
      if discord.acknowledged { delay = 5 }
      var presence = Presence()
      if let s = session, let git = metadata {
        var confirmed: String?
        if config.githubButton, config.show.project, Privacy.safe(git.project) != nil,
          let slug = git.slug,
          visibility.confirmed(slug, now: now, refresh: { [weak self] in self?.schedule() })
        {
          confirmed = slug
        }
        guard let activity = Presence.build(s, git: git, config: config, confirmedSlug: confirmed)
        else {
          clear()
          return
        }
        presence = activity
      } else {
        // The desktop writer is alive but released its transcript. Drop project metadata.
        if config.show.activity { presence.details = Activity.idle.rawValue }
        if config.show.logo {
          presence.assets = Presence.Assets(largeImage: "codex", largeText: "Codex")
        }
      }
      if discord.sent?.buttons != nil && discord.sent?.buttons != presence.buttons {
        try discord.publish(nil)
      }
      guard now >= nextUpdate, discord.sent != presence else { return }
      try discord.publish(presence)
      if discord.sent == presence {
        nextUpdate = now.addingTimeInterval(Double(config.updateSeconds))
        log.write("Activity sent.", .debug)
      }
    } catch { backoff() }
  }
}
