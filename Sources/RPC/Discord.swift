import Foundation
import MacProbe

struct Frames {
  private var buffer = Data()
  static func encode(_ opcode: UInt32, _ body: Data) -> Data {
    var header = [opcode.littleEndian, UInt32(body.count).littleEndian]
    return header.withUnsafeMutableBytes { Data($0) } + body
  }
  mutating func append(_ bytes: Data) throws -> [(UInt32, Data)] {
    buffer.append(bytes)
    var frames = [(UInt32, Data)]()
    while buffer.count >= 8 {
      let header = buffer.withUnsafeBytes {
        ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
      }
      let count = Int(UInt32(littleEndian: header.1))
      guard count <= 1024 * 1024 else { throw Failure.ipc }
      if buffer.count < count + 8 { break }
      frames.append((UInt32(littleEndian: header.0), Data(buffer.dropFirst(8).prefix(count))))
      buffer.removeFirst(count + 8)
    }
    return frames
  }
}

final class Discord {
  static var sockets: [String] {
    let env = ProcessInfo.processInfo.environment
    let dirs =
      ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"].compactMap { env[$0] } + [
        NSTemporaryDirectory(), "/tmp",
      ]
    var seen = Set<String>()
    return dirs.filter { $0.hasPrefix("/") }.flatMap { dir in
      (0...9).map { URL(fileURLWithPath: dir).appendingPathComponent("discord-ipc-\($0)").path }
    }.filter { seen.insert($0).inserted }
  }
  static func probe() -> Bool {
    for path in sockets {
      let fd = open_ipc(path)
      if fd >= 0 {
        close(fd)
        return true
      }
    }
    return false
  }
  private var fd: Int32 = -1
  private var reader: DispatchSourceRead?
  private var frames = Frames()
  private var nonce: String?
  private var deadline = Date.distantFuture
  private(set) var ready = false
  private(set) var sent: Presence?
  private(set) var acknowledged = false
  var changed: () -> Void = {}
  var failed: () -> Void = {}
  var connected: Bool { fd >= 0 }
  func connect(_ applicationID: String, paths: [String] = Discord.sockets) throws {
    guard !connected else { return }
    for path in paths {
      fd = open_ipc(path)
      if fd >= 0 { break }
    }
    guard connected else { throw Failure.ipc }
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setEventHandler { [weak self] in self?.receive() }
    source.setCancelHandler { [fd] in close(fd) }
    reader = source
    source.resume()
    try writeFrame(0, JSONSerialization.data(withJSONObject: ["v": 1, "client_id": applicationID]))
    deadline = Date().addingTimeInterval(10)
  }
  private func writeFrame(_ opcode: UInt32, _ data: Data) throws {
    let frame = Frames.encode(opcode, data)
    let n = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, frame.count) }
    guard n == frame.count else { throw Failure.ipc }
  }
  private func receive() {
    guard connected else { return }
    var bytes = [UInt8](repeating: 0, count: 16384)
    let n = Darwin.read(fd, &bytes, bytes.count)
    if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
    do {
      guard n > 0 else { throw Failure.ipc }
      for (op, data) in try frames.append(Data(bytes.prefix(n))) {
        if op == 3 {
          try writeFrame(4, data)
          continue
        }
        if op == 4 { continue }
        guard op == 1, let message = try JSONSerialization.jsonObject(with: data) as? Object,
          message["evt"] as? String != "ERROR"
        else { throw Failure.ipc }
        if message["evt"] as? String == "READY" && !ready {
          ready = true
          deadline = .distantFuture
          changed()
        } else if let nonce,
          message["nonce"] as? String == nonce && message["cmd"] as? String == "SET_ACTIVITY"
        {
          self.nonce = nil
          acknowledged = true
          deadline = .distantFuture
          changed()
        }
      }
    } catch {
      disconnect()
      failed()
    }
  }
  func check() throws { if Date() > deadline { throw Failure.ipc } }
  func publish(_ presence: Presence?) throws {
    guard ready, sent != presence, nonce == nil || presence == nil else { return }
    let id = UUID().uuidString
    var activity: Any = NSNull()
    if let presence {
      activity = try JSONSerialization.jsonObject(with: JSONEncoder().encode(presence))
    }
    let args: Object = ["pid": Int(getpid()), "activity": activity]
    let body: Object = ["cmd": "SET_ACTIVITY", "args": args, "nonce": id]
    try writeFrame(1, JSONSerialization.data(withJSONObject: body))
    nonce = id
    sent = presence
    acknowledged = false
    deadline = Date().addingTimeInterval(10)
  }
  func disconnect() {
    if ready && sent != nil { try? publish(nil) }
    reader?.cancel()
    reader = nil
    fd = -1
    ready = false
    frames = Frames()
    nonce = nil
    sent = nil
    acknowledged = false
    deadline = .distantFuture
  }
  deinit { disconnect() }
}
