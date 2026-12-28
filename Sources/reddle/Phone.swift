import CoreImage
import Foundation
import ReddleCore

/// Turns the connection for the iPhone on and off: a server that starts by itself, and an address only this person's devices can open.
struct Phone {
  static let label = "app.reddle.phone"
  /// On this Mac only. Tests take another, as a real one may be running.
  static let port = Tools.folder == nil ? 41780 : Int(env["REDDLE_PHONE_PORT"] ?? "") ?? 41780
  /// The first address to try. 443 often belongs to something else.
  static let first = 8444

  struct Status: Encodable {
    var on: Bool
    /// What to scan or type on the phone.
    var address: String?
    /// Whether the server answers.
    var running: Bool
    /// What stands in the way, in words for the user.
    var problem: String?
    /// True when this is off, but Tailscale still leads to the port that was used. Turning it off again clears that up.
    var stray: Bool?
  }

  let store: Store
  private let tailscale = Tailscale()
  private var base: String { "http://127.0.0.1:\(Phone.port)" }
  /// Where Tailscale has to lead. The last part shows the server that it is Tailscale who asks.
  private var target: String { "\(base)/\(store.lasting("phone.key"))" }
  private var agent: URL {
    let base = Tools.folder.map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/LaunchAgents")
    return base.appendingPathComponent("\(Phone.label).plist")
  }
  private var isOn: Bool { FileManager.default.fileExists(atPath: agent.path) }
  private var domain: String { "gui/\(getuid())" }
  private func launchctl(_ args: String...) -> Int32 { (try? Tools.run(Tools.folder.map { $0 + "/launchctl" } ?? "/bin/launchctl", args).status) ?? -1 }
  /// The addresses that lead to the port of this server, with an old last part too.
  private func ours(_ all: [Int: String]) -> [Int: String] { all.filter { $0.value == base || $0.value.hasPrefix(base + "/") } }

  func status() -> Status {
    let on = isOn
    do {
      let s = try tailscale.state()
      let mine = ours(s.running ? try tailscale.serving() : (try? tailscale.serving()) ?? [:])
      let port = on ? mine.first { $0.value == target }?.key : nil
      let address = port.map { "https://\(s.name)\($0 == 443 ? "" : ":\($0)")" }
      let problem: String? =
        if !s.running { "Tailscale is off on this Mac. Open Tailscale and turn it on." } else if on && port == nil { "Tailscale no longer leads to Reddle. Turn this on again." }
        else if !on && !mine.isEmpty { "Reddle is off, but Tailscale still leads to the port it used. Turn this off again." } else { nil }
      return Status(on: on, address: address, running: on && answers(), problem: problem, stray: !on && !mine.isEmpty ? true : nil)
    } catch { return Status(on: on, address: nil, running: on && answers(), problem: error.localizedDescription) }
  }

  /// Whether it is this Reddle that answers there, and not something that took the port.
  func answers() -> Bool {
    let nonce = UUID().uuidString, want = Server.proof(store.lasting("phone.proof"), UInt16(Phone.port), nonce)
    var r = URLRequest(url: URL(string: "\(base)/proof?nonce=\(nonce)")!)
    r.timeoutInterval = 2
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var ok = false
    URLSession.shared.dataTask(with: r) { d, _, _ in ok = d == Data(want.utf8); done.signal() }.resume()
    done.wait()
    return ok
  }

  func turnOn(port wanted: Int?) throws -> Status {
    let s = try tailscale.state()
    guard s.running else { throw ReddleError("Tailscale is off on this Mac. Open Tailscale and turn it on.") }
    guard s.owner != nil else { throw ReddleError("Tailscale does not say who this Mac belongs to, so Reddle cannot tell your iPhone from others. This happens when the Mac has a tag instead of an owner.") }
    guard s.https else { throw ReddleError("Turn on HTTPS certificates in Tailscale, then try again: https://login.tailscale.com/admin/dns") }
    let used = try tailscale.serving(), mine = ours(used)
    if let w = wanted, used[w] != nil, mine[w] == nil { throw ReddleError("Port \(w) already leads to another service. Pick another with --port.") }
    guard let port = wanted ?? mine.keys.min() ?? (Phone.first..<(Phone.first + 20)).first(where: { used[$0] == nil }) else { throw ReddleError("No free port. Pick one with --port.") }

    // The server comes first, so Tailscale never leads to a port where something else listens.
    let was = isOn
    do {
      // Tailscale is told the secret on a command line, where others on this Mac could see it. It only holds until the next time.
      store.set("phone.key", UUID().uuidString.lowercased())
      try startAgent()
      guard (0..<40).contains(where: { _ in answers() || { Thread.sleep(forTimeInterval: 0.15); return false }() }) else {
        throw ReddleError("The Reddle server did not start. Something else may use port \(Phone.port). Its log is \(store.home.appendingPathComponent("phone.log").path)")
      }
      for p in mine.keys where p != port { try serve(p, "off") }
      try serve(port, target)
    } catch {
      if !was { stopAgent() }
      throw error
    }
    return status()
  }

  /// Has Tailscale lead a port to `to`, or nowhere with "off".
  private func serve(_ port: Int, _ to: String) throws {
    let r = try Tools.run(Tailscale.tool ?? "", ["serve"] + (to == "off" ? [] : ["--bg"]) + ["--https=\(port)", to], seconds: 30)
    if r.status != 0 {
      // The CLI may echo its arguments. Keep the private proxy path out of diagnostics.
      var message = (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)
      if to != "off", let key = URL(string: to)?.lastPathComponent, !key.isEmpty {
        message = message.replacingOccurrences(of: key, with: "redacted")
      }
      throw ReddleError("Tailscale said: \(Store.plain(message, limit: 400))")
    }
  }

  private func startAgent() throws {
    let exe = Phone.tool(), home = store.home
    var plist: [String: Any] = [
      "Label": Phone.label, "ProgramArguments": [exe.path, "serve", "--port", "\(Phone.port)"], "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 5, "ProcessType": "Interactive",
      "StandardErrorPath": home.appendingPathComponent("phone.log").path,
    ]
    if home.path != URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".reddle").path { plist["EnvironmentVariables"] = ["REDDLE_HOME": home.path] }
    try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: agent, options: .atomic)
    _ = launchctl("bootout", "\(domain)/\(Phone.label)")
    // The old one needs a moment to go.
    for i in 0..<20 {
      if launchctl("bootstrap", domain, agent.path) == 0 { return }
      Thread.sleep(forTimeInterval: 0.1 + Double(i) * 0.02)
    }
    throw ReddleError("macOS did not start the Reddle server. See if Reddle is allowed in System Settings > General > Login Items & Extensions.")
  }
  private func stopAgent() {
    _ = launchctl("bootout", "\(domain)/\(Phone.label)")
    try? FileManager.default.removeItem(at: agent)
  }

  func turnOff() throws -> Status {
    stopAgent()
    store.set("phone.key", nil)
    do {
      for p in ours(try tailscale.serving()).keys { try serve(p, "off") }
    } catch {
      throw ReddleError("The Reddle server is off, but Tailscale could not be told and still leads to its port. Open the Tailscale app on this Mac, then turn this off again.")
    }
    return Status(on: false, address: nil, running: false, problem: nil)
  }

  /// The command inside the app, by the path that stays when the app is updated.
  static func tool() -> URL {
    let app = URL(fileURLWithPath: "/Applications/Reddle.app/Contents/Helpers/reddle")
    let me = realExecutable()
    return me.path == app.resolvingSymlinksInPath().path ? app : me
  }

  /// A QR code for the terminal, two rows to a line.
  static func code(_ text: String) -> String {
    let f = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8), "inputCorrectionLevel": "M"])
    guard let img = f?.outputImage, let cg = CIContext().createCGImage(img, from: img.extent) else { return "" }
    let w = cg.width, h = cg.height, edge = 2
    var px = [UInt8](repeating: 255, count: w * h)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return "" }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    func light(_ x: Int, _ y: Int) -> Bool { x < 0 || y < 0 || x >= w || y >= h || px[y * w + x] > 127 }
    return stride(from: -edge, to: h + edge, by: 2).map { y in
      // White on black, so it also scans in a dark terminal.
      "\u{1B}[97;40m" + (-edge..<(w + edge)).map { x in light(x, y) ? (light(x, y + 1) ? "\u{2588}" : "\u{2580}") : (light(x, y + 1) ? "\u{2584}" : " ") }.joined() + "\u{1B}[0m"
    }.joined(separator: "\n")
  }
}

extension CLI {
  /// Runs until it is stopped. `reddle phone on` lets macOS do that.
  func serve() throws {
    try a.allow("port", "local")
    guard let port = UInt16(a["port"] ?? "\(Phone.port)") else { throw ReddleError("--port must be a number up to 65535") }
    signal(SIGPIPE, SIG_IGN)
    let server = Server(store: store, tailscale: Tailscale(), local: a.has("local"))
    try server.start(port: port) { r in
      switch r {
      case .success(let p): print("Reddle listens on http://127.0.0.1:\(p)")
      case .failure(let e):
        err("reddle: Could not listen on port \(port): \(e.localizedDescription)")
        exit(1)
      }
    }
    withExtendedLifetime(server) { dispatchMain() }
  }

  func phone() throws {
    try a.allow("port")
    let p = Phone(store: store), s: Phone.Status
    switch rest.first {
    case nil: s = p.status()
    case "on":
      let port = try a["port"].map { t -> Int in
        guard let n = Int(t), (1...65535).contains(n) else { throw ReddleError("--port must be a number up to 65535") }
        return n
      }
      s = try p.turnOn(port: port)
    case "off": s = try p.turnOff()
    default: throw ReddleError("Usage: reddle phone [on [--port N] | off]")
    }
    if json { return printJSON(s) }
    guard s.on else { return print("Your iPhone cannot connect. Turn it \(s.stray == true ? "off again with: reddle phone off" : "on with: reddle phone on")\(s.problem.map { "\n\($0)" } ?? "")") }
    if let u = s.address { print("\(Phone.code(u))\n\nScan this with the Reddle app on your iPhone, or type the address:\n\(u)\n\nOnly devices signed in to Tailscale as you can open it.") }
    if let why = s.problem ?? (s.running ? nil : "The server does not answer yet. Its log is \(store.home.appendingPathComponent("phone.log").path)") { print("\n\(why)") }
  }
}
