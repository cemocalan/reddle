import Foundation
import ReddleCore

/// Why the Mac cannot be reached, in words for the reviewer.
public struct Away: Error, Equatable, Sendable {
  public enum Kind: String, Sendable { case offline, unreachable, stopped, denied, trust, version, wrong }
  public var kind: Kind
  public var text: String
  /// Trying again by itself makes no sense when someone has to do something first.
  public var retries: Bool { [.offline, .unreachable, .stopped].contains(kind) }
  public init(_ kind: Kind, _ text: String) { (self.kind, self.text) = (kind, text) }

  static func from(_ e: Error) -> Away {
    if let a = e as? Away { return a }
    switch (e as? URLError)?.code {
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return Away(.offline, "This iPhone is offline.")
    case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
      return Away(.trust, "Can\u{2019}t verify this Mac. Check the address and scan again.")
    default: return Away(.unreachable, "Can\u{2019}t reach your Mac. Check Tailscale on both devices and wake your Mac.")
    }
  }
}

/// Talks to the server on the Mac. Knows nothing about what is on show.
public final class Link: @unchecked Sendable {
  public let origin: URL
  /// The Reddle this is for. Any other says no. Nil only to ask who is there.
  private let library: String?
  private let quick: URLSession
  private let steady: URLSession

  public init(_ origin: URL, library: String? = nil) {
    (self.origin, self.library) = (origin, library)
    func session(_ seconds: Double, total: Double) -> URLSession {
      let c = URLSessionConfiguration.ephemeral
      c.timeoutIntervalForRequest = seconds
      c.timeoutIntervalForResource = total
      c.requestCachePolicy = .reloadIgnoringLocalCacheData
      c.httpMaximumConnectionsPerHost = 6
      c.httpAdditionalHeaders = [Remote.header: "\(Remote.version)"].merging(library.map { [Remote.library: $0] } ?? [:]) { $1 }
      return URLSession(configuration: c)
    }
    quick = session(10, total: 40)
    // Also the line that stays open. The Mac says something every 10 seconds, so 25 of silence means it is gone.
    steady = session(25, total: 7 * 86400)
  }
  deinit { quick.invalidateAndCancel(); steady.invalidateAndCancel() }

  /// Accepts what the code holds or someone types: "mac.tail1.ts.net:8444", with or without https. Nil when it is not an address of a Mac.
  public static func address(_ typed: String) -> URL? {
    var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    // The page a camera opens passes the address along like this.
    if t.lowercased().hasPrefix("reddle://connect"), let to = URLComponents(string: t)?.queryItems?.first(where: { $0.name == "to" })?.value { t = to }
    if !t.contains("://") { t = "https://" + t }
    guard let c = URLComponents(string: t), let host = c.host?.lowercased(), c.user == nil, c.password == nil, ["", "/"].contains(c.path), c.query == nil, c.fragment == nil else { return nil }
    let here = host == "127.0.0.1" || host == "localhost"
    // Plain http only ever reaches this very device, which is how the simulator talks to the Mac.
    guard c.scheme?.lowercased() == "https" || here && c.scheme?.lowercased() == "http" else { return nil }
    guard here || host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".") && host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) }) else { return nil }
    var out = URLComponents()
    (out.scheme, out.host, out.port) = (c.scheme!.lowercased(), host, c.port == 443 ? nil : c.port)
    return out.url
  }

  private func request(_ path: String, body: Data? = nil, tag: String? = nil) -> URLRequest {
    var r = URLRequest(url: URL(string: origin.absoluteString + path)!)
    if let body {
      (r.httpMethod, r.httpBody) = ("POST", body)
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.timeoutInterval = 20
    }
    if let tag { r.setValue(tag, forHTTPHeaderField: "If-None-Match") }
    return r
  }

  private static func check(_ res: URLResponse, _ body: @autoclosure () -> Data) throws -> HTTPURLResponse {
    guard let h = res as? HTTPURLResponse else { throw Away(.wrong, "That isn\u{2019}t a Reddle address.") }
    if (200..<300).contains(h.statusCode) || h.statusCode == 304 { return h }
    let said = (try? JSONDecoder().decode(Remote.Problem.self, from: body()))?.error
    switch h.statusCode {
    case 403: throw Away(.denied, "This iPhone isn\u{2019}t allowed to connect. \(said ?? "Check access on your Mac.")")
    case 409: throw Away(.wrong, said ?? "Another Reddle answers at this address. Scan the code on your Mac again.")
    case 426: throw Away(.version, said ?? "Update Reddle on your Mac, then try again.")
    // Tailscale answers for a server that is not there.
    case 502, 503, 504: throw Away(.stopped, said ?? "Reddle isn\u{2019}t running on your Mac.")
    default: throw said.map { Failed(status: h.statusCode, text: $0) } ?? Away(.wrong, "That isn\u{2019}t a Reddle address.") as Error
    }
  }

  /// The Mac is there and said no to this one thing.
  public struct Failed: Error, LocalizedError { public var status: Int; public var text: String; public var errorDescription: String? { text } }

  struct Answer<T> { var value: T?; var tag: String? }

  /// `value` is nil when nothing changed since `tag`.
  func get<T: Decodable>(_ path: String, tag: String? = nil, as type: T.Type = T.self) async throws -> Answer<T> {
    let (d, res) = try await quick.data(for: request(path, tag: tag))
    let h = try Link.check(res, d)
    guard h.statusCode != 304 else { return Answer(value: nil, tag: tag) }
    guard let v = try? JSONDecoder().decode(T.self, from: d) else { throw Away(.wrong, "That isn\u{2019}t a Reddle address.") }
    return Answer(value: v, tag: h.value(forHTTPHeaderField: "ETag"))
  }

  func post<B: Encodable, T: Decodable>(_ path: String, _ body: B, as type: T.Type = T.self) async throws -> Answer<T> {
    let (d, res) = try await steady.data(for: request(path, body: try JSONEncoder().encode(body)))
    _ = try Link.check(res, d)
    guard let v = try? JSONDecoder().decode(T.self, from: d) else { throw Away(.version, "Update Reddle on your Mac, then try again.") }
    return Answer(value: v, tag: nil)
  }

  public func hello() async throws -> Remote.Hello {
    do {
      let h: Remote.Hello = try await get("/api/hello").value!
      guard Remote.plain(h.id) else { throw Away(.wrong, "That isn\u{2019}t a Reddle address.") }
      return h
    } catch { throw Away.from(error) }
  }

  /// Calls back every time something changed on the Mac, and at the start. Only ends by throwing.
  func listen(_ heard: @escaping @Sendable (String) async -> Void) async throws {
    let (lines, res) = try await steady.bytes(for: request("/api/events"))
    _ = try Link.check(res, Data())
    for try await l in lines.lines where l.hasPrefix("data: ") { await heard(String(l.dropFirst(6))) }
    throw URLError(.networkConnectionLost)
  }

  /// Fetches a capture, or a small copy, into a file of its own. The caller moves it.
  func fetch(_ media: String, width: Int?) async throws -> URL {
    let (u, res) = try await steady.download(for: request("/media/\(media)\(width.map { "?w=\($0)" } ?? "")"))
    do { _ = try Link.check(res, (try? Data(contentsOf: u)) ?? Data()) } catch {
      try? FileManager.default.removeItem(at: u)
      throw error
    }
    return u
  }

  /// Asks the Mac how many bytes a capture or small copy takes, without fetching it.
  func size(_ media: String, width: Int?) async throws -> Int64? {
    var r = request("/media/\(media)\(width.map { "?w=\($0)" } ?? "")")
    r.httpMethod = "HEAD"
    let (d, res) = try await quick.data(for: r)
    let h = try Link.check(res, d)
    return h.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
  }
}
