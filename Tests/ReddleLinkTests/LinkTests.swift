import Foundation
import Network
import Testing

@testable import ReddleCore
@testable import ReddleLink

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A real `reddle serve` with the demo project, in a folder of its own.
private final class Mac {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reddle-link-\(UUID().uuidString.prefix(8))")
  private var server: Process?
  private(set) var port = 0
  var home: URL { dir.appendingPathComponent("mac") }
  var origin: URL { URL(string: "http://127.0.0.1:\(port)")! }

  init(demo: Bool = true) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if demo { try cli("import", root.appendingPathComponent("demo/fernway.json").path) }
    try start()
  }
  deinit { stop(); try? FileManager.default.removeItem(at: dir) }

  private func tool(_ args: [String]) -> Process {
    let p = Process()
    p.executableURL = root.appendingPathComponent(".build/debug/reddle")
    (p.arguments, p.currentDirectoryURL) = (args, dir)
    p.environment = ProcessInfo.processInfo.environment.merging(["REDDLE_HOME": home.path, "REDDLE_READ": "0"]) { $1 }
    return p
  }
  @discardableResult func cli(_ args: String...) throws -> String {
    let p = tool(args), out = Pipe()
    p.standardOutput = out
    try p.run()
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    try #require(p.terminationStatus == 0, "reddle \(args.joined(separator: " "))")
    return String(decoding: d, as: UTF8.self)
  }
  func start() throws {
    let p = tool(["serve", "--local", "--port", "\(port)"]), out = Pipe()
    p.standardOutput = out
    try p.run()
    var line = Data()
    while !line.contains(10) { let d = out.fileHandleForReading.availableData; if d.isEmpty { break }; line += d }
    port = try #require(Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").last ?? ""))
    server = p
  }
  func stop() { server?.terminate(); server?.waitUntilExit(); server = nil }
}

/// The way to the Mac. Answers can get lost on it, or take their time.
private final class Wire: @unchecked Sendable {
  private let listener: NWListener, to: NWEndpoint, queue = DispatchQueue(label: "wire")
  private var lines: [NWConnection] = []
  private var losing = false
  private var held: [() -> Void]?
  private(set) var port = 0
  init(to mac: Int) async throws {
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: p)
    to = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(mac))!)
    listener.newConnectionHandler = { [unowned self] a in
      let b = NWConnection(to: to, using: .tcp)
      lines += [a, b]
      for c in [a, b] { c.start(queue: queue) }
      pass(a, b, answers: false)
      pass(b, a, answers: true)
    }
    port = await withCheckedContinuation { c in
      listener.stateUpdateHandler = { [listener] s in if case .ready = s { c.resume(returning: Int(listener.port!.rawValue)) } }
      listener.start(queue: queue)
    }
  }
  deinit { listener.cancel(); lines.forEach { $0.cancel() } }
  var origin: URL { URL(string: "http://127.0.0.1:\(port)")! }
  /// From now on requests still arrive, but nothing comes back.
  func loseAnswers(_ yes: Bool) { queue.sync { losing = yes } }
  /// Requests arrive, and what comes back waits here until it may go on.
  func holdAnswers() { queue.sync { held = [] } }
  func letGo() { queue.sync { let h = held ?? []; held = nil; h.forEach { $0() } } }
  private func pass(_ a: NWConnection, _ b: NWConnection, answers: Bool) {
    a.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, e in
      if answers, self?.losing != false || d == nil { a.cancel(); b.cancel(); return }
      let on = { [weak self] in
        if let d { b.send(content: d, completion: .contentProcessed { _ in }) }
        if e != nil || done { b.cancel() } else { self?.pass(a, b, answers: answers) }
      }
      if answers, self?.held != nil { self?.held?.append(on) } else { on() }
    }
  }
}

@MainActor private func phone(_ mac: Mac, _ name: String = "phone") -> Desk {
  let home = mac.dir.appendingPathComponent(name)
  try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  let d = Desk(home: home)
  d.pauses = [0.1]
  return d
}
@MainActor private func review(_ d: Desk, _ mac: Mac, _ name: String = "phone") -> Review { Review(desk: d, home: mac.dir.appendingPathComponent(name)) }
@MainActor private func until(_ what: String, seconds: Double = 10, _ ok: () throws -> Bool) async throws {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end { if try ok() { return }; try await Task.sleep(for: .milliseconds(20)) }
  Issue.record("Never happened: \(what)")
}
private func away(_ r: Desk.Reach) -> Away.Kind? { if case .away(let a) = r { a.kind } else { nil } }

@Suite(.serialized) @MainActor struct PhoneTests {
  @Test func addressesAreUnderstoodOrRefused() {
    func a(_ s: String) -> String? { Link.address(s)?.absoluteString }
    #expect(a(" https://my-mac.tail1234.ts.net:8444/ \n") == "https://my-mac.tail1234.ts.net:8444")
    #expect(a("My-Mac.tail1234.ts.net:8444") == "https://my-mac.tail1234.ts.net:8444")
    #expect(a("https://mac.ts.net:443") == "https://mac.ts.net")
    #expect(a("reddle://connect?to=https%3A%2F%2Fmac.ts.net%3A8444") == "https://mac.ts.net:8444")
    #expect(a("http://127.0.0.1:4100") == "http://127.0.0.1:4100")
    for bad in ["", "hello", "http://mac.ts.net", "https://me:pw@mac.ts.net", "https://mac.ts.net/path", "https://mac.ts.net?x=1", "ftp://mac.ts.net", "https://mac..", "WIFI:S:home;;", "reddle://connect?to=http://evil.example"] { #expect(a(bad) == nil, "\(bad)") }
  }

  @Test func connectsAndKeepsEverythingForLater() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("the version shows") { d.workspace != nil && d.reach == .live }
    #expect(d.library?.first?.project.name == "Fernway")
    #expect(r.reviewable.count > 8 && r.screenId == r.reviewable.first { $0.verdict == .unreviewed }?.id)
    let c = try #require(r.capture)
    async let one = d.files.get(c), two = d.files.get(c)
    let (u, again) = try await (one, two)
    #expect(u == again)
    #expect(try Data(contentsOf: u) == Data(contentsOf: mac.home.appendingPathComponent("media/\(c.media)")))
    _ = try await d.files.get(c, width: Files.small)
    r.go(to: r.reviewable[3].id)
    r.save()
    d.stop()
    mac.stop()

    // The same phone, started again without the Mac.
    let d2 = phone(mac), r2 = review(d2, mac)
    d2.start()
    #expect(d2.workspace == d.workspace)
    #expect(r2.screenId == r.reviewable[3].id && d2.files.local(c) != nil)
    try await until("it says so") { away(d2.reach) == .unreachable }
    try mac.start()
    try await until("it is back by itself") { d2.reach == .live }
    d2.stop()
  }

  @Test func workDoneWithoutTheMacArrivesOnce() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let s = try #require(r.screen), c = try #require(r.capture)
    mac.stop()
    try await until("away") { away(d.reach) == .unreachable }
    r.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: c.id, marks: [.point(Pt(0.5, 0.5))]))
    let id = try #require(r.writing?.note)
    #expect(Review.number(id) == "New")
    for t in ["T", "Too", "Too small"] { r.type(t) }
    r.finishWriting()
    r.replies[id] = "On every phone"
    r.reply(id)
    #expect(d.unsent == 2 && r.note(id)?.body == "Too small" && r.note(id)?.replies.count == 1 && r.screen?.verdict == .needsWork)
    r.save()
    d.stop()

    let d2 = phone(mac), r2 = review(d2, mac)
    #expect(d2.unsent == 2 && d2.workspace?.note(id)?.body == "Too small")
    r2.selected = id
    d2.start()
    try mac.start()
    try await until("sent") { d2.unsent == 0 && d2.reach == .live }
    let real = d2.real(id)
    #expect(real.hasPrefix("n") && r2.selected == real)
    try await until("shows once") { d2.workspace?.notes.filter { $0.body == "Too small" }.count == 1 }
    #expect(d2.workspace?.note(real)?.replies.map(\.body) == ["On every phone"])
    // Old steps still know the note by its first id.
    #expect(r2.canUndo)
    r2.undo()
    try await until("gone on the Mac too") { d2.unsent == 0 && (try! mac.cli("notes", "Fernway", "--json").contains("Too small")) == false }
    #expect(r2.screen?.verdict == .unreviewed)
    r2.redo()
    #expect(r2.note(real)?.replies.count == 1)
    try await until("back") { d2.unsent == 0 && (try! mac.cli("notes", "Fernway", "--json").contains("Too small")) }
    #expect(d2.workspace?.screen(s.id)?.verdict == .needsWork)
    d2.stop()
  }

  @Test func changesOnTheMacShowUpByThemselves() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let s = try #require(r.reviewable.last), before = r.screenId
    r.go(to: s.id)
    try mac.cli("rm", s.id, "--yes")
    try await until("the screen goes") { r.ws?.screen(s.id) == nil }
    #expect(r.screenId == r.reviewable.last?.id && before != nil)
    d.stop()
  }

  @Test func whatCannotBeDoneIsSaidAndKept() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let s = try #require(r.screen)
    mac.stop()
    try await until("away") { away(d.reach) != nil }
    r.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: s.latest?.id))
    #expect(d.unsent == 0)  // nothing in it yet
    r.type("Words that must not get lost")
    r.finishWriting()
    #expect(d.unsent == 1)
    try mac.cli("rm", s.id, "--yes")
    try mac.start()
    try await until("refused") { d.refusals.count == 1 }
    #expect(d.unsent == 0 && d.refusals.first?.text == "Words that must not get lost" && d.refusals.first?.problem.contains("no longer there") == true)
    #expect(phone(mac).refusals.count == 1)
    d.stop()
  }

  @Test func anotherReddleAtTheSameAddressGetsNothing() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { r.ws != nil && d.reach == .live }
    mac.stop()
    try await until("away") { away(d.reach) != nil }
    try FileManager.default.moveItem(at: mac.home, to: mac.dir.appendingPathComponent("old"))
    try mac.cli("import", root.appendingPathComponent("demo/fernway.json").path)
    try mac.start()
    try await until("noticed") { away(d.reach) == .wrong }
    // What is done here now is for the first one, also after a restart.
    d.perform(.add(note: Change.Draft(versionId: r.ws!.version.id, target: .version, body: "For the first Mac")))
    #expect(d.unsent == 1)
    let d2 = phone(mac)
    _ = review(d2, mac)
    d2.start()
    try await until("noticed again") { away(d2.reach) == .wrong }
    try await Task.sleep(for: .milliseconds(400))
    #expect(try !mac.cli("notes", "Fernway", "--json").contains("For the first Mac") && d2.unsent == 1)
    d2.stop()
    // Connecting to it on purpose starts clean, and going back finds everything again.
    try await d2.connect(to: mac.origin)
    try await until("live again") { d2.reach == .live && d2.library != nil }
    #expect(d2.unsent == 0)
    try await Task.sleep(for: .milliseconds(300))
    #expect(try !mac.cli("notes", "Fernway", "--json").contains("For the first Mac"))
    d2.stop()
  }

  @Test func whatWasTypedAfterALostAnswerArrivesToo() async throws {
    let mac = try Mac(), wire = try await Wire(to: mac.port), d = phone(mac)
    try await d.connect(to: wire.origin)
    let r = review(d, mac)
    // Drop the reply to the edit, not an outstanding read from the initial sync.
    try await until("initial sync finished") { d.workspace != nil && d.reach == .live && !d.isTalking }
    let s = try #require(r.screen)
    wire.loseAnswers(true)
    r.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id))
    r.type("The bu")
    try await until("the Mac has it, the phone does not know") { try mac.cli("notes", "Fernway", "--json").contains("The bu") && away(d.reach) != nil }
    r.type("The button is")
    r.type("The button is too small")
    r.finishWriting()
    r.save()
    #expect(d.unsent == 2)
    // Also when the app was closed in between.
    d.stop()
    let d2 = phone(mac), r2 = review(d2, mac)
    d2.start()
    wire.loseAnswers(false)
    try await until("sent") { d2.unsent == 0 && d2.reach == .live }
    #expect(try mac.cli("notes", "Fernway", "--json").contains("The button is too small"))
    try await until("shows it once") { r2.ws?.notes.map(\.body) == ["The button is too small"] }
    #expect(d2.refusals.isEmpty)
    d2.stop()
  }

  @Test func anotherMacHasItsOwnStepsAndReplies() async throws {
    let one = try Mac(), two = try Mac(), d = phone(one), r = review(d, one)
    for (m, t) in [(one, "First"), (two, "Second")] { try m.cli("note", "s1", "-m", t) }
    try await d.connect(to: one.origin)
    r.resume()
    try await until("live") { r.note("n1")?.body == "First" && d.reach == .live }
    r.write(note: "n1")
    r.type("First, changed")
    r.replies["n1"] = "For the first Mac"
    try await d.connect(to: two.origin)
    r.resume()
    try await until("the other one") { r.note("n1")?.body == "Second" && d.reach == .live }
    #expect(!r.canUndo && r.replies.isEmpty && r.writing == nil)
    r.undo()
    try await Task.sleep(for: .milliseconds(300))
    #expect(try two.cli("notes", "Fernway", "--json").contains("Second") && d.unsent == 0)
    try await d.connect(to: one.origin)
    r.resume()
    try await until("back, and the words went out") { r.note("n1")?.body == "First, changed" && d.unsent == 0 && d.reach == .live }
    #expect(r.canUndo && r.replies["n1"] == "For the first Mac")
    r.undo()
    try await until("undone there") { try d.unsent == 0 && (one.cli("notes", "Fernway", "--json").contains("First, changed")) == false }
    d.stop()
  }

  @Test func goingToAnotherMacWhileOneIsStillAnswering() async throws {
    let one = try Mac(), two = try Mac(), wire = try await Wire(to: one.port), d = phone(one), r = review(d, one)
    func written(_ m: Mac) throws -> Int { try m.cli("notes", "Fernway", "--json").components(separatedBy: "For the first Mac").count - 1 }
    try await d.connect(to: wire.origin)
    r.resume()
    try await until("live, with nothing on its way") { r.ws != nil && d.reach == .live && !d.isTalking }
    wire.holdAnswers()
    d.perform(.add(note: Change.Draft(versionId: r.ws!.version.id, target: .version, body: "For the first Mac")))
    try await until("the first has it, the phone does not know") { try written(one) == 1 }
    #expect(d.unsent == 1)
    try await d.connect(to: two.origin)
    r.resume()
    try await until("the second") { r.ws != nil && d.reach == .live && d.mac?.id != nil && d.unsent == 0 }
    // The answer of the first comes only now, and is not about anything here.
    wire.letGo()
    try await Task.sleep(for: .milliseconds(400))
    #expect(d.reach == .live && d.unsent == 0 && r.ws?.notes.isEmpty == true && d.refusals.isEmpty)
    #expect(try written(two) == 0)
    try await d.connect(to: wire.origin)
    r.resume()
    try await until("back, and it knows") { d.reach == .live && d.unsent == 0 && r.ws?.notes.map(\.body) == ["For the first Mac"] }
    #expect(try written(one) == 1 && d.refusals.isEmpty)
    d.stop()
  }

  @Test func namesFromTheMacCannotLeadToOtherFolders() async throws {
    #expect(["v12", "p1", UUID().uuidString.lowercased()].allSatisfy(Remote.plain))
    #expect(!["", "..", "../v1", "v1/..", "v1.json", "v 1", "v\u{0661}", String(repeating: "a", count: 65)].contains(where: Remote.plain))
    #expect(Remote.isMedia("ab/0123456789abcdef01234567.png"))
    #expect(!["", "../0123456789abcdef01234567.png", "ab/../0123456789abcdef01234567.png", "ab/0123456789abcdef01234567", "ab/0123456789abcdef01234567.png/..", "AB/0123456789abcdef01234567.png"].contains(where: Remote.isMedia))
    let mac = try Mac(), d = phone(mac)
    mac.stop()
    try Store(home: mac.home).set("phone.library", "x/../../elsewhere")
    try mac.start()
    await #expect(throws: Away.self) { try await d.connect(to: mac.origin) }
    #expect(d.mac == nil && FileManager.default.fileExists(atPath: mac.dir.appendingPathComponent("phone/mac.json").path) == false)
  }

  @Test func wordsFromTheMacStayWhenThePhoneGoesOn() async throws {
    let mac = try Mac(), other = phone(mac, "other"), d = phone(mac)
    try mac.cli("note", "s1", "-m", "One")
    for x in [d, other] { try await x.connect(to: mac.origin) }
    let r = review(d, mac), r2 = review(other, mac, "other")
    try await until("live") { r.note("n1") != nil && r2.note("n1") != nil && d.reach == .live && other.reach == .live }
    r.write(note: "n1")
    r2.write(note: "n1")
    r2.type("One, theirs")
    try await until("theirs arrives") { r.note("n1")?.body == "One, theirs" }
    for t in ["One, m", "One, mi", "One, mine"] {
      r.type(t)
      try await until("sent") { try d.unsent == 0 && (mac.cli("notes", "Fernway", "--json").contains(t + "\"")) }
    }
    r.finishWriting()
    try await until("both, once") { r.note("n1")?.body == "One, theirs\n\nOne, mine" }
    r.undo()
    try await until("only mine goes") { d.unsent == 0 && r.note("n1")?.body == "One, theirs" }
    for x in [d, other] { x.stop() }
  }

  @Test func manyDrawingsWithoutTheMacArrive() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let s = try #require(r.screen), c = try #require(r.capture)
    mac.stop()
    try await until("away") { away(d.reach) != nil }
    func stroke(_ k: Int) -> Mark { .pen((0..<1500).map { Pt(Double(($0 * 7919 + k) % 100_000) / 1e5, Double(($0 * 104_729 + k) % 100_000) / 1e5) }) }
    // Two notes in turn, so that nothing can be put together.
    for _ in 0..<2 { r.write(Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: c.id, marks: [stroke(0)])); r.finishWriting() }
    let ids = r.ws!.notes.suffix(2).map(\.id)
    for k in 1..<30 { for id in ids { r.set(marks: r.note(id)!.marks + [stroke(k)], on: id, name: "Add Mark") } }
    #expect(d.unsent == 4)  // each note, and its last state
    try mac.start()
    try await until("sent", seconds: 30) { d.unsent == 0 && d.reach == .live }
    try await until("all there") { r.ws?.notes.suffix(2).allSatisfy { $0.marks.count == 30 } == true }
    #expect(d.refusals.isEmpty)
    d.stop()
  }

  @Test func aWholeVersionCanBeDownloaded() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let ws = try #require(r.ws)
    let totalCaptures = ws.screens.flatMap(\.captures).count
    #expect(d.files.missing(ws).count > 8)
    let est = await d.files.estimate(ws)
    #expect(est.missingCaptures == totalCaptures)
    #expect((est.bytes ?? 0) > 100_000)
    #expect(est.availableBytes != nil)
    d.files.download(ws)
    try await until("all here", seconds: 30) { d.files.progress?.finished == true }
    #expect(d.files.progress?.done == totalCaptures && d.files.progress?.total == totalCaptures)
    #expect(d.files.missing(ws).isEmpty)
    #expect(await d.files.size() > 100_000)
    let afterEst = await d.files.estimate(ws)
    #expect(afterEst.missingCaptures == 0 && afterEst.bytes == 0)
    #expect(d.downloadState(for: ws) == .downloaded(captures: totalCaptures, isExplicit: true))
    d.stop()
  }

  @Test func storageInventorySharedCapturesAndRemoval() async throws {
    let mac = try Mac(), d = phone(mac)
    // Add a second version of Fernway that shares captures with the first, plus a distinct capture on a second project.
    try mac.cli("import", root.appendingPathComponent("demo/fernway.json").path, "-v", "2.5.0")
    try mac.cli("new", "project", "Studio")
    try mac.cli("new", "version", "1.0.0", "-p", "Studio")
    try mac.cli("add", root.appendingPathComponent("demo/shots/08-pay-after.png").path, "-p", "Studio", "-v", "1.0.0", "--title", "Home")
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }

    let lib = try #require(d.library)
    let fernway = try #require(lib.first { $0.project.name == "Fernway" })
    #expect(fernway.versions.count == 2)
    let v1 = fernway.versions[0].id, v2 = fernway.versions[1].id
    let studio = try #require(lib.first { $0.project.name == "Studio" })
    let vStudio = try #require(studio.versions.first?.id)

    // Download both Fernway versions and Studio.
    for vid in [v1, v2, vStudio] {
      let ws = try #require(await d.workspace(for: vid))
      d.files.download(ws)
      try await until("downloaded \(vid)", seconds: 30) { d.files.progress?.finished == true }
    }

    // Add a new capture on the Mac to v1 (not in fernway.json) so v1 shows Update available after refresh.
    let v1Ws = try #require(await d.workspace(for: v1))
    let firstScreen = try #require(v1Ws.screens.first { !$0.captures.isEmpty })
    try mac.cli("after", firstScreen.id, root.appendingPathComponent("demo/shots/search-open-after.mp4").path)
    // Make sure v1 is not the open version so refreshStoredVersions exercises non-current refresh.
    r.open(version: vStudio)
    try await until("switched") { d.workspace?.version.id == vStudio }
    await d.refreshStoredVersions()

    let inv = await d.storage()
    #expect(inv.projects.count == 2)
    #expect(inv.hasSharedCaptures)
    let fernwayGroup = try #require(inv.projects.first { $0.projectId == fernway.id })
    #expect(fernwayGroup.versions.count == 2)
    // Deduplicated project size must be smaller than the sum of its two sharing versions.
    let versionSum = fernwayGroup.versions.reduce(Int64(0)) { $0 + $1.bytes }
    #expect(fernwayGroup.bytes < versionSum)

    let v1Item = try #require(fernwayGroup.versions.first { $0.versionId == v1 })
    let v2Item = try #require(fernwayGroup.versions.first { $0.versionId == v2 })
    #expect(v1Item.hasSharedFiles && v2Item.hasSharedFiles)
    #expect(v2Item.freedBytes == 0)  // every capture of v2 is shared with v1
    if case .updateAvailable(let n, _, _) = v1Item.status { #expect(n == 1) } else { Issue.record("expected updateAvailable for v1, got \(v1Item.status)") }

    // Estimate for updating v1 should count only the 1 new video capture.
    let updatedV1Ws = try #require(await d.workspace(for: v1))
    let updateEst = await d.files.estimate(updatedV1Ws)
    #expect(updateEst.missingCaptures == 1 && updateEst.missingVideos == 1 && (updateEst.bytes ?? 0) > 0)

    // Remove v2: shared files stay on disk for v1, v2 disappears from inventory.
    let rV2 = await d.removeDownload(macId: v2Item.macId, versionId: v2)
    #expect(rV2.freedBytes == 0 && rV2.failedFiles == 0)
    let afterV2 = await d.storage()
    #expect(afterV2.projects.first { $0.projectId == fernway.id }?.versions.map(\.versionId) == [v1])
    // Now v1 owns those files exclusively, so removing v1 frees them.
    let v1Now = try #require(afterV2.projects.first { $0.projectId == fernway.id }?.versions.first)
    #expect(v1Now.freedBytes == v1Now.bytes && v1Now.freedBytes > 100_000)

    // Add an unsent note on the currently open version (vStudio) while offline, then remove all downloads.
    mac.stop()
    try await until("away") { away(d.reach) != nil }
    let studioScreen = try #require(r.reviewable.first)
    r.write(Change.Draft(versionId: vStudio, target: .screen, screenId: studioScreen.id, captureId: studioScreen.latest?.id))
    r.type("Keep this note safe")
    r.finishWriting()
    #expect(d.unsent == 1 && d.unsentCount(for: vStudio) == 1)

    let beforeAll = await d.storage()
    #expect(beforeAll.allFreedBytes > 100_000)
    let removedAll = await d.removeAllDownloads()
    #expect(removedAll.freedBytes == beforeAll.allFreedBytes && removedAll.failedFiles == 0)
    #expect(await d.files.size() == 0)
    let emptyInv = await d.storage()
    #expect(emptyInv.totalBytes == 0 && emptyInv.projects.isEmpty)
    // Open workspace & unsent change remain intact and sync when Mac returns!
    #expect(d.workspace?.version.id == vStudio && d.unsent == 1 && r.ws?.notes.contains { $0.body == "Keep this note safe" } == true)
    try mac.start()
    try await until("synced after removal") { d.unsent == 0 && d.reach == .live }
    #expect(try mac.cli("notes", "Studio", "--json").contains("Keep this note safe"))
    d.stop()
  }

  @Test func headFallbackEstimatesSizeWithoutCaptureBytes() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    var ws = try #require(r.ws)
    // Simulate an older Mac server that did not send Capture.bytes or Capture.smallBytes.
    for i in ws.screens.indices {
      for j in ws.screens[i].captures.indices {
        ws.screens[i].captures[j].bytes = nil
        ws.screens[i].captures[j].smallBytes = nil
      }
    }
    let est = await d.files.estimate(ws)
    #expect((est.bytes ?? 0) > 100_000 && !est.estimated)
    d.stop()
  }

  @Test func anotherMacMediaIsProtectedFromCurrentMacRemoval() async throws {
    let one = try Mac(), two = try Mac(), d = phone(one), r = review(d, one)
    // Add a unique capture only on Mac one.
    try one.cli("new", "project", "Alpha")
    try one.cli("new", "version", "1.0", "-p", "Alpha")
    try one.cli("add", root.appendingPathComponent("demo/shots/08-pay-after.png").path, "-p", "Alpha", "-v", "1.0", "--title", "OnlyOne")
    try await d.connect(to: one.origin)
    r.resume()
    try await until("mac one live") { d.reach == .live && d.library?.contains { $0.project.name == "Alpha" } == true }
    let alphaId = try #require(d.library?.first { $0.project.name == "Alpha" }?.versions.first?.id)
    let alphaWs = try #require(await d.workspace(for: alphaId))
    let alphaCap = try #require(alphaWs.screens.first?.latest)
    d.files.download(alphaWs)
    try await until("alpha downloaded", seconds: 30) { d.files.progress?.finished == true }
    #expect(d.files.local(alphaCap) != nil)

    // Switch to Mac two and download its Fernway version.
    try await d.connect(to: two.origin)
    r.resume()
    try await until("mac two live") { d.reach == .live && d.workspace != nil }
    let twoWs = try #require(d.workspace)
    d.files.download(twoWs)
    try await until("two downloaded", seconds: 30) { d.files.progress?.finished == true }

    let inv = await d.storage()
    #expect(inv.projects.count == 1 && inv.otherMacProjects.count == 1)
    #expect(inv.otherMacProjects.first?.projectName == "Alpha")

    // Removing Mac two's project must leave Mac one's Alpha capture untouched.
    let twoGroup = try #require(inv.projects.first)
    let removed = await d.removeProjectDownloads(macId: twoGroup.macId, versionIds: twoGroup.versions.map(\.versionId))
    #expect(removed.failedFiles == 0 && removed.freedBytes > 0)
    #expect(d.files.local(alphaCap) != nil)
    let after = await d.storage()
    #expect(after.projects.isEmpty && after.otherMacProjects.count == 1)
    d.stop()
  }

  @Test func failedRemovalRetriesCleanlyAndRestoringSharedOwnershipWorks() async throws {
    let mac = try Mac(), d = phone(mac)
    try mac.cli("import", root.appendingPathComponent("demo/fernway.json").path, "-v", "2.5.0")
    try mac.cli("new", "project", "NotesKeep")
    try mac.cli("new", "version", "1.0", "-p", "NotesKeep")
    try mac.cli("add", root.appendingPathComponent("demo/shots/08-pay-after.png").path, "-p", "NotesKeep", "-v", "1.0", "--title", "Drafted")
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }

    let lib = try #require(d.library)
    let fernway = try #require(lib.first { $0.project.name == "Fernway" })
    let v1 = fernway.versions[0].id, v2 = fernway.versions[1].id
    let keepVer = try #require(lib.first { $0.project.name == "NotesKeep" }?.versions.first?.id)

    for vid in [v1, v2, keepVer] {
      let ws = try #require(await d.workspace(for: vid))
      d.files.download(ws)
      try await until("downloaded \(vid)", seconds: 30) { d.files.progress?.finished == true }
    }

    // 1. Re-acquiring ownership of a fully shared released version protects its captures when the sibling is deleted.
    r.open(version: v1)
    try await until("v1 open") { d.workspace?.version.id == v1 }
    let v1Ws = try #require(d.workspace)
    let macId = try #require(d.mac?.id)
    let removedV1 = await d.removeDownload(macId: macId, versionId: v1)
    #expect(removedV1.freedBytes == 0 && d.isReleased(version: v1))
    #expect(d.downloadState(for: v1Ws) == .notDownloaded(hasLocalMedia: false))
    // Keep for offline (zero missing files) restores ownership.
    d.files.download(v1Ws)
    #expect(!d.isReleased(version: v1))
    #expect(d.downloadState(for: v1Ws) == .downloaded(captures: v1Ws.screens.flatMap(\.captures).count, isExplicit: true))
    // Deleting v2 now leaves v1's files intact on disk.
    let removedV2 = await d.removeDownload(macId: macId, versionId: v2)
    #expect(removedV2.freedBytes == 0 && d.files.missing(v1Ws).isEmpty)

    // 2. Reply drafts in a non-open version are detected and its workspace stays on disk on removal.
    let v1ScreenId = try #require(v1Ws.screens.first?.id)
    try mac.cli("note", v1ScreenId, "-m", "Existing note")
    try await until("note arrived on v1") { d.workspace?.notes.contains { $0.body == "Existing note" } == true }
    let v1NoteId = try #require(d.workspace?.notes.first { $0.body == "Existing note" }?.id)
    r.replies[v1NoteId] = "Draft reply on non-open version"
    r.open(version: keepVer)
    try await until("keepVer open") { d.workspace?.version.id == keepVer }
    let invWithDraft = await d.storage(draftNoteIds: [v1NoteId])
    let v1DraftItem = try #require(invWithDraft.projects.flatMap(\.versions).first { $0.versionId == v1 })
    #expect(v1DraftItem.hasDrafts)
    _ = await d.removeDownload(macId: macId, versionId: v1, draftNoteIds: [v1NoteId])
    #expect(d.isStored(version: v1))  // kept so reply draft stays readable

    // 3. Failed removal keeps workspace metadata so retrying after permissions return genuinely frees the files.
    let keepWs = try #require(await d.workspace(for: keepVer))
    let keepCap = try #require(keepWs.screens.first?.latest)
    let localFile = try #require(d.files.local(keepCap))
    let subDir = localFile.deletingLastPathComponent()
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: subDir.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subDir.path) }

    let failedAttempt = await d.removeDownload(macId: macId, versionId: keepVer)
    #expect(failedAttempt.failedFiles > 0)
    #expect(fm.fileExists(atPath: localFile.path))
    // Version still appears in storage so retry works.
    let afterFail = await d.storage()
    #expect(afterFail.projects.flatMap(\.versions).contains { $0.versionId == keepVer })

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subDir.path)
    let retryAttempt = await d.removeDownload(macId: macId, versionId: keepVer)
    #expect(retryAttempt.failedFiles == 0 && retryAttempt.freedBytes > 0)
    #expect(!fm.fileExists(atPath: localFile.path))
    d.stop()
  }

  @Test func goingThroughFixes() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    for (i, s) in r.reviewable.prefix(3).enumerated() {
      try mac.cli("note", s.id, "-m", "Wrong \(i)", "--point", "0.5,0.5")
      try mac.cli("resolve", "n\(i + 1)", "-m", "Done", "--after", root.appendingPathComponent("demo/shots/0\(i + 4)-\(["code", "explore", "explore-empty"][i]).png").path)
    }
    try await until("three fixes") { r.fixCount == 3 }
    let ids = try #require(r.ws).notes(for: .resolved).map(\.id)
    try #require(ids.count >= 2)
    r.startRun(at: ids[1])
    #expect(r.fix?.id == ids[1] && r.canDecide)
    r.accept(ids[1])
    #expect(r.fix?.id == ids[2])  // on to the next, not back to the first
    r.undo()
    #expect(r.fix?.id == ids[1] && r.note(ids[1])?.status == .resolved && r.run?.decided.isEmpty == true)
    r.redo()
    #expect(r.note(ids[1])?.status == .closed)
    for id in ids where id != ids[1] { r.reopen(id, reply: "Still wrong") }
    #expect(r.run?.finished == true && r.fixCount == 0)
    try await until("sent") { d.unsent == 0 }
    try await until("same on the Mac") { r.note(ids[0])?.status == .open && r.note(ids[0])?.replies.last?.body == "Still wrong" }
    #expect(d.refusals.isEmpty)
    d.stop()
  }

  @Test func verdictsMoveOnAndStopAtTheEnd() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    // One with a note first asks to look at the note.
    try mac.cli("note", r.reviewable[1].id, "-m", "Too small")
    try await until("the note shows") { r.ws?.notes.count == 1 }
    let busy = try #require(r.reviewable.first { s in r.ws!.notes(on: s.id).contains { $0.status != .closed && !$0.isEmpty } && s.verdict != .good })
    r.go(to: busy.id)
    guard case .notesFirst = r.judge(.good, seen: r.capture?.id) else { Issue.record("no notes first"); return }
    #expect(r.screen?.verdict != .good)
    r.go(to: r.reviewable[0].id)
    #expect({ if case .changed = r.judge(.good, seen: "c999") { true } else { r.reviewable[0].verdict == .good } }())
    for s in r.reviewable where s.verdict == .unreviewed && !r.ws!.notes(on: s.id).contains(where: { $0.status != .closed }) {
      r.go(to: s.id)
      _ = r.judge(.good, seen: r.capture?.id)
      #expect(r.ws?.screen(s.id)?.verdict == .good)
    }
    try await until("sent") { d.unsent == 0 }
    #expect(d.refusals.isEmpty)
    d.stop()
  }

  @Test func undoWhileWritingStaysInTheNote() async throws {
    let mac = try Mac(), d = phone(mac)
    try await d.connect(to: mac.origin)
    let r = review(d, mac)
    try await until("live") { d.workspace != nil && d.reach == .live }
    let s = try #require(r.screen), c = try #require(r.capture), before = r.ws!.notes.count
    func new() -> Change.Draft { Change.Draft(versionId: s.versionId, target: .screen, screenId: s.id, captureId: c.id, marks: [.point(Pt(0.5, 0.5))]) }
    r.write(new())
    let id = try #require(r.writing?.note)
    // The only mark goes and comes back, with nothing written yet.
    r.set(marks: [], on: id, name: "Delete Mark")
    #expect(r.writing?.draft.marks == [])
    r.undo()
    #expect(r.writing?.note == id && r.writing?.draft.marks.count == 1 && r.note(id)?.marks.count == 1)
    r.undo()
    #expect(r.writing == nil && r.note(id) == nil && r.screen?.verdict == s.verdict)
    r.redo()
    #expect(r.note(id)?.marks.count == 1)
    r.undo()
    // One that was emptied goes without a trace, and undo does not stumble over it.
    r.write(new())
    r.set(marks: [], on: try #require(r.writing?.note), name: "Delete Mark")
    r.finishWriting()
    #expect(r.ws?.notes.count == before && !r.canUndo)
    try await until("sent") { d.unsent == 0 }
    #expect(d.refusals.isEmpty)
    d.stop()
  }
}
