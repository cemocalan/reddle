#if DEBUG
  import AppKit
  import QuartzCore
  import ReddleCore

  /// Test runs press keys that nothing answers. macOS would beep at whoever is using the computer.
  final class QuietWindow: NSWindow {
    override func keyDown(with event: NSEvent) {}
    override func noResponder(for eventSelector: Selector) {}
  }

  /// Debug builds only. Reads one JSON command per line from REDDLE_DRIVE and answers on REDDLE_DRIVE.out.
  /// Events go through the window like real ones, without taking over the mouse or stealing focus.
  @MainActor enum TestDriver {
    static var timer: Timer?
    static var offset: UInt64 = 0

    static func start(_ app: AppDelegate) -> Bool {
      guard let path = ProcessInfo.processInfo.environment["REDDLE_DRIVE"] else { return false }
      NSApp.setActivationPolicy(.accessory)
      let e = ProcessInfo.processInfo.environment
      if let s = e["REDDLE_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), s.count == 2 { app.window.setContentSize(NSSize(width: s[0], height: s[1])) }
      if let a = e["REDDLE_LOOK"] { NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua) }
      app.window.orderBack(nil)
      app.centreLights()
      FileManager.default.createFile(atPath: path + ".out", contents: nil)
      timer = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { poll(app, path) } }
      RunLoop.main.add(timer!, forMode: .common)  // also while AppKit tracks the mouse
      return true
    }

    static func poll(_ app: AppDelegate, _ path: String) {
      guard let h = FileHandle(forReadingAtPath: path) else { return }
      try? h.seek(toOffset: offset)
      guard let data = try? h.readToEnd(), let end = data.lastIndex(of: 10) else { return }
      offset += UInt64(end - data.startIndex + 1)
      for line in data[..<end].split(separator: 10) {
        guard let c = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
        let out = run(app, c)
        if let o = FileHandle(forWritingAtPath: path + ".out"), let d = try? JSONSerialization.data(withJSONObject: ["id": c["id"] ?? 0, "result": out]) {
          o.seekToEndOfFile()
          o.write(d + Data([10]))
        }
      }
    }

    static func run(_ app: AppDelegate, _ c: [String: Any]) -> Any {
      let w = app.window!, m = app.model
      func num(_ k: String) -> CGFloat { CGFloat((c[k] as? NSNumber)?.doubleValue ?? 0) }
      let target = w.attachedSheet ?? w
      /// Points from the top left of the window, or of the sheet when one is open.
      func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: target.contentView!.bounds.height - y) }
      func mouse(_ t: NSEvent.EventType, _ p: NSPoint, _ n: Int = 1) {
        let flags: NSEvent.ModifierFlags = c["shift"] as? Bool == true ? .shift : []
        if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.sendEvent(e) }
      }
      switch c["do"] as? String {
      case "click":
        let p = at(num("x"), num("y"))
        for n in 1...max(1, Int(num("count"))) { mouse(.leftMouseDown, p, n); mouse(.leftMouseUp, p, n) }
      case "drag":
        let pts = (c["points"] as? [[Double]] ?? []).map { at($0[0], $0[1]) }
        guard let a = pts.first, let z = pts.last else { return "no points" }
        mouse(.leftMouseDown, a)
        var last = a
        for p in pts.dropFirst() {
          for k in 1...8 { mouse(.leftMouseDragged, NSPoint(x: last.x + (p.x - last.x) * CGFloat(k) / 8, y: last.y + (p.y - last.y) * CGFloat(k) / 8)) }
          last = p
        }
        mouse(.leftMouseUp, z)
      case "hover":
        // Hovering follows the real pointer, so hand the move to the views that would hear about it.
        let p = at(num("x"), num("y")), v = target.contentView!
        if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { v.mouseMoved(with: e) }
      case "ax":  // what VoiceOver walks through: role, words, selected, depth. An app may ask this about itself, from another thread
        let done = c["to"] as? String ?? "", pid = getpid()
        Thread.detachNewThread {
          var out: [[String]] = []
          func ask(_ e: AXUIElement, _ name: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
          func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 40 else { return }
            let words = ["AXDescription", "AXTitle", "AXValue"].compactMap { ask(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " | ")
            out.append([ask(e, "AXRole") as? String ?? "", words, ask(e, "AXSelected") as? Bool == true ? "selected" : "", String(depth)])
            for k in (ask(e, "AXChildrenInNavigationOrder") ?? ask(e, "AXChildren")) as? [AXUIElement] ?? [] { walk(k, depth + 1) }
          }
          let app = AXUIElementCreateApplication(pid)
          for w in ask(app, "AXWindows") as? [AXUIElement] ?? [] { walk(w, 0) }
          try? JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: done), options: .atomic)
        }
      case "tip": if let id = c["to"] as? String { m.tips.enter(id) } else { m.tips.dismiss() }
      case "select": m.playback.select(Double(num("from")), Double(num("to"))); m.playback.seek(Double(num("from")))
      case "speed": m.playback.set(speed: Double(num("to")))
      case "hear": m.playback.hear(m.playback.audible.last)
      case "key":
        var flags: NSEvent.ModifierFlags = []
        let mods = c["mods"] as? String ?? ""
        if mods.contains("cmd") { flags.insert(.command) }
        if mods.contains("shift") { flags.insert(.shift) }
        // Real events carry the key's code too, and menus match on it.
        let codes: [String: Int] = ["a": 0, "h": 4, "g": 5, "z": 6, "c": 8, "v": 9, "r": 15, "e": 14, "o": 31, "p": 35, "j": 38, "n": 45, "m": 46, "d": 2, "l": 37, "[": 33, "]": 30, "0": 29, "1": 18, "=": 24, "-": 27, "/": 44]
        let s = c["key"] as? String ?? ""
        let code = UInt16(c["code"] as? Int ?? 0) != 0 ? UInt16(num("code")) : UInt16(codes[s] ?? 0)
        for t in [NSEvent.EventType.keyDown, .keyUp] {
          if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
            // For menus, let macOS fill in the characters from the key code, as it does for a real key press.
            if t == .keyDown, flags.contains(.command), let g = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
              g.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
              if let real = NSEvent(cgEvent: g), NSApp.mainMenu!.performKeyEquivalent(with: real) { continue }
            }
            // Buttons in a sheet answer Return and Escape through key equivalents, which only the key window gets by itself.
            if t == .keyDown, w.attachedSheet != nil, target.performKeyEquivalent(with: e) { continue }
            target.sendEvent(e)
          }
        }
      case "type":
        guard let t = target.firstResponder as? NSTextView else { return "no text field has focus: \(String(describing: target.firstResponder))" }
        t.insertText(c["text"] as? String ?? "", replacementRange: t.selectedRange())
      case "scroll":
        guard let cv = m.canvas, let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(num("dy")), wheel2: Int32(num("dx")), wheel3: 0), let ns = NSEvent(cgEvent: e) else { return "no" }
        cv.scrollWheel(with: ns)
      case "zoom": m.canvas?.zoom(by: num("by"), at: m.canvas!.convert(at(num("x"), num("y")), from: nil))
      case "size": w.setContentSize(NSSize(width: num("w"), height: num("h")))
      case "look": NSApp.appearance = NSAppearance(named: c["to"] as? String == "dark" ? .darkAqua : .aqua)
      case "version": m.show(version: c["to"] as? String ?? "")
      case "open": m.open(ref: c["ref"] as? String ?? "")
      case "filter": m.setFilter(NoteFilter(rawValue: c["to"] as? String ?? "") ?? .all)
      case "reply": m.replies[c["note"] as? String ?? ""] = c["text"] as? String
      case "undo": m.undo.undo()
      case "redo": m.undo.redo()
      case "manage": m.startManaging(c["tab"] as? String == "deleted" ? .deleted : .projects)
      case "ask": m.ask(delete: c["ref"] as? String)
      case "good": m.askForGood(m.removed.filter { r in (c["refs"] as? [String])?.contains(r.id) ?? true })
      case "rename": m.startNaming(c["ref"] as? String ?? "")
      case "seek": m.playback.seek(Double(num("t")))
      case "menu":
        let all = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
        guard let i = all.first(where: { $0.title == c["title"] as? String }), let menu = i.menu else { return "no such menu item" }
        menu.update()
        guard i.isEnabled else { return "disabled" }
        menu.performActionForItem(at: menu.index(of: i))
      case "clipboard": return NSPasteboard.app.string(forType: .string) ?? ""
      case "bench":
        // Time to lay out the scene, averaged over a pan.
        let t = CACurrentMediaTime()
        for i in 0..<60 { m.canvas?.zoom(by: i % 2 == 0 ? 1.02 : 1 / 1.02) }
        return (CACurrentMediaTime() - t) / 60 * 1000
      case "quit": NSApp.terminate(nil)
      default: break
      }
      return state(app)
    }

    static func state(_ app: AppDelegate) -> [String: Any] {
      let m = app.model, w = app.window!, cv = m.canvas!
      func box(_ r: CGRect) -> [Int] { let q = cv.convert(r, to: nil); return [Int(q.minX), Int(w.contentView!.bounds.height - q.maxY), Int(q.width), Int(q.height)] }
      return [
        "window": (w.attachedSheet ?? w).windowNumber, "main": w.windowNumber, "extra": NSApp.windows.filter { $0.isVisible && $0 !== w && $0 !== w.attachedSheet }.map(\.windowNumber), "mode": m.mode.rawValue, "screen": m.screen?.key ?? "", "tool": m.tool.rawValue,
        "editing": m.editingId ?? "", "selected": m.selectedNoteId ?? "", "notesOpen": m.notesOpen, "comparing": m.comparing, "zoom": m.zoomText, "status": m.status?.text ?? "",
        "placed": cv.placed.map { ["screen": $0.screenId, "capture": $0.capture.id, "rect": box($0.rect), "clip": box($0.clip)] as [String: Any] },
        "pins": cv.pinRects.map { ["note": $0.note, "rect": box($0.rect)] as [String: Any] }, "sheet": w.attachedSheet != nil, "sheetSize": w.attachedSheet.map { [Int($0.frame.width), Int($0.frame.height)] } ?? [], "time": m.playback.time, "playing": m.playback.playing,
        "times": m.playback.players.values.map { $0.currentTime().seconds }, "focus": String(describing: type(of: (w.attachedSheet ?? w).firstResponder ?? w)), "version": m.ws?.version.name ?? "", "place": m.placeLabel ?? "",
        "range": m.playback.range.map { [$0.lowerBound, $0.upperBound] } ?? [], "speed": m.playback.speed, "looping": m.playback.looping, "heard": m.playback.heard ?? "", "audible": m.playback.audible, "duration": m.playback.duration,
        "managing": m.managing, "tab": m.manager.tab.rawValue, "asked": m.question.map { [$0.title, $0.counts, $0.button] } ?? [], "naming": m.manager.naming.map { [$0.ref, $0.text, $0.error ?? ""] } ?? [], "erasing": m.erasing, "earlier": m.question?.contents.earlier ?? 0, "where": m.question?.place ?? "",
        "removed": m.removed.map(\.id), "cursor": m.manager.cursor[m.manager.tab] ?? "", "expanded": m.manager.expanded.sorted(), "library": m.library.map { [$0.project.name] + $0.versions.map(\.version.name) }, "used": m.usage.map { [$0.total, $0.allFreed] } ?? [],
        "tip": m.tips.shown ?? "", "clearing": m.clearing?.id ?? "", "scopes": Dictionary(uniqueKeysWithValues: (m.ws?.notes ?? []).map { ($0.id, m.scope(of: $0) ?? "") }),
        "track": w.contentView!.firstDescendant(TrackView.self).map { v -> [Int] in let q = v.convert(v.bounds, to: nil); return [Int(q.minX), Int(w.contentView!.bounds.height - q.maxY), Int(q.width), Int(q.height)] } ?? [],
        "fixing": m.fixNote?.id ?? "", "inPanel": m.editInPanel, "lights": { () -> Int in let b = w.standardWindowButton(.closeButton)!; return Int(w.frame.height - b.convert(b.bounds, to: nil).midY) }(),
        "filter": m.filter.rawValue, "draft": m.draft, "older": m.olderCaptureId ?? "", "addingMark": m.addingMarkTo ?? "", "marksHidden": m.marksHidden, "popover": m.switcherOpen || m.screenListOpen,
        "verdicts": Dictionary(uniqueKeysWithValues: (m.ws?.screens ?? []).map { ($0.key, $0.verdict.rawValue) }),
        "fixes": m.fixCount, "loaded": m.panesReady, "panes": m.panes.map(\.id), "nodes": cv.map.nodes.mapValues { box(cv.project($0, cv.cam)) },
        "headings": cv.map.headings.map { box(CGRect(origin: cv.project($0.at, cv.cam), size: CGSize(width: 20, height: 20))) },
        "wires": cv.map.wires.map { ["id": $0.id, "at": box(CGRect(origin: cv.project($0.labelAt, cv.cam), size: .zero))] as [String: Any] },
      ]
    }
  }
#endif
