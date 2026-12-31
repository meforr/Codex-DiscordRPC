import Foundation

enum Activity: String, Codable {
  case working = "Working"
  case thinking = "Thinking"
  case executing = "Executing commands"
  case editing = "Editing files"
  case approval = "Waiting for approval"
  case idle = "Idle"
}
typealias Object = [String: Any]

struct Session {
  var id: String
  var cwd: String
  var desktop: Bool
  var start: Date?
  var last: Date
  var model: String?
  var effort: String?
  var state: Activity = .working

  static func select(_ sessions: [Session], config: Config, now: Date) -> Session? {
    func rank(_ s: Session) -> Int {
      switch config.strategy {
      case .latest: return 0
      case .activeFirst: return s.state == .idle ? 0 : 1
      case .appFirst: return s.desktop ? 1 : 0
      case .cliFirst: return s.desktop ? 0 : 1
      }
    }
    let recent = sessions.filter {
      now.timeIntervalSince($0.last) < Double(config.idleSeconds)
        && $0.last <= now.addingTimeInterval(5)
    }.max {
      (rank($0), $0.last, $0.id) < (rank($1), $1.last, $1.id)
    }
    if let recent { return recent }
    guard config.showWhenOpen != false,
      var last = sessions.filter({ $0.last <= now }).max(by: { ($0.last, $0.id) < ($1.last, $1.id) }
      )
    else { return nil }
    last.state = .idle
    return last
  }
}

// Only event discriminators and a small set of metadata leave this parser.
struct Rollout {
  private static let clock: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private(set) var session: Session?
  private var pending = [String: Activity]()
  mutating func accept(_ line: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: line) as? Object,
      let kind = object["type"] as? String, let p = object["payload"] as? Object,
      let stamp = object["timestamp"] as? String,
      let time = Self.clock.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
    else { return }
    if kind == "session_meta" {
      guard let source = p["source"] as? String, ["vscode", "cli", "exec"].contains(source),
        let id = p["id"] as? String, UUID(uuidString: id) != nil,
        let cwd = p["cwd"] as? String, cwd.hasPrefix("/")
      else { return }
      let start = (p["timestamp"] as? String).flatMap {
        Self.clock.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
      }
      session = Session(
        id: id, cwd: cwd, desktop: source == "vscode", start: start, last: time, state: .idle)
      return
    }
    guard var s = session else { return }
    let type = p["type"] as? String
    switch kind {
    case "token_usage_record":
      // A late attach can miss turn_context in a long-running turn.
      guard s.model == nil, let model = p["model"] as? String else { return }
      session?.model = model
      return
    case "turn_context":
      s.model = p["model"] as? String
      s.effort = p["effort"] as? String
      if let cwd = p["cwd"] as? String, cwd.hasPrefix("/") { s.cwd = cwd }
      s.state = .working
    case "event_msg":
      switch type {
      case "task_started":
        pending.removeAll()
        s.state = .working
        s.model = nil
        s.effort = nil
      case "task_complete", "turn_aborted":
        pending.removeAll()
        s.state = .idle
      case "item_completed":
        guard let item = p["item"] as? Object else { return }
        if item["type"] as? String == "Reasoning" {
          s.state = .thinking
        } else {
          s.state = .working
        }
      default: return
      }
    case "response_item":
      switch type {
      case "reasoning": s.state = .thinking
      case "function_call", "custom_tool_call":
        let name = p["name"] as? String
        switch name {
        case "exec_command", "shell", "shell_command", "write_stdin": s.state = .executing
        case "apply_patch": s.state = .editing
        default: s.state = .working
        }
        if let id = p["call_id"] as? String { pending[id] = s.state }
      case "function_call_output", "custom_tool_call_output":
        if let id = p["call_id"] as? String { pending.removeValue(forKey: id) }
        s.state = .working
      case "message", "agent_message": s.state = .working
      default: return
      }
    default: return
    }
    if pending.values.contains(.editing) {
      s.state = .editing
    } else if pending.values.contains(.executing) {
      s.state = .executing
    }
    s.last = time
    session = s
  }
}

final class Tail {
  var parser = Rollout()
  private var offset: UInt64 = 0
  private var partial = Data()
  private var skipping = false
  private static let limit = 1024 * 1024
  // Search backwards only at attach. Context records are small relative to tool output.
  private func recoverContext(_ file: FileHandle, before boundary: UInt64) throws {
    let marker = Data("\"turn_context\"".utf8)
    var end = boundary
    var remainder = Data()
    // Include a record straddling the boundary between the search and the tail.
    try file.seek(toOffset: boundary)
    if let suffix = try file.read(upToCount: Self.limit), let first = suffix.firstIndex(of: 10) {
      remainder = Data(suffix[...first])
    }
    for _ in 0..<8 where end > 0 {
      let size = min(end, UInt64(Self.limit))
      end -= size
      try file.seek(toOffset: end)
      guard var data = try file.read(upToCount: Int(size)) else { return }
      data.append(remainder)
      if let newline = data.firstIndex(of: 10) {
        remainder = Data(data[...newline])
        var last = data.lastIndex(of: 10)!
        while last > newline,
          let match = data.range(of: marker, options: .backwards, in: newline..<last),
          let start = data[..<match.lowerBound].lastIndex(of: 10),
          let stop = data[match.upperBound...].firstIndex(of: 10)
        {
          let line = Data(data[(start + 1)..<stop])
          if let record = try? JSONSerialization.jsonObject(with: line) as? Object,
            record["type"] as? String == "turn_context"
          {
            parser.accept(line)
            return
          }
          last = start
        }
      } else {
        remainder = Data()
      }
    }
  }
  func update(_ path: String) throws {
    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? file.close() }
    let end = try file.seekToEnd()
    if offset > end {
      offset = 0
      parser = Rollout()
      partial.removeAll()
    }
    if offset == end { return }
    if offset == 0 || end - offset > UInt64(Self.limit * 2) {
      parser = Rollout()
      partial.removeAll()
      skipping = false
      offset = 0
      if end > UInt64(Self.limit * 2) {
        try file.seek(toOffset: 0)
        if let head = try file.read(upToCount: Self.limit), let newline = head.firstIndex(of: 10) {
          parser.accept(head.prefix(upTo: newline))
        }
        offset = end - UInt64(Self.limit)
        try recoverContext(file, before: offset)
        skipping = true
      }
    }
    try file.seek(toOffset: offset)
    while offset < end, let data = try file.read(upToCount: Int(min(65536, end - offset))),
      !data.isEmpty
    {
      offset += UInt64(data.count)
      var pos = data.startIndex
      for index in data.indices where data[index] == 10 {
        if !skipping && partial.count + index - pos <= Self.limit {
          partial.append(data[pos..<index])
          parser.accept(partial)
        }
        partial.removeAll(keepingCapacity: true)
        skipping = false
        pos = index + 1
      }
      if partial.count + data.endIndex - pos > Self.limit {
        skipping = true
        partial.removeAll()
      }
      if !skipping { partial.append(data[pos...]) }
    }
  }
}
