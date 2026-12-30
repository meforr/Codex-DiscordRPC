import Foundation

struct Git {
  var root: String
  var branch: String?
  var slug: String?
  var project: String { URL(fileURLWithPath: root).lastPathComponent }

  static func read(_ cwd: String) -> Git {
    func git(_ args: String...) -> String? {
      let task = Process()
      let pipe = Pipe()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      task.arguments = ["-C", cwd] + args
      task.environment = [
        "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0",
        "GIT_OPTIONAL_LOCKS": "0",
      ]
      task.standardOutput = pipe
      task.standardError = FileHandle.nullDevice
      task.standardInput = FileHandle.nullDevice
      do {
        try task.run()
        let timeout = DispatchWorkItem {
          if task.isRunning { task.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: timeout)
        defer { timeout.cancel() }
        let data = try pipe.fileHandleForReading.read(upToCount: 8192)
        try pipe.fileHandleForReading.close()
        task.waitUntilExit()
        guard task.terminationStatus == 0, let data, var line = String(data: data, encoding: .utf8),
          line.last == "\n"
        else { return nil }
        line.removeLast()
        return line.contains("\n") ? nil : line
      } catch { return nil }
    }
    guard let root = git("rev-parse", "--show-toplevel") else { return Git(root: cwd) }
    return Git(
      root: root, branch: git("symbolic-ref", "--short", "HEAD"),
      slug: git("remote", "get-url", "origin").flatMap(github))
  }

  static func github(_ url: String) -> String? {
    guard
      let prefix = ["https://github.com/", "git@github.com:", "ssh://git@github.com/"].first(
        where: url.hasPrefix)
    else { return nil }
    var slug = String(url.dropFirst(prefix.count))
    if slug.hasSuffix(".git") { slug.removeLast(4) }
    let parts = slug.components(separatedBy: "/")
    guard parts.count == 2,
      parts[0].range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,38}$", options: .regularExpression) != nil,
      parts[1].range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil,
      ![".", ".."].contains(parts[1]), parts.allSatisfy({ Privacy.safe($0) != nil })
    else { return nil }
    return slug
  }
}
