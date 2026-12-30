import Foundation
import MacProbe

final class Discovery {
  // libproc uses physical paths, including /private/var where URL may return /var.
  static func sessionRoot(_ home: String) -> String? {
    guard let path = realpath(home + "/sessions", nil) else { return nil }
    defer { free(path) }
    return String(cString: path) + "/"
  }
  private let root = sessionRoot(home)
  var writers = [String: pid_t]()
  var pids = Set<pid_t>()
  static var home: String {
    ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
  }
  static func scan() -> Discovery {
    let result = Discovery()
    discover(Unmanaged.passUnretained(result).toOpaque()) { ctx, pid, path in
      let scan = Unmanaged<Discovery>.fromOpaque(ctx!).takeUnretainedValue()
      scan.pids.insert(pid)
      if let path {
        let file = String(cString: path)
        if let root = scan.root, file.hasSuffix(".jsonl") && file.hasPrefix(root) {
          scan.writers[file] = pid
        }
      }
    }
    return result
  }
}
