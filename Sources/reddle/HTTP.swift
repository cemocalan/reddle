import Foundation
import Network

/// A small HTTP/1.1 server for this Mac only. Tailscale stands in front of it for everyone else.
final class HTTP: @unchecked Sendable {
  struct Request {
    var method: String
    var path: String
    var query: [String: String] = [:]
    /// Names in lower case.
    var headers: [String: String] = [:]
    var body = Data()
    func json<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: body) }
  }

  struct Response {
    enum Body { case data(Data), file(URL), events(Stream) }
    var status = 200
    var headers: [String: String] = [:]
    var body = Body.data(Data())
  }

  /// An answer that stays open, for telling the phone that something changed.
  final class Stream: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NWConnection?
    private var early = ""
    var onClose: () -> Void = {}
    /// What is said before the phone has the start of the answer waits for it.
    func send(_ s: String) {
      let to = lock.withLock { () -> NWConnection? in
        if connection == nil { early += s }
        return connection
      }
      to?.send(content: Data(s.utf8), completion: .contentProcessed { e in if e != nil { to?.cancel() } })
    }
    fileprivate func connect(_ c: NWConnection?) {
      let waiting = lock.withLock { () -> String in
        connection = c
        defer { early = "" }
        return early
      }
      if c != nil, !waiting.isEmpty { send(waiting) }
    }
  }

  static let name = "Reddle"
  static let maxHead = 32 << 10, maxBody = 32 << 20, maxOpen = 128
  private let queue = DispatchQueue(label: "reddle.http")
  private let listener: NWListener
  private let refusal: (Request) -> Response?
  private let answer: (Request, @escaping (Response) -> Void) -> Void
  private var open: [ObjectIdentifier: Peer] = [:]

  /// `refusal` sees a request before its body is read, so whoever may not ask cannot send much. `answer` runs on the server's own queue and may finish on any.
  init(port: UInt16, refusal: @escaping (Request) -> Response?, answer: @escaping (Request, @escaping (Response) -> Void) -> Void) throws {
    let p = NWParameters.tcp
    // Only this Mac can connect. Nothing on the Wi-Fi ever sees it.
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    p.allowLocalEndpointReuse = true
    listener = try NWListener(using: p)
    (self.refusal, self.answer) = (refusal, answer)
  }

  func start(ready: @escaping (Result<UInt16, Error>) -> Void) {
    listener.stateUpdateHandler = { [listener] s in
      switch s {
      case .ready: ready(.success(listener.port?.rawValue ?? 0))
      case .failed(let e): ready(.failure(e))
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] c in
      guard let self, self.open.count < HTTP.maxOpen else { return c.cancel() }
      let peer = Peer(c, self.queue, self.refusal, self.answer)
      self.open[ObjectIdentifier(peer)] = peer
      peer.onClose = { [weak self, weak peer] in if let peer { self?.open[ObjectIdentifier(peer)] = nil } }
      peer.start()
    }
    listener.start(queue: queue)
  }

  /// One connection, one request at a time.
  private final class Peer {
    let c: NWConnection, queue: DispatchQueue
    let refusal: (Request) -> Response?
    let answer: (Request, @escaping (Response) -> Void) -> Void
    var onClose: () -> Void = {}
    private var buffer = Data()
    /// The start of a request that may go on, and how much of it follows.
    private var asked: (request: Request, body: Data.Index, size: Int)?
    /// Some of a request is here, so the clock runs.
    private var begun = false
    private var idle: DispatchWorkItem?
    private var stream: Stream?
    private var closed = false

    init(_ c: NWConnection, _ q: DispatchQueue, _ no: @escaping (Request) -> Response?, _ a: @escaping (Request, @escaping (Response) -> Void) -> Void) { (self.c, queue, refusal, answer) = (c, q, no, a) }

    func start() {
      c.stateUpdateHandler = { [weak self] s in
        switch s {
        case .failed, .cancelled: self?.close()
        default: break
        }
      }
      c.start(queue: queue)
      next()
    }
    private func close() {
      guard !closed else { return }
      closed = true
      idle?.cancel()
      c.cancel()
      stream?.connect(nil)
      stream?.onClose()
      onClose()
    }

    private func wait(_ seconds: Double) {
      idle?.cancel()
      let w = DispatchWorkItem { [weak self] in self?.close() }
      idle = w
      queue.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Reads until a whole request is there.
    private func next() {
      if asked == nil {
        if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
          guard end.lowerBound <= HTTP.maxHead, let r = HTTP.parse(buffer[buffer.startIndex..<end.lowerBound]) else { return refuse(400) }
          guard r.headers["transfer-encoding"] == nil else { return refuse(411) }
          guard let size = Int(r.headers["content-length"] ?? "0"), size >= 0 else { return refuse(400) }
          if let no = refusal(r) { return write(no, to: r, last: true) }
          guard size <= HTTP.maxBody else { return refuse(413) }
          asked = (r, end.upperBound, size)
          wait(60)
        } else if buffer.count > HTTP.maxHead { return refuse(431) }
      }
      if let (head, body, size) = asked, buffer.endIndex - body >= size {
        var r = head
        r.body = Data(buffer[body..<(body + size)])
        buffer = Data(buffer[(body + size)...])
        (asked, begun) = (nil, false)
        idle?.cancel()
        let last = r.headers["connection"]?.lowercased() == "close"
        // Stays until it has the answer, also when the phone is gone by then.
        return answer(r) { [self, r] res in queue.async { [self] in write(res, to: r, last: last) } }
      }
      // One clock for the whole request. A byte now and then does not keep a place.
      if buffer.isEmpty { wait(120) } else if !begun, asked == nil { wait(20) }
      begun = !buffer.isEmpty
      c.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] d, _, done, e in
        guard let self, !self.closed else { return }
        if let d { self.buffer.append(d) }
        if e != nil || done { return self.close() }
        self.next()
      }
    }
    private func refuse(_ status: Int) { write(Response(status: status), to: Request(method: "GET", path: ""), last: true) }

    private func write(_ res: Response, to r: Request, last: Bool) {
      guard !closed else {
        // It left before it had an answer, so nobody else will say that it is gone.
        if case .events(let s) = res.body { s.onClose() }
        return
      }
      var res = res, range: Range<Int>?
      var length = 0
      switch res.body {
      case .data(let d): length = d.count
      case .events: res.headers["Cache-Control"] = "no-store"
      case .file(let u):
        guard let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return write(Response(status: 404), to: r, last: last) }
        length = size
        res.headers["Accept-Ranges"] = "bytes"
        if let asked = r.headers["range"], res.status == 200 {
          guard let got = HTTP.range(asked, of: size) else {
            return write(Response(status: 416, headers: ["Content-Range": "bytes */\(size)"]), to: r, last: last)
          }
          (range, length, res.status) = (got, got.count, 206)
          res.headers["Content-Range"] = "bytes \(got.lowerBound)-\(got.upperBound - 1)/\(size)"
        }
      }
      var head = "HTTP/1.1 \(res.status) \(HTTPURLResponse.localizedString(forStatusCode: res.status))\r\n"
      if case .events = res.body {} else if res.status != 304 { head += "Content-Length: \(length)\r\n" }
      for (k, v) in res.headers { head += "\(k): \(v)\r\n" }
      head += "Server: \(HTTP.name)\r\nX-Content-Type-Options: nosniff\r\n\(last ? "Connection: close\r\n" : "")\r\n"
      let after: () -> Void = { [weak self] in last ? self?.close() : self?.next() }
      let bare = r.method == "HEAD" || res.status == 304
      switch res.body {
      case .data(let d): send(Data(head.utf8) + (bare ? Data() : d), after)
      case .file(let u):
        guard !bare, let f = try? FileHandle(forReadingFrom: u) else { return send(Data(head.utf8), after) }
        if let range { try? f.seek(toOffset: UInt64(range.lowerBound)) }
        send(Data(head.utf8)) { [weak self] in self?.pour(f, left: length, after) }
      case .events(let s):
        stream = s
        send(Data(head.utf8)) { [weak self] in
          guard let self else { return }
          s.connect(self.c)
          self.listen()
        }
      }
    }

    private func send(_ d: Data, _ then: @escaping () -> Void) {
      wait(60)
      c.send(content: d, completion: .contentProcessed { [weak self] e in
        guard let self, !self.closed else { return }
        self.idle?.cancel()
        e == nil ? then() : self.close()
      })
    }
    /// Sends a file a piece at a time, as fast as the other side takes it.
    private func pour(_ f: FileHandle, left: Int, _ then: @escaping () -> Void) {
      if left == 0 { return then() }
      guard let d = try? f.read(upToCount: min(left, 512 << 10)), !d.isEmpty else { return close() }  // the file got shorter
      send(d) { [weak self] in self?.pour(f, left: left - d.count, then) }
    }
    /// Nothing more comes from a phone that listens, except that it left.
    private func listen() {
      idle?.cancel()
      c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, e in
        if e != nil || done { self?.close() } else { self?.listen() }
      }
    }
  }

  static func parse(_ head: Data) -> Request? {
    guard let text = String(data: head, encoding: .utf8) else { return nil }
    var lines = text.components(separatedBy: "\r\n")
    let first = lines.removeFirst().components(separatedBy: " ")
    guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/"), let url = URLComponents(string: first[1]) else { return nil }
    var r = Request(method: first[0], path: url.path)
    for q in url.queryItems ?? [] { r.query[q.name] = q.value ?? "" }
    for l in lines {
      guard let i = l.firstIndex(of: ":") else { return nil }
      let k = l[..<i].lowercased()
      // Two answers to one question could mean one thing to Tailscale and another here.
      if r.headers[k] != nil, ["host", "content-length", "tailscale-user-login"].contains(k) { return nil }
      r.headers[k] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    return r
  }

  /// "bytes=0-99", "bytes=100-" or "bytes=-100". Nil when it lies outside the file.
  static func range(_ s: String, of size: Int) -> Range<Int>? {
    guard s.hasPrefix("bytes="), !s.contains(",") else { return nil }
    let p = s.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    guard p.count == 2 else { return nil }
    if p[0].isEmpty { return Int(p[1]).flatMap { $0 > 0 && size > 0 ? max(0, size - $0)..<size : nil } }
    guard let a = Int(p[0]), a >= 0, a < size else { return nil }
    guard !p[1].isEmpty else { return a..<size }
    return Int(p[1]).flatMap { $0 >= a ? a..<(min($0, size - 1) + 1) : nil }
  }
}
