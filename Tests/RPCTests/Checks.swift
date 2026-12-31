import Foundation

#if STANDALONE
  @main struct Runner {
    static func main() throws { try checks() }
  }
#else
  import XCTest
  @testable import RPC
  final class RPCTests: XCTestCase {
    func testBehavior() throws { try checks() }
  }
#endif

struct Failed: Error { let name: String }
func check(_ name: String, _ ok: Bool) throws {
  guard ok else { throw Failed(name: name) }
  print("PASS " + name)
}

func checks() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  try FileManager.default.createDirectory(
    at: dir.appendingPathComponent("sessions"), withIntermediateDirectories: true)
  let physical = Discovery.sessionRoot(dir.path)
  let alias = dir.appendingPathComponent("alias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: dir)
  try check(
    "physical session paths",
    physical != nil && physical == Discovery.sessionRoot(alias.path)
      && physical?.hasPrefix("/var/") == false)
  let id = UUID().uuidString
  let stamp = "2026-01-01T00:00:00.000Z"
  func event(_ kind: String, _ payload: Object) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "timestamp": stamp, "type": kind, "payload": payload,
    ])
  }
  var config = Config()
  let meta: Object = [
    "source": "vscode", "id": id, "cwd": "/private/work/Example", "timestamp": stamp,
    "base_instructions": "PRIVATE",
  ]
  var parser = Rollout()
  parser.accept(try event("session_meta", meta))
  parser.accept(try event("turn_context", ["model": "gpt-5.4", "effort": "high"]))
  guard var s = parser.session else { throw Failed(name: "metadata") }
  try check("desktop context", s.model == "gpt-5.4" && s.effort == "high" && s.start == s.last)
  var other = Rollout()
  other.accept(
    try event("session_meta", ["id": id, "source": ["subagent": "test"], "cwd": "/tmp"]))
  try check("subagent excluded", other.session == nil)
  other.accept(try event("session_meta", ["id": id, "source": "cli", "cwd": "/tmp"]))
  try check(
    "CLI and missing metadata",
    other.session?.desktop == false && other.session?.start == nil && other.session?.model == nil)
  for (payload, expected) in [
    (["type": "reasoning"], Activity.thinking),
    (
      ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": "PRIVATE"],
      .executing
    ),
    (
      ["type": "custom_tool_call", "name": "apply_patch", "call_id": "p", "input": "PRIVATE"],
      .editing
    ), (["type": "custom_tool_call_output", "call_id": "p"], .executing),
    (["type": "function_call_output", "call_id": "c"], .working),
  ] {
    parser.accept(try event("response_item", payload))
    try check("activity " + expected.rawValue, parser.session?.state == expected)
  }
  parser.accept(try event("event_msg", ["type": "task_complete"]))
  try check("completed turn", parser.session?.state == .idle)
  let hook = Hook.parse(
    try JSONSerialization.data(withJSONObject: [
      "session_id": id, "hook_event_name": "PermissionRequest", "tool_input": "PRIVATE",
    ]))
  try check("permission hook", hook?.1.state == .approval)
  let file = dir.appendingPathComponent("rollout.jsonl")
  let header = try event("session_meta", meta)
  try header.write(to: file)
  let tail = Tail()
  try tail.update(file.path)
  try check("partial line", tail.parser.session == nil)
  let handle = try FileHandle(forWritingTo: file)
  try handle.seekToEnd()
  try handle.write(contentsOf: Data("\nbroken\n".utf8))
  try tail.update(file.path)
  try check("split writes and malformed record", tail.parser.session?.id == id)
  try handle.truncate(atOffset: 0)
  try handle.close()
  try tail.update(file.path)
  try check("truncation", tail.parser.session == nil)
  let context = try event("turn_context", ["model": "gpt-5.4", "effort": "high"])
  var large = header + Data([10]) + context + Data([10])
  large.append(Data(repeating: 65, count: 2_200_000))
  large.append(Data([10]))
  large.append(try event("response_item", ["type": "reasoning"]))
  large.append(Data([10]))
  try large.write(to: file)
  try tail.update(file.path)
  try check(
    "recover metadata before large output",
    tail.parser.session?.effort == "high" && tail.parser.session?.state == .thinking)
  var cli = s
  cli.id = "second"
  cli.desktop = false
  cli.last = s.last.addingTimeInterval(2)
  cli.state = .idle
  for (strategy, expected) in [
    (Config.Strategy.activeFirst, id), (.latest, "second"), (.appFirst, id), (.cliFirst, "second"),
  ] {
    config.strategy = strategy
    try check(
      "selection " + strategy.rawValue,
      Session.select([cli, s], config: config, now: cli.last)?.id == expected)
  }
  let inactive = Session.select([s], config: config, now: s.last.addingTimeInterval(86400))
  try check(
    "open session survives long idle",
    inactive?.state == .idle && inactive?.start == s.start && inactive?.cwd == s.cwd)
  config.showWhenOpen = false
  try check(
    "timeout after wake",
    Session.select([cli, s], config: config, now: s.last.addingTimeInterval(500)) == nil)
  config.showWhenOpen = true
  try check("closed sessions", Session.select([], config: config, now: s.last) == nil)
  let git = Git(root: s.cwd, branch: "feature/demo", slug: "org/Example")
  let presence = Presence.build(s, git: git, config: config, confirmedSlug: nil)!
  try check(
    "two lines",
    presence.details == "Working on Example" && presence.state == "GPT-5.4 · High · feature/demo")
  try check(
    "elapsed and logo",
    presence.timestamps?.start == 1_767_225_600 && presence.assets?.largeImage == "codex")
  try check("UTF-8 budget", Presence.fit(String(repeating: "я", count: 100))!.utf8.count <= 128)
  for key in ["example", "/private/work", "org/Example"] {
    config.blacklist = [key]
    try check(
      "blocked " + key, Presence.build(s, git: git, config: config, confirmedSlug: git.slug) == nil)
  }
  config.blacklist = []
  config.githubButton = true
  try check(
    "confirmed public origin",
    Presence.build(s, git: git, config: config, confirmedSlug: git.slug)?.buttons?.first?.url
      == "https://github.com/org/Example")
  try check(
    "private and stale origin",
    Presence.build(s, git: git, config: config, confirmedSlug: "org/old")?.buttons == nil)
  config.show = Config.Fields(
    project: false, model: false, effort: false, branch: false, elapsed: false, logo: false,
    activity: false)
  let hidden = Presence.build(s, git: git, config: config, confirmedSlug: git.slug)!
  try check("all fields hidden", hidden == Presence())
  config = Config()
  s.model = "sk-test"
  s.effort = "PRIVATE/path"
  let unsafe = Presence.build(
    s, git: Git(root: "/private/work/github_pat_TEST", branch: "/Users/name/path"), config: config,
    confirmedSlug: nil)!
  let encoded = String(decoding: try JSONEncoder().encode(unsafe), as: UTF8.self)
  try check(
    "no paths, tokens or payload",
    !["PRIVATE", "Users", "github_pat", "sk-test", "/private"].contains(where: encoded.contains))
  try check(
    "missing Git",
    Git.read(dir.path).branch == nil && Git.read(dir.path).project == dir.lastPathComponent)
  try check("SSH origin", Git.github("git@github.com:org/Example.git") == "org/Example")
  for bad in [
    "https://user:token@github.com/a/b", "https://github.com.evil/a/b", "https://github.com/a/..",
    "https://github.com/a/b?token=abc", "file:///tmp/x",
  ] {
    try check("unsafe origin", Git.github(bad) == nil)
  }
  func response(_ value: Any, _ visibility: String, _ name: String = "org/Example") throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "private": value, "visibility": visibility, "full_name": name,
    ])
  }
  let body = try response(false, "public")
  for (code, data, expected) in [
    (200, body, true), (404, body, false), (403, body, false),
    (200, try response(true, "private"), false), (200, try response(0, "public"), false),
    (200, try response(false, "public", "org/other"), false), (200, Data(), false),
  ] {
    try check(
      "GitHub \(code) expected \(expected)",
      Visibility.isPublic(status: code, data: data, slug: "org/example") == expected)
  }
  var requests = 0
  let cache = Visibility { _, reply in
    requests += 1
    reply(true)
  }
  _ = cache.confirmed("a/b") {}
  try check("cache hit", cache.confirmed("a/b") {} && requests == 1)
  try check(
    "expired cache fails closed",
    !cache.confirmed("a/b", now: Date().addingTimeInterval(122)) {} && requests == 2)
  try check("damaged config", (try? Config.decode(Data("{}".utf8))) == nil)
  config.updateSeconds = 1
  try check("unsafe rate", (try? Config.decode(JSONEncoder().encode(config))) == nil)
  var frames = Frames()
  let packet = Frames.encode(1, body)
  try check("partial IPC", try frames.append(packet.prefix(6)).isEmpty)
  try check("combined IPC", try frames.append(Data(packet.dropFirst(6)) + packet).count == 2)
  let local = dir.appendingPathComponent("Repo")
  func gitCommand(_ args: [String]) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    proc.arguments = args
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { throw Failed(name: "git") }
  }
  try gitCommand(["init", "-q", "-b", "main", local.path])
  try gitCommand([
    "-C", local.path, "remote", "add", "origin", "https://github.com/org/Example.git",
  ])
  let info = Git.read(local.path)
  try check(
    "Git project, branch and origin",
    info.project == "Repo" && info.branch == "main" && info.slug == "org/Example")
  try gitCommand(["-C", local.path, "symbolic-ref", "HEAD", "refs/heads/task-42"])
  try check("branch switch", Privacy.branch(Git.read(local.path).branch) == "task-42")
  if ProcessInfo.processInfo.environment["RPC_TEST_GITHUB"] == "1" {
    let live = Visibility()
    var finished = false
    _ = live.confirmed("octocat/Hello-World") { finished = true }
    let until = Date().addingTimeInterval(10)
    while !finished && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    try check("live public GitHub API", live.confirmed("octocat/Hello-World") {})
  }
  try socketChecks()
  let client = Discord()
  try check("Discord absent", (try? client.connect("1", paths: [dir.path + "/none"])) == nil)
}
