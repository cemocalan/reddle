import AppKit
import CoreImage
import ReddleCore
import SwiftUI

/// Lets the reviewer's iPhone in. It asks `reddle phone`, which does the work, so the app and the command always agree.
struct PhoneSheet: View {
  let model: AppModel
  struct Answer: Decodable { var on: Bool, address: String?, running: Bool, problem: String?, stray: Bool? }
  @State private var answer: Answer?
  /// What is going on right now, in words.
  @State private var busy: String? = "Checking Tailscale\u{2026}"
  @State private var failed: String?
  /// Turning off did not work all the way. Then the way on is to turn off again, and never on.
  @State private var stuck = false
  @State private var copied = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let on = answer?.on == true, address = answer?.address, half = !on && (stuck || answer?.stray == true)
    VStack(alignment: .leading, spacing: 0) {
      Text("Connect iPhone").face(Tokens.heading)
      if on, let address {
        HStack(alignment: .top, spacing: 20) {
          code(address)
          VStack(alignment: .leading, spacing: 10) {
            Text("1. Turn on Tailscale on your iPhone.")
            Text("2. Open Reddle there and scan this code.").fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
              Text("Or type this address").face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
              Text(address.replacingOccurrences(of: "https://", with: "")).face(Tokens.label).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              Button(copied ? "Copied" : "Copy address") {
                NSPasteboard.app.clearContents()
                copied = NSPasteboard.app.setString(address, forType: .string)
              }.buttonStyle(Quiet()).padding(.leading, -10)
            }.padding(.top, 4)
          }.face(Tokens.body)
        }.padding(.top, 16)
        Text("Only devices signed in to Tailscale as you can open it. This Mac has to be on and awake. What you do on the iPhone without it is sent later.").face(Tokens.caption).foregroundStyle(Tokens.subtle.color).fixedSize(horizontal: false, vertical: true).padding(.top, 16)
      } else if !on, !half {
        Text("Review your projects on your iPhone. Turn on Tailscale on both devices and sign in with the same account. Nobody else can connect.").face(Tokens.body).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
      }
      if let p = failed ?? answer?.problem ?? (on && answer?.running == false && busy == nil ? "The Reddle server on this Mac does not answer yet." : nil) {
        let (words, link) = PhoneSheet.parts(p)
        VStack(alignment: .leading, spacing: 4) {
          // With an address it is a step to take, and not something that went wrong.
          Text(words).foregroundStyle(link == nil ? Tokens.accent.color : Tokens.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          if let link { Link(link.path == "/admin/dns" ? "Open Tailscale DNS settings" : link.host() ?? "Open", destination: link).foregroundStyle(Tokens.accent.color).fontWeight(.semibold).pointerStyle(.link).help(link.absoluteString) }
        }.face(Tokens.body).padding(.top, 12)
      }
      HStack(spacing: 8) {
        if on { Button("Turn off") { ask("off", "Turning off\u{2026}") }.buttonStyle(Quiet()).disabled(busy != nil).padding(.leading, -10) }
        if let busy { ProgressView().controlSize(.small); Text(busy).face(Tokens.label).foregroundStyle(Tokens.subtle.color) }
        Spacer(minLength: 0)
        if on {
          if answer?.problem != nil || answer?.running == false { Button("Try again") { ask("on", "Turning on\u{2026}") }.buttonStyle(Quiet()).disabled(busy != nil) }
          Button("Done") { dismiss() }.buttonStyle(Primary()).keyboardShortcut(.defaultAction)
        } else {
          Button("Cancel") { dismiss() }.buttonStyle(Quiet())
          Button(half ? "Turn off" : failed == nil ? "Turn on" : "Try again") { half ? ask("off", "Turning off\u{2026}") : ask("on", "Turning on\u{2026}") }.buttonStyle(Primary()).keyboardShortcut(.defaultAction).disabled(busy != nil)
        }
      }.padding(.top, 22)
    }
    .background(Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true))
    .padding(24).frame(width: 460).background(Tokens.surface.color).foregroundStyle(Tokens.ink.color).face(Tokens.control).tint(Tokens.accent.color)
    .onAppear { ask(nil, "Checking Tailscale\u{2026}") }
    .onDisappear { model.canvas?.takeFocus() }
  }

  /// Dark on white in both appearances, as some cameras only read that.
  @ViewBuilder private func code(_ address: String) -> some View {
    let f = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(address.utf8), "inputCorrectionLevel": "M"])
    if let i = f?.outputImage, let cg = CIContext().createCGImage(i, from: i.extent) {
      Image(decorative: cg, scale: 1).interpolation(.none).resizable().frame(width: 160, height: 160).padding(8)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous).strokeBorder(Tokens.line.color))
        .accessibilityElement().accessibilityLabel("Code to scan with your iPhone")
    }
  }

  /// Takes the address off the end of a message, for a link with a name.
  private static func parts(_ s: String) -> (words: String, link: URL?) {
    guard let r = s.range(of: ": https://", options: .backwards), let u = URL(string: String(s[r.lowerBound...].dropFirst(2))) else { return (s, nil) }
    return (s[..<r.lowerBound] + ".", u)
  }

  private func ask(_ what: String?, _ words: String) {
    guard let home = model.store?.home else { busy = nil; return }
    (busy, failed, copied) = (words, nil, false)
    Task {
      let (r, now) = await Task.detached { () -> (Result<Answer, Error>, Answer?) in
        let r = Result { try PhoneSheet.run(what, home) }
        // What did not work may still have changed something.
        if case .failure = r, what != nil { return (r, try? PhoneSheet.run(nil, home)) }
        return (r, try? r.get())
      }.value
      busy = nil
      answer = now ?? answer
      if case .failure(let e) = r { failed = e.localizedDescription }
      if what != nil { stuck = what == "off" && failed != nil }
    }
  }

  private nonisolated static func run(_ what: String?, _ home: URL) throws -> Answer {
    let packed = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/reddle")
    let p = Process(), out = Pipe(), errs = Pipe()
    p.executableURL = FileManager.default.isExecutableFile(atPath: packed.path) ? packed : Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("reddle")
    p.arguments = ["phone"] + (what.map { [$0] } ?? []) + ["--json"]
    p.environment = ProcessInfo.processInfo.environment.merging(["REDDLE_HOME": home.path]) { $1 }
    (p.standardOutput, p.standardError) = (out, errs)
    try p.run()
    let d = out.fileHandleForReading.readDataToEndOfFile(), e = errs.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
      let why = String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      let name = "reddle: "
      throw ReddleError(why.hasPrefix(name) ? String(why.dropFirst(name.count)) : why.isEmpty ? "Couldn\u{2019}t turn this on" : why)
    }
    return try JSONDecoder().decode(Answer.self, from: d)
  }
}
