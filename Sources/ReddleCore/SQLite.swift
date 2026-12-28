import Foundation
import SQLite3

public enum SQLValue: Equatable, Sendable {
  case null, int(Int64), real(Double), text(String)
  public var int: Int64? {
    switch self { case .int(let v): v; case .real(let v): Int64(v); default: nil }
  }
  public var double: Double? {
    switch self { case .int(let v): Double(v); case .real(let v): v; default: nil }
  }
  public var string: String? { if case .text(let v) = self { v } else { nil } }
  public var any: Any {
    switch self { case .null: NSNull(); case .int(let v): v; case .real(let v): v; case .text(let v): v }
  }
}

public protocol SQLBindable { var sql: SQLValue { get } }
extension Int64: SQLBindable { public var sql: SQLValue { .int(self) } }
extension Int: SQLBindable { public var sql: SQLValue { .int(Int64(self)) } }
extension Double: SQLBindable { public var sql: SQLValue { .real(self) } }
extension String: SQLBindable { public var sql: SQLValue { .text(self) } }
extension SQLValue: SQLBindable { public var sql: SQLValue { self } }
extension Optional: SQLBindable where Wrapped: SQLBindable { public var sql: SQLValue { self?.sql ?? .null } }

public struct Row {
  public let columns: [String]
  public let values: [SQLValue]
  public subscript(_ name: String) -> SQLValue {
    guard let i = columns.firstIndex(of: name) else { return .null }
    return values[i]
  }
  func s(_ n: String) -> String { self[n].string ?? "" }
  func i(_ n: String) -> Int64 { self[n].int ?? 0 }
  func io(_ n: String) -> Int64? { self[n].int }
  func d(_ n: String) -> Double { self[n].double ?? 0 }
  func dOpt(_ n: String) -> Double? { self[n].double }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class Database {
  let handle: OpaquePointer
  public let path: String
  public let readOnly: Bool
  /// False when this process may only read the file, for example in an agent's sandbox.
  public var canWrite: Bool { sqlite3_db_readonly(handle, "main") == 0 }

  public init(path: String, readOnly: Bool = false) throws {
    var h: OpaquePointer?
    let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    let rc = sqlite3_open_v2(path, &h, flags | SQLITE_OPEN_FULLMUTEX, nil)
    guard rc == SQLITE_OK, let h else {
      let why = h.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(rc)"
      sqlite3_close(h)
      throw ReddleError("Could not open \(path): \(why)")
    }
    handle = h
    self.path = path
    self.readOnly = readOnly
    sqlite3_busy_timeout(h, 5000)
    // Rollback journal, not WAL: agents in a read-only sandbox can still read the file.
    if !readOnly { _ = try? query("PRAGMA journal_mode = TRUNCATE") }
    try run("PRAGMA foreign_keys = ON")
  }

  deinit { sqlite3_close_v2(handle) }

  private func error(_ sql: String) -> ReddleError { ReddleError("\(String(cString: sqlite3_errmsg(handle)))\n  in: \(sql)") }

  @discardableResult
  public func query(_ sql: String, _ args: [SQLBindable?] = []) throws -> [Row] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw error(sql) }
    defer { sqlite3_finalize(stmt) }
    for (i, arg) in args.enumerated() {
      let n = Int32(i + 1)
      switch arg?.sql ?? .null {
      case .null: sqlite3_bind_null(stmt, n)
      case .int(let v): sqlite3_bind_int64(stmt, n, v)
      case .real(let v): sqlite3_bind_double(stmt, n, v)
      case .text(let v): sqlite3_bind_text(stmt, n, v, -1, transient)
      }
    }
    let count = sqlite3_column_count(stmt)
    let names = (0..<count).map { String(cString: sqlite3_column_name(stmt, $0)) }
    var rows: [Row] = []
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_ROW:
        rows.append(
          Row(
            columns: names,
            values: (0..<count).map { c in
              switch sqlite3_column_type(stmt, c) {
              case SQLITE_INTEGER: .int(sqlite3_column_int64(stmt, c))
              case SQLITE_FLOAT: .real(sqlite3_column_double(stmt, c))
              case SQLITE_NULL: .null
              default: sqlite3_column_text(stmt, c).map { .text(String(cString: $0)) } ?? .null
              }
            }))
      case SQLITE_DONE: return rows
      default: throw error(sql)
      }
    }
  }

  public func run(_ sql: String, _ args: [SQLBindable?] = []) throws { try query(sql, args) }

  public func insert(_ sql: String, _ args: [SQLBindable?] = []) throws -> Int64 {
    try query(sql, args)
    return sqlite3_last_insert_rowid(handle)
  }

  public func script(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error(sql) }
  }

  public var changes: Int { Int(sqlite3_changes(handle)) }

  private var depth = 0
  public func transaction<T>(_ body: () throws -> T) throws -> T {
    if depth > 0 { return try body() }
    try run("BEGIN IMMEDIATE")
    depth += 1
    defer { depth -= 1 }
    do {
      let r = try body()
      try run("COMMIT")
      return r
    } catch {
      _ = try? query("ROLLBACK")
      throw error
    }
  }

  /// For queries typed by an agent. Reading is allowed, everything else is refused, including
  /// ATTACH and VACUUM INTO, which could otherwise write files even on a read-only connection.
  public static func reader(path: String) throws -> Database {
    let d = try Database(path: path, readOnly: true)
    sqlite3_limit(d.handle, SQLITE_LIMIT_ATTACHED, 0)
    sqlite3_set_authorizer(
      d.handle,
      { _, action, _, _, _, _ in
        switch action {
        case SQLITE_SELECT, SQLITE_READ, SQLITE_FUNCTION, SQLITE_RECURSIVE, SQLITE_PRAGMA: SQLITE_OK
        default: SQLITE_DENY
        }
      }, nil)
    return d
  }

  /// Moves when another connection commits. Used to notice CLI writes while the app is open.
  public var dataVersion: Int64 { (try? query("PRAGMA data_version").first?.values.first?.int) ?? 0 }

  /// Replaces this database's content with another file, safely while others have it open.
  public func restore(from path: String) throws {
    let src = try Database(path: path, readOnly: true)
    guard let b = sqlite3_backup_init(handle, "main", src.handle, "main") else { throw error("backup") }
    sqlite3_backup_step(b, -1)
    guard sqlite3_backup_finish(b) == SQLITE_OK else { throw error("backup") }
  }
}
