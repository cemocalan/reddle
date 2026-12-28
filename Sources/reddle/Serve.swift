import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import ReddleCore
import SystemConfiguration
import UniformTypeIdentifiers

/// Gives the phone the same data the Mac app shows. Only listens on this Mac. `tailscale serve` lets the phone in and says who it is.
final class Server: @unchecked Sendable {
  private let store: Store
  /// The only place that touches the data.
  private let work = DispatchQueue(label: "reddle.data")
  private let pictures = OperationQueue()
  private let tailscale: Tailscale
  /// Lets programs on this Mac in without Tailscale, for the simulator and tests.
  private let local: Bool
  private var http: HTTP?
  /// Stays with the data, so the phone notices when another data folder answers.
  private let id: String
  /// `tailscale serve` puts this in front of every path. Nobody else on this Mac knows it, so nobody else can say that they are Tailscale.
  private let key: String
  private let proof: String
  private var port: UInt16 = 0

  // All of these belong to `work`.
  private var count = 0
  private var seen: Int64 = 0
  private var listeners: [ObjectIdentifier: HTTP.Stream] = [:]
  private var timer: DispatchSourceTimer?
  private var beat = 0
  private var awake: NSObjectProtocol?

  init(store: Store, tailscale: Tailscale, local: Bool) {
    (self.store, self.tailscale, self.local) = (store, tailscale, local)
    pictures.maxConcurrentOperationCount = 2
    pictures.qualityOfService = .userInitiated
    seen = store.db.dataVersion
    (id, key, proof) = (store.lasting("phone.library"), store.lasting("phone.key"), store.lasting("phone.proof"))
  }

  func start(port: UInt16, ready: @escaping (Result<UInt16, Error>) -> Void) throws {
    self.port = port
    http = try HTTP(port: port, refusal: { [weak self] r in self?.refusal(r) }, answer: { [weak self] r, done in self?.route(r, done) })
    http?.start(ready: ready)
  }

  // MARK: who may ask

  /// Only who can read this data folder can say this, so `reddle phone` knows that it is this server, and not another program that took the port.
  static func proof(_ key: String, _ port: UInt16, _ nonce: String) -> String {
    HMAC<SHA256>.authenticationCode(for: Data("\(port):\(nonce)".utf8), using: SymmetricKey(data: Data(key.utf8))).map { String(format: "%02x", $0) }.joined()
  }

  /// Nil when this request may go on, or why not.
  private func refusal(_ r: HTTP.Request) -> HTTP.Response? {
    let host = (r.headers["host"] ?? "").lowercased(), name = host.split(separator: ":").first.map(String.init) ?? ""
    // A web page can point a name of its own at this Mac. It cannot make the browser say one of these.
    guard name == "127.0.0.1" || name == "localhost" || name.hasSuffix(".ts.net") else { return Server.problem(403, "This address is not Reddle's.") }
    if r.path == "/proof", let n = r.query["nonce"], Remote.plain(n) { return HTTP.Response(headers: ["Content-Type": "text/plain"], body: .data(Data(Server.proof(proof, port, n).utf8))) }
    guard let who = r.headers["tailscale-user-login"] else {
      return local && !name.hasSuffix(".ts.net") ? nil : Server.problem(403, "Tailscale did not say who is asking.")
    }
    guard r.path == "/\(key)" || r.path.hasPrefix("/\(key)/") else { return Server.problem(403, "Tailscale has an old address for Reddle. Turn the iPhone connection on again on your Mac.") }
    guard let owner = tailscale.owner() else { return Server.problem(503, "Tailscale is not running on the Mac.") }
    return who.lowercased() == owner.lowercased() ? nil : Server.problem(403, "This Reddle belongs to someone else in this tailnet.")
  }

  private func route(_ r: HTTP.Request, _ done: @escaping (HTTP.Response) -> Void) {
    let path = r.path.hasPrefix("/\(key)") ? String(r.path.dropFirst(key.count + 1)) : r.path
    if ["", "/"].contains(path), r.method == "GET" { return done(Server.page) }
    // Browsers ask first before they send a header like this one, and nobody says yes.
    guard let v = r.headers[Remote.header.lowercased()] else { return done(Server.problem(403, "Use the Reddle app on your iPhone.")) }
    guard Int(v) == Remote.version else { return done(Server.problem(426, (Int(v) ?? 0) > Remote.version ? "Update Reddle on your Mac." : "Update Reddle on your iPhone.")) }
    if let wanted = r.headers[Remote.library.lowercased()], wanted != id { return done(Server.problem(409, "Another Reddle answers at this address. Scan the code on your Mac again.")) }
    let parts = path.split(separator: "/").map(String.init)
    switch (r.method, parts.first, parts.count) {
    case ("GET", "api", 2) where parts[1] == "hello": done(Server.json(Remote.Hello(id: id, name: Server.macName)))
    case ("GET", "api", 2) where parts[1] == "events": listen(done)
    case ("GET", "api", 2) where parts[1] == "library": data(r, done) { try self.store.library().map(\.forPhone) }
    case ("GET", "api", 3) where parts[1] == "versions": data(r, done) { try self.workspace(parts[2]) }
    case ("POST", "api", 2) where parts[1] == "changes": change(r, done)
    case ("POST", "api", 2) where parts[1] == "handoff": handOff(r, done)
    case ("GET", "media", 3), ("HEAD", "media", 3): media(r, parts[1], parts[2], done)
    default: done(Server.problem(404, "There is nothing here."))
    }
  }

  // MARK: data

  private struct Gone: Error {}

  private func workspace(_ ref: String) throws -> Workspace {
    guard let p = Store.parse(ref), p.table == "version", let v = try store.getVersion(ref), v.archivedAt == nil, try store.deleted(ref) == nil else { throw Gone() }
    var ws = try store.workspace(ref).forPhone
    for i in ws.screens.indices {
      for j in ws.screens[i].captures.indices {
        let stem = (ws.screens[i].captures[j].media as NSString).deletingPathExtension.split(separator: "/").last.map(String.init) ?? ""
        let small = store.smallDir.appendingPathComponent("\(stem)-480.jpg")
        if let n = try? small.resourceValues(forKeys: [.fileSizeKey]).fileSize { ws.screens[i].captures[j].smallBytes = Int64(n) }
      }
    }
    return ws
  }

  /// Answers with what `read` finds, or with "same as you have".
  private func data<T: Encodable>(_ r: HTTP.Request, _ done: @escaping (HTTP.Response) -> Void, _ read: @escaping () throws -> T) {
    work.async { [self] in
      done(
        Server.tried {
          look()
          var res = Server.json(try read())
          guard case .data(let d) = res.body else { return res }
          let tag = "\"\(Server.fingerprint(d))\""
          res.headers["ETag"] = tag
          return r.headers["if-none-match"] == tag ? HTTP.Response(status: 304, headers: res.headers) : res
        })
    }
  }

  private func change(_ r: HTTP.Request, _ done: @escaping (HTTP.Response) -> Void) {
    guard let asked = try? r.json(Remote.Changes.self) else { return done(Server.problem(400, "The Mac did not understand these changes. Update Reddle on your Mac.")) }
    work.async { [self] in
      done(
        Server.tried {
          look()
          let out = try store.perform(asked.changes)
          if !asked.changes.isEmpty { count += 1; tell() }
          readText(asked.changes, out)
          return Server.json(Remote.Changed(out, workspace: try asked.showing.flatMap { v in do { return try workspace(v) } catch is Gone { return nil } }))
        })
    }
  }

  private func handOff(_ r: HTTP.Request, _ done: @escaping (HTTP.Response) -> Void) {
    guard let asked = try? r.json(Remote.HandOff.self) else { return done(Server.problem(400, "The Mac did not understand this.")) }
    work.async { [self] in
      done(
        Server.tried {
          _ = try workspace(asked.versionId)
          let out = try store.createHandoff(versionId: asked.versionId, noteIds: asked.noteIds, scope: asked.scope, sent: false)
          return Server.json(Remote.Prompt(prompt: out.prompt, handoff: out.handoff.id, notes: out.handoff.noteIds, at: out.handoff.createdAt))
        })
    }
  }

  /// Reads the words on captures that got a mark, so agents have them at once. In a process of its own, as the first read on a Mac is slow.
  private func readText(_ changes: [Change], _ out: [Change.Outcome]) {
    let marked = zip(changes, out).compactMap { c, o -> String? in if case .add(let d) = c.act, o.problem == nil, !d.marks.isEmpty { d.captureId } else { nil } }
    let need = Set(marked).filter { id in (try? store.getCapture(id)).flatMap { $0 }.map { $0.kind == .image && !store.hasText($0) } ?? false }
    guard !need.isEmpty, env["REDDLE_READ"] != "0" else { return }
    let p = Process()
    p.executableURL = realExecutable()
    p.arguments = ["read-text"] + need.sorted()
    (p.standardOutput, p.standardError, p.qualityOfService) = (FileHandle.nullDevice, FileHandle.nullDevice, .utility)
    try? p.run()
  }

  // MARK: telling the phone

  /// Notices what the app and agents did.
  private func look() {
    let now = store.db.dataVersion
    if now != seen { (seen, count) = (now, count + 1); tell() }
  }
  private func tell() { for l in listeners.values { l.send("data: \(count)\n\n") } }

  private func listen(_ done: @escaping (HTTP.Response) -> Void) {
    work.async { [self] in
      let s = HTTP.Stream()
      let key = ObjectIdentifier(s)
      listeners[key] = s
      s.onClose = { [weak self] in self?.work.async { self?.listeners[key] = nil; self?.rest() } }
      look()
      s.send("data: \(count)\n\n")
      done(HTTP.Response(headers: ["Content-Type": "text/event-stream"], body: .events(s)))
      // A Mac that falls asleep in the middle of a review is no use.
      if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Reviewing on iPhone") }
      guard timer == nil else { return }
      let t = DispatchSource.makeTimerSource(queue: work)
      t.schedule(deadline: .now() + 0.4, repeating: 0.4, leeway: .milliseconds(100))
      t.setEventHandler { [weak self] in
        guard let self else { return }
        self.look()
        self.beat += 1
        if self.beat % 25 == 0 { for l in self.listeners.values { l.send(": still here\n\n") } }  // every 10 seconds
      }
      t.resume()
      timer = t
    }
  }
  /// Nobody listens, so there is nothing to watch for.
  private func rest() {
    guard listeners.isEmpty else { return }
    timer?.cancel()
    timer = nil
    if let a = awake { ProcessInfo.processInfo.endActivity(a) }
    awake = nil
  }

  // MARK: pictures

  /// The file itself, or a small JPEG of it with `?w=480`. A file never changes, as its name comes from what is in it.
  private func media(_ r: HTTP.Request, _ folder: String, _ name: String, _ done: @escaping (HTTP.Response) -> Void) {
    let hex = Set("0123456789abcdef"), dot = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    let known = folder.count == 2 && folder.allSatisfy(hex.contains) && dot.count == 2 && dot[0].count == 24 && dot[0].allSatisfy(hex.contains) && dot[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    let url = store.mediaDir.appendingPathComponent("\(folder)/\(name)")
    guard known, FileManager.default.fileExists(atPath: url.path) else { return done(Server.problem(404, "This file is no longer there.")) }
    let forever = ["Cache-Control": "private, max-age=31536000, immutable"]
    guard let asked = r.query["w"] else {
      let type = UTType(filenameExtension: dot[1])?.preferredMIMEType ?? "application/octet-stream"
      return done(HTTP.Response(headers: forever.merging(["Content-Type": type]) { $1 }, body: .file(url)))
    }
    guard let w = Int(asked), Remote.widths.contains(w) else { return done(Server.problem(400, "This is not a width.")) }
    let small = store.smallDir.appendingPathComponent("\(dot[0])-\(w).jpg")
    let answer = HTTP.Response(headers: forever.merging(["Content-Type": "image/jpeg"]) { $1 }, body: .file(small))
    if FileManager.default.fileExists(atPath: small.path) { return done(answer) }
    pictures.addOperation { done(autoreleasepool { Server.shrink(url, to: w, into: small) } ? answer : Server.problem(415, "The Mac could not read this capture.")) }
  }

  static func shrink(_ url: URL, to width: Int, into dest: URL) -> Bool {
    guard let info = try? Media.probe(url), info.width > 0, info.height > 0 else { return false }
    // `maxPixel` limits the long edge, and a long page still needs a readable width.
    let edge = min(8000, max(width, width * info.height / info.width))
    guard let img = info.kind == .video ? Media.frame(url, at: 0, maxPixel: edge) : Media.image(url, maxPixel: edge) else { return false }
    let out = NSMutableData()
    guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(to, img, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    guard CGImageDestinationFinalize(to) else { return false }
    try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return (try? (out as Data).write(to: dest, options: .atomic)) != nil
  }

  // MARK: answers

  static func json<T: Encodable>(_ v: T) -> HTTP.Response {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return HTTP.Response(headers: ["Content-Type": "application/json", "Cache-Control": "no-store"], body: .data((try? e.encode(v)) ?? Data()))
  }
  static func problem(_ status: Int, _ text: String) -> HTTP.Response {
    var r = json(Remote.Problem(error: text))
    r.status = status
    return r
  }
  static func tried(_ body: () throws -> HTTP.Response) -> HTTP.Response {
    do { return try body() } catch is Gone { return problem(404, "This version is no longer there.") } catch {
      return problem(500, error.localizedDescription.components(separatedBy: "\n")[0])
    }
  }
  static func fingerprint(_ d: Data) -> String {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    d.withUnsafeBytes { for b in $0 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 } }
    return String(h, radix: 16) + "-" + String(d.count, radix: 16)
  }
  static var macName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName }

  /// What a camera or browser sees at the address in the code.
  static let page = HTTP.Response(
    headers: ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"],
    body: .data(
      Data(
        """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Reddle</title>
        <style>:root{color-scheme:light dark}body{font:17px/1.45 -apple-system,sans-serif;margin:0;min-height:100svh;display:grid;place-content:center;justify-items:start;padding:24px;gap:16px;background:light-dark(#edeff1,#232528);color:light-dark(#23262b,#f2f3f5)}h1{font-size:28px;margin:0}p{margin:0;max-width:30ch;color:light-dark(#60646b,#b9bdc5)}a{background:light-dark(#23262b,#f2f3f5);color:light-dark(#fcfcfd,#303236);padding:13px 20px;border-radius:12px;text-decoration:none;font-weight:600}</style>
        <h1>Reddle is running</h1><p>Open this Mac in the Reddle app on your iPhone.</p><a id="o" href="#">Open Reddle</a>
        <script>document.getElementById("o").href="reddle://connect?to="+encodeURIComponent(location.origin)</script></html>
        """.utf8)))
}

// MARK: - Tailscale

/// The Tailscale command on this Mac.
final class Tailscale: @unchecked Sendable {
  struct State { var running: Bool; var name: String; var https: Bool; var owner: String? }
  private let lock = NSLock()
  private var known: (owner: String?, at: Date)?

  static let tool: String? = {
    let all = [Tools.folder.map { $0 + "/tailscale" }, "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
    return all.compactMap { $0 }.first(where: FileManager.default.isExecutableFile)
  }()

  /// The person this Mac belongs to. Asked again now and then, as it changes when someone signs in as someone else.
  func owner() -> String? {
    lock.lock()
    defer { lock.unlock() }
    if let k = known, Date().timeIntervalSince(k.at) < (k.owner == nil ? 3 : 300) { return k.owner }
    let o = (try? state())?.owner
    known = (o, Date())
    return o
  }

  func state() throws -> State {
    guard let tool = Tailscale.tool else { throw ReddleError("Tailscale is not installed on this Mac. Get it from https://tailscale.com/download and sign in.") }
    let r = try Tools.run(tool, ["status", "--json"])
    guard let j = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] else { throw ReddleError("Tailscale did not answer. Open the Tailscale app on this Mac.") }
    let me = j["Self"] as? [String: Any], users = j["User"] as? [String: Any]
    let user = (me?["UserID"] as? NSNumber).flatMap { users?[$0.stringValue] as? [String: Any] }
    return State(
      running: j["BackendState"] as? String == "Running", name: (me?["DNSName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".")),
      https: !((j["CertDomains"] as? [String]) ?? []).isEmpty, owner: (user?["LoginName"] as? String).flatMap { $0.contains("@") ? $0 : nil })
  }

  /// HTTPS ports in use, and what each one leads to.
  func serving() throws -> [Int: String] {
    guard let tool = Tailscale.tool else { return [:] }
    let r = try Tools.run(tool, ["serve", "status", "--json"])
    guard r.status == 0 else { throw ReddleError("Tailscale did not answer. Open the Tailscale app on this Mac.") }
    let j = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any]
    var out: [Int: String] = [:]
    for p in ((j?["TCP"] as? [String: Any]) ?? [:]).keys { if let p = Int(p) { out[p] = "" } }
    for (host, v) in (j?["Web"] as? [String: Any]) ?? [:] {
      guard let p = host.split(separator: ":").last.flatMap({ Int($0) }) else { continue }
      let paths = ((v as? [String: Any])?["Handlers"] as? [String: Any]) ?? [:]
      out[p] = paths.count == 1 ? ((paths["/"] as? [String: Any])?["Proxy"] as? String) ?? "" : ""
    }
    return out
  }
}

enum Tools {
  /// Tests put stand-ins for `tailscale` and `launchctl` here, and nothing real is touched.
  static var folder: String? {
    #if DEBUG
      env["REDDLE_TOOLS"]
    #else
      nil
    #endif
  }

  /// Gives up after a while, as `tailscale` can hang when its app is stuck.
  static func run(_ tool: String, _ args: [String], seconds: Double = 15) throws -> (status: Int32, out: String, err: String) {
    let p = Process(), out = Pipe(), errs = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    (p.standardOutput, p.standardError, p.standardInput) = (out, errs, FileHandle.nullDevice)
    // The app on the Mac acts as the command only when it is told to.
    p.environment = env.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
    try p.run()
    let late = DispatchWorkItem { p.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: late)
    nonisolated(unsafe) var bad = Data()
    let g = DispatchGroup()
    DispatchQueue.global().async(group: g) { bad = errs.fileHandleForReading.readDataToEndOfFile() }
    let good = out.fileHandleForReading.readDataToEndOfFile()
    g.wait()
    p.waitUntilExit()
    late.cancel()
    return (p.terminationStatus, String(decoding: good, as: UTF8.self), String(decoding: bad, as: UTF8.self))
  }
}
