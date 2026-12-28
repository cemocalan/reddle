import AppKit
import ReddleCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  let model = AppModel()
  var window: NSWindow!
  private var pendingLink: String?
  private var looks: NSKeyValueObservation?

  func applicationWillFinishLaunching(_ n: Notification) {
    applyAppearance(UserDefaults.standard.string(forKey: "appearance") ?? "system")
    NSApp.mainMenu = buildMenu()
  }

  func applicationDidFinishLaunching(_ n: Notification) {
    let area = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let size = NSSize(width: min(1320, area.width), height: min(840, area.height))
    var kind = NSWindow.self
    #if DEBUG
      if ProcessInfo.processInfo.environment["REDDLE_DRIVE"] != nil { kind = QuietWindow.self }
    #endif
    window = kind.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = "Reddle"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.minSize = Tokens.Layout.minimum
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.collectionBehavior = [.fullScreenPrimary]
    model.window = window
    model.start()
    let host = NSHostingView(rootView: RootView(model: model))
    host.sizingOptions = []
    window.contentView = host
    window.center()
    // Switching between light and dark puts the window buttons back where macOS wants them.
    looks = window.observe(\.effectiveAppearance) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.centreLights() } } }
    #if DEBUG
      if TestDriver.start(self) { return }
    #endif
    window.setFrameAutosaveName("Main")
    window.makeKeyAndOrderFront(nil)
    centreLights()
    NSApp.activate()
    if let l = pendingLink { model.open(ref: l) }
  }

  // MARK: window

  /// The title bar is taller than the standard one, so the buttons need moving to its middle.
  func centreLights() {
    guard let close = window.standardWindowButton(.closeButton), let bar = close.superview, let box = bar.superview, !window.styleMask.contains(.fullScreen) else { return }
    let h = Tokens.Layout.bar
    box.frame = NSRect(x: 0, y: window.frame.height - h, width: window.frame.width, height: h)
    bar.frame = box.bounds
    for (i, t) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
      if let b = window.standardWindowButton(t) { b.setFrameOrigin(NSPoint(x: 20 + CGFloat(i) * 20, y: (h - b.frame.height) / 2)) }
    }
  }
  func windowDidResize(_ n: Notification) { centreLights() }
  func windowDidBecomeKey(_ n: Notification) { centreLights(); model.refresh() }
  func windowDidResignKey(_ n: Notification) { model.flush(); centreLights() }
  func windowDidExitFullScreen(_ n: Notification) { centreLights() }

  func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
    if model.erasing { model.quitting = true; return .terminateLater }
    if model.flush() { model.closeEditor(); return .terminateNow }
    let a = NSAlert()
    a.messageText = "Couldn't save this note"
    a.informativeText = "Copy the text before you quit, or go back and try again."
    a.addButton(withTitle: "Go back")
    a.addButton(withTitle: "Quit anyway")
    return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
  }
  func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows v: Bool) -> Bool { if !v { window.makeKeyAndOrderFront(nil) }; return true }

  func application(_ a: NSApplication, open urls: [URL]) {
    guard let ref = urls.first?.lastPathComponent, Store.parse(ref) != nil else { return }
    if window == nil { pendingLink = ref } else {
      window.makeKeyAndOrderFront(nil)
      model.open(ref: ref)
    }
  }

  func applyAppearance(_ s: String) {
    UserDefaults.standard.set(s, forKey: "appearance")
    NSApp.appearance = s == "light" ? NSAppearance(named: .aqua) : s == "dark" ? NSAppearance(named: .darkAqua) : nil
  }

  // MARK: menus

  private struct Command { var enabled: @MainActor () -> Bool; var on: @MainActor () -> Bool; var run: @MainActor () -> Void; var title: (@MainActor () -> String)? }
  private var commands: [Int: Command] = [:]

  @objc func runCommand(_ sender: NSMenuItem) { commands[sender.tag]?.run() }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let c = commands[item.tag] else { return true }
    item.state = c.on() ? .on : .off
    if let t = c.title { item.title = t(); return c.enabled() }
    if window?.attachedSheet != nil { return false }
    // Plain letters belong to whatever text is being typed.
    if item.keyEquivalentModifierMask.intersection([.command, .control, .option]).isEmpty, !item.keyEquivalent.isEmpty, window?.firstResponder is NSText { return false }
    return c.enabled()
  }

  private func buildMenu() -> NSMenu {
    let bar = NSMenu()
    func menu(_ title: String) -> NSMenu {
      let top = NSMenuItem(), m = NSMenu(title: title)
      top.submenu = m
      bar.addItem(top)
      return m
    }
    var tag = 1000
    func add(
      _ m: NSMenu, _ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = [], if enabled: @escaping @MainActor () -> Bool = { true },
      on: @escaping @MainActor () -> Bool = { false }, live: (@MainActor () -> String)? = nil, _ run: @escaping @MainActor () -> Void
    ) {
      tag += 1
      let i = NSMenuItem(title: title, action: #selector(runCommand), keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      i.target = self
      i.tag = tag
      commands[tag] = Command(enabled: enabled, on: on, run: run, title: live)
      m.addItem(i)
    }
    func system(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      m.addItem(i)
    }
    func arrow(_ k: Int) -> String { String(UnicodeScalar(k)!) }
    let model = model
    let loaded = { @MainActor in model.ws != nil }
    let onScreen = { @MainActor in model.mode == .screen && model.screen != nil }

    let app = menu("Reddle")
    system(app, "About Reddle", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
    app.addItem(.separator())
    let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
    services.submenu = NSMenu(title: "Services")
    NSApp.servicesMenu = services.submenu
    app.addItem(services)
    app.addItem(.separator())
    system(app, "Hide Reddle", #selector(NSApplication.hide(_:)), "h")
    system(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
    system(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
    app.addItem(.separator())
    system(app, "Quit Reddle", #selector(NSApplication.terminate(_:)), "q")

    let file = menu("File")
    add(file, "Switch project…", "o", .command, if: loaded) { model.switcherOpen = true }
    add(file, "Manage projects…", if: { model.failure == nil }) { model.startManaging() }
    add(file, "Hand off…", "e", [.command, .shift], if: { model.canHandOff }) { model.closeEditor(); model.playback.pause(); model.handoffOpen = true }
    file.addItem(.separator())
    add(file, "Connect iPhone…", if: { model.failure == nil }) { model.closeEditor(); model.playback.pause(); model.phoneOpen = true }
    file.addItem(.separator())
    system(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")

    let edit = menu("Edit")
    // While you type, undo the typing. Otherwise undo the last note, mark or verdict.
    // Nothing changes behind a sheet, except what Manage projects itself just did.
    let history = { @MainActor [weak self] (back: Bool) -> UndoManager? in
      let sheet = self?.window.attachedSheet, w = sheet ?? self?.window, all = model.undo
      if let own = (w?.firstResponder as? NSTextView)?.undoManager, sheet == nil || !model.managing || (back ? own.canUndo : own.canRedo) { return own }
      if sheet == nil { return all }
      let step = back ? all.undoActionName : all.redoActionName
      return model.managing && model.question == nil && ["Rename", "Delete Project", "Delete Version"].contains(step) ? all : nil
    }
    add(edit, "Undo", "z", .command, if: { history(true)?.canUndo ?? false }, live: { history(true)?.undoMenuItemTitle ?? "Undo" }) { history(true)?.undo() }
    add(edit, "Redo", "z", [.command, .shift], if: { history(false)?.canRedo ?? false }, live: { history(false)?.redoMenuItemTitle ?? "Redo" }) { history(false)?.redo() }
    edit.addItem(.separator())
    system(edit, "Cut", #selector(NSText.cut(_:)), "x")
    system(edit, "Copy", #selector(NSText.copy(_:)), "c")
    system(edit, "Paste", #selector(NSText.paste(_:)), "v")
    system(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

    let view = menu("View")
    add(view, "Map", "m", if: loaded, on: { model.mode == .map }) { model.setMode(model.mode == .map ? .screen : .map) }
    add(view, "Compare", "c", if: { onScreen() && model.screen?.previous != nil }, on: { model.comparing }) { model.toggleCompare() }
    add(view, "Notes", "n", [.command, .shift], if: loaded, on: { model.notesOpen }) { model.setNotes(open: !model.notesOpen) }
    add(view, "Hide marks", "h", if: loaded, on: { model.marksHidden }) { model.marksHidden.toggle() }
    view.addItem(.separator())
    add(view, "Zoom in", "=", .command, if: loaded) { model.canvas?.zoom(by: 1.25) }
    add(view, "Zoom out", "-", .command, if: loaded) { model.canvas?.zoom(by: 0.8) }
    add(view, "Fit", "0", .command, if: loaded) { model.canvas?.fit() }
    add(view, "Fit width", "0", [.command, .shift], if: onScreen) { model.canvas?.fitWidthCommand() }
    add(view, "Actual size", "1", .command, if: loaded) { model.canvas?.actualSize() }
    view.addItem(.separator())
    let look = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
    look.submenu = NSMenu(title: "Appearance")
    for (t, v) in [("System", "system"), ("Light", "light"), ("Dark", "dark")] {
      add(look.submenu!, t, on: { (UserDefaults.standard.string(forKey: "appearance") ?? "system") == v }) { [weak self] in self?.applyAppearance(v) }
    }
    view.addItem(look)
    system(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

    let review = menu("Review")
    add(review, "Previous screen", arrow(NSLeftArrowFunctionKey), if: onScreen) { model.step(-1) }
    add(review, "Next screen", arrow(NSRightArrowFunctionKey), if: onScreen) { model.step(1) }
    add(review, "Choose screen…", "j", .command, if: loaded) { if model.mode == .map { model.setMode(.screen) }; model.screenListOpen = true }
    add(review, "Next unreviewed", arrow(NSRightArrowFunctionKey), .shift, if: loaded) { model.nextUnreviewed() }
    review.addItem(.separator())
    add(review, "Looks good and next", "g", if: onScreen) { model.looksGood() }
    add(review, "Mark as needs work", if: onScreen) { if let s = model.screen { model.setVerdict(.needsWork, on: s.id) } }
    add(review, "Mark as not reviewed", if: onScreen) { if let s = model.screen { model.setVerdict(.unreviewed, on: s.id) } }
    review.addItem(.separator())
    add(review, "Add screen note", "n", if: { model.screen != nil }) { model.addScreenNote() }
    let clip = { @MainActor in onScreen() && !model.playback.players.isEmpty }
    add(review, "Add note on whole clip", "n", .shift, if: clip) { model.addWholeNote() }
    add(review, "Add flow note", if: { model.screen?.flowId != nil }) { model.addFlowNote(nil) }
    add(review, "Add version note", if: loaded) { model.addVersionNote() }
    review.addItem(.separator())
    add(review, "Review fixes", if: { model.fixCount > 0 }) { model.reviewFixes() }
    add(review, "Accept fix", "\r", .command, if: { model.canDecide }) { if let n = model.fixNote { model.accept(n.id) } }
    add(review, "Reopen", "r", [.command, .shift], if: { model.canDecide }) { if let n = model.fixNote { model.reopen(n.id) } }
    review.addItem(.separator())
    add(review, "Play or pause", if: clip) { model.playback.toggle() }
    add(review, "Previous frame", ",", if: clip) { model.playback.step(-1) }
    add(review, "Next frame", ".", if: clip) { model.playback.step(1) }
    add(review, "Set range start", "[", if: clip) { model.startRange() }
    add(review, "Set range end", "]", if: clip) { model.endRange() }
    add(review, "Loop", "l", if: clip, on: { model.playback.looping }) { model.playback.set(looping: !model.playback.looping) }
    review.addItem(.separator())
    add(review, "Clear notes on this screen…", if: { model.screenId.map { !model.clearable($0, everywhere: false).isEmpty } ?? false }) { model.startClearing(model.screenId) }
    add(review, "Clear notes in this project…", if: { !model.clearable(nil, everywhere: true).isEmpty }) { model.startClearing(nil) }
    review.addItem(.separator())
    add(review, "Delete screen…", if: { model.screen != nil }) { model.ask(delete: model.screenId) }
    add(review, "Delete flow…", if: { model.flow(of: model.screen) != nil }) { model.ask(delete: model.screen?.flowId) }

    let tools = menu("Tools")
    for t in Tool.allCases { add(tools, t.title, t.key, on: { model.tool == t }) { model.tool = t } }
    tools.addItem(.separator())
    add(tools, "Add mark to note", if: { model.note(model.selectedNoteId)?.screenId != nil }) { if let id = model.selectedNoteId { model.armExtraMark(id) } }

    let win = menu("Window")
    system(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
    system(win, "Zoom", #selector(NSWindow.performZoom(_:)))
    win.addItem(.separator())
    system(win, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    NSApp.windowsMenu = win

    let help = menu("Help")
    add(help, "Keyboard shortcuts", "?") { model.helpOpen = true }
    NSApp.helpMenu = help
    return bar
  }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
