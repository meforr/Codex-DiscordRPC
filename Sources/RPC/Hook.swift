import Foundation

// Optional observer. Never reply with a permission decision.
struct Hook: Codable {
  let state: Activity
  let date: Date
  static func url(_ id: String) -> URL {
    Paths.folder.appendingPathComponent("hook-" + id + ".json")
  }
  static func parse(_ data: Data) -> (String, Hook)? {
    struct Input: Decodable {
      enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case hookEventName = "hook_event_name"
        case toolName = "tool_name"
      }
      let sessionID: String
      let hookEventName: String
      let toolName: String?
    }
    guard let input = try? JSONDecoder().decode(Input.self, from: data),
      UUID(uuidString: input.sessionID) != nil
    else { return nil }
    let state: Activity
    switch input.hookEventName {
    case "PermissionRequest": state = .approval
    case "PreToolUse":
      switch input.toolName {
      case "Bash": state = .executing
      case "apply_patch": state = .editing
      default: state = .working
      }
    case "PostToolUse": state = .working
    case "Stop", "Interrupt": state = .idle
    default: return nil
    }
    return (input.sessionID, Hook(state: state, date: Date()))
  }
  static func record() throws {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let (id, hook) = parse(data) else { return }
    try JSONEncoder().encode(hook).write(to: url(id), options: .atomic)
  }
  static func apply(_ original: Session) -> Session {
    guard let data = try? Data(contentsOf: url(original.id)),
      let hook = try? JSONDecoder().decode(Self.self, from: data),
      hook.date > original.last
    else { return original }
    var s = original
    s.state = hook.state
    s.last = hook.date
    return s
  }
}
