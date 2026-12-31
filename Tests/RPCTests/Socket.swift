import Foundation

#if !STANDALONE
  @testable import RPC
#endif

// Exercise the real transport without ever falling back to the user's Discord.
func socketChecks() throws {
  let path = "/tmp/rpc-" + UUID().uuidString
  let listener = socket(AF_UNIX, SOCK_STREAM, 0)
  defer {
    close(listener)
    unlink(path)
  }
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  _ = withUnsafeMutableBytes(of: &addr.sun_path) { Data(path.utf8).copyBytes(to: $0) }
  let bound = withUnsafePointer(to: &addr) { p in
    p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard bound == 0, listen(listener, 1) == 0 else { throw Failed(name: "listen") }
  func waitFor(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(2)
    while !condition() && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return condition()
  }
  func readPacket(_ fd: Int32) throws -> (UInt32, Object) {
    var bytes = [UInt8](repeating: 0, count: 8192)
    var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&pollFD, 1, 1000) > 0 else { throw Failed(name: "missing frame") }
    let n = Darwin.read(fd, &bytes, bytes.count)
    var frames = Frames()
    guard n > 0, let (op, body) = try frames.append(Data(bytes.prefix(n))).first,
      let obj = try JSONSerialization.jsonObject(with: body) as? Object
    else { throw Failed(name: "bad frame") }
    return (op, obj)
  }
  func sendPacket(_ fd: Int32, _ body: Object, _ op: UInt32 = 1) throws {
    let data = Frames.encode(op, try JSONSerialization.data(withJSONObject: body))
    guard data.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, data.count) }) == data.count
    else { throw Failed(name: "send") }
  }
  var config = Config()
  config.applicationID = "123456789012345678"
  config.logLevel = .error
  var sessions = [Session(id: "one", cwd: "/tmp", desktop: true, last: Date())]
  let service = Service(config, sockets: [path]) { sessions }
  func connect() throws -> Int32 {
    service.tick()
    guard service.discord.connected else { throw Failed(name: "connection") }
    let peer = accept(listener, nil, nil)
    let (op, hello) = try readPacket(peer)
    try check("IPC handshake", op == 0 && hello["client_id"] as? String == config.applicationID)
    try sendPacket(peer, ["evt": "READY"])
    try check("READY", waitFor { service.discord.ready })
    return peer
  }
  func publish(_ peer: Int32) throws {
    service.tick()
    let (_, request) = try readPacket(peer)
    try check(
      "SET_ACTIVITY",
      request["cmd"] as? String == "SET_ACTIVITY"
        && (request["args"] as? Object)?["activity"] is Object)
    let activity = (request["args"] as? Object)?["activity"] as? Object
    try check(
      "Codex asset key", (activity?["assets"] as? Object)?["large_image"] as? String == "codex")
    try sendPacket(peer, ["cmd": "SET_ACTIVITY", "nonce": request["nonce"]!])
    try check("nonce acknowledged", waitFor { service.discord.acknowledged })
  }
  var peer = try connect()
  try publish(peer)
  try sendPacket(peer, ["ping": true], 3)
  RunLoop.main.run(until: Date().addingTimeInterval(0.1))
  try check("PONG", try readPacket(peer).0 == 4)
  sessions[0].model = "changed"
  service.tick()
  try check("rate limit", service.discord.sent?.state == nil)
  close(peer)
  try check("Discord shutdown", waitFor { !service.discord.connected })
  peer = try connect()
  service.sleep()
  try check("sleep disconnect", !service.discord.connected)
  close(peer)
  sessions = [
    Session(id: "two", cwd: "/tmp", desktop: false, last: Date().addingTimeInterval(-3600))
  ]
  service.wake()
  peer = try connect()
  defer { close(peer) }
  try publish(peer)
  try check("wake restores idle presence", service.discord.sent?.details == "Idle · tmp")
  sessions = []
  service.tick()
  let (_, clear) = try readPacket(peer)
  try check("Codex exit clears activity", (clear["args"] as? Object)?["activity"] is NSNull)
}
