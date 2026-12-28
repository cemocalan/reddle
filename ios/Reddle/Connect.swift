import AVFoundation
import ReddleLink
import SwiftUI

/// The first thing on a new phone: which Mac?
struct ConnectView: View {
  let stage: Stage
  @State private var address = ""
  @State private var problem: String?
  @State private var task: Task<Void, Never>?
  @State private var scanning = false
  @FocusState private var typing: Bool

  var body: some View {
    GeometryReader { g in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Image(systemName: "macbook.and.iphone").font(.system(size: 38)).frame(height: 44).foregroundStyle(Tokens.ink.color).accessibilityHidden(true)
          Text("Connect to your Mac").face(Tokens.heading).foregroundStyle(Tokens.ink.color).padding(.top, 24).accessibilityAddTraits(.isHeader)
          Text("In Reddle on your Mac, choose File > Connect iPhone. Turn on Tailscale on both devices.").face(Tokens.body).foregroundStyle(Tokens.subtle.color).padding(.top, 8)
          Button { problem = nil; scan() } label: { Label("Scan code", systemImage: "qrcode.viewfinder") }.buttonStyle(.main).padding(.top, 28).disabled(task != nil)
          Text("Mac address").face(Tokens.label).foregroundStyle(Tokens.subtle.color).padding(.top, 24)
          TextField("https://my-mac.tail1234.ts.net:8444", text: $address)
            .face(Tokens.body).keyboardType(.URL).textContentType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.go)
            .focused($typing).onSubmit(connect).padding(.horizontal, 12).frame(minHeight: 52).background(Tokens.raised.color, in: .rect(cornerRadius: 12)).padding(.top, 8)
            .accessibilityLabel("Mac address").disabled(task != nil)
          if let problem { Text(problem).face(Tokens.body).foregroundStyle(Tokens.accent.color).padding(.top, 12).fixedSize(horizontal: false, vertical: true) }
          Group {
            if task != nil {
              HStack(spacing: 12) {
                ProgressView()
                Text("Connecting\u{2026}").face(Tokens.control).foregroundStyle(Tokens.ink.color)
                Spacer()
                Button("Cancel") { task?.cancel(); task = nil }.buttonStyle(.quiet)
              }.frame(minHeight: 48)
            } else {
              Button(problem == nil ? "Connect" : "Try again", action: connect).buttonStyle(SecondButton()).disabled(Link.address(address) == nil)
            }
          }.padding(.top, 12)
        }
        .padding(24).frame(maxWidth: 390 + 48).frame(maxWidth: .infinity, minHeight: g.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let mac = stage.desk.mac {
        Button("Back to \(mac.name)", systemImage: "chevron.left") { task?.cancel(); stage.connecting = false }.buttonStyle(.quiet).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 4)
      }
    }
    .onAppear(perform: take).onChange(of: stage.wanted) { take() }
    .onChange(of: address) { if task == nil { problem = nil } }
    .fullScreenCover(isPresented: $scanning) {
      Scanner { u in scanning = false; address = u.absoluteString; connect() } cancel: { scanning = false }
    }
  }

  /// From the page the camera app opened. The reviewer still has to say yes.
  private func take() { if let w = stage.wanted { address = w; stage.wanted = nil } }

  private func scan() {
    typing = false
    guard AVCaptureDevice.default(for: .video) != nil else { return noCamera() }
    AVCaptureDevice.requestAccess(for: .video) { ok in Task { @MainActor in if ok { scanning = true } else { noCamera() } } }
  }
  private func noCamera() { problem = "Camera unavailable. Paste the Mac address instead."; typing = true }

  private func connect() {
    guard task == nil else { return }
    guard let to = Link.address(address) else { problem = "That isn\u{2019}t a Reddle address."; typing = true; return }
    (typing, problem) = (false, nil)
    task = Task {
      do {
        try await stage.desk.connect(to: to)
        if !Task.isCancelled { stage.connecting = false; stage.review.resume() }
      } catch { if !Task.isCancelled { problem = (error as? Away)?.text ?? error.localizedDescription } }
      task = nil
    }
  }
}

/// Outlined, for what is not the main thing.
struct SecondButton: ButtonStyle {
  @Environment(\.isEnabled) private var on
  func makeBody(configuration c: Configuration) -> some View {
    c.label.face(Tokens.control).foregroundStyle(on ? Tokens.ink.color : Tokens.muted.color).multilineTextAlignment(.center)
      .padding(.horizontal, 20).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 48)
      .background(c.isPressed ? Tokens.pressed.color : Tokens.hover.color, in: .capsule).contentShape(.capsule)
  }
}

private struct Scanner: View {
  var found: (URL) -> Void
  var cancel: () -> Void
  @State private var wrong = false
  var body: some View {
    GeometryReader { g in
      let side = max(120, min(g.size.width - 48, g.size.height - 160, 320))
      ZStack {
        Camera { text in
          if let u = Link.address(text) { found(u) } else { wrong = true }
        }.ignoresSafeArea()
        Rectangle().fill(.black.opacity(0.4)).ignoresSafeArea().reverseMask { Rectangle().frame(width: side, height: side) }
        Corners().stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round)).frame(width: side, height: side).accessibilityHidden(true)
        VStack {
          Text(wrong ? "That isn\u{2019}t a Reddle address." : "Scan the code on your Mac").face(Tokens.title).padding(.top, 24)
          Spacer()
          Button("Cancel", action: cancel).face(Tokens.control).padding(.horizontal, 24).frame(minHeight: 48).glassEffect(.regular.interactive(), in: .capsule).padding(.bottom, 24)
        }.foregroundStyle(.white)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(.black).preferredColorScheme(.dark)
  }
}
private struct Corners: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1, 1), (r.minX, r.maxY, 1, -1), (r.maxX, r.maxY, -1, -1)] {
      p.move(to: CGPoint(x: x + 24 * dx, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + 24 * dy))
    }
    return p
  }
}
extension View {
  fileprivate func reverseMask<M: View>(@ViewBuilder _ m: () -> M) -> some View { mask { Rectangle().ignoresSafeArea().overlay { m().blendMode(.destinationOut) }.compositingGroup() } }
}

private struct Camera: UIViewRepresentable {
  var read: (String) -> Void
  func makeUIView(context: Context) -> Preview { Preview(read) }
  func updateUIView(_ v: Preview, context: Context) {}
  static func dismantleUIView(_ v: Preview, coordinator: ()) { v.stop() }

  final class Preview: UIView, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession(), queue = DispatchQueue(label: "camera"), read: (String) -> Void
    private var last = ""
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    init(_ read: @escaping (String) -> Void) {
      self.read = read
      super.init(frame: .zero)
      let l = layer as! AVCaptureVideoPreviewLayer
      (l.session, l.videoGravity) = (session, .resizeAspectFill)
      guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { return }
      session.addInput(input)
      let out = AVCaptureMetadataOutput()
      guard session.canAddOutput(out) else { return }
      session.addOutput(out)
      out.setMetadataObjectsDelegate(self, queue: .main)
      out.metadataObjectTypes = [.qr]
      queue.async { [session] in session.startRunning() }
    }
    required init?(coder: NSCoder) { fatalError() }
    func stop() { queue.async { [session] in session.stopRunning() } }
    override func layoutSubviews() {
      super.layoutSubviews()
      let o = window?.windowScene?.effectiveGeometry.interfaceOrientation
      (layer as! AVCaptureVideoPreviewLayer).connection?.videoRotationAngle = o == .landscapeRight ? 0 : o == .landscapeLeft ? 180 : 90
    }
    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
      let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue
      MainActor.assumeIsolated {
        guard let text, text != last else { return }  // the same code comes many times a second
        last = text
        read(text)
      }
    }
  }
}

/// How things stand with the Mac.
struct ConnectionSheet: View {
  let stage: Stage
  private var desk: Desk { stage.desk }
  var body: some View {
    SheetFrame("Connection") {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Row(desk.mac?.name ?? "No Mac", desk.mac?.origin.host() ?? "")
          Row("Status", status, colour: desk.reach == .live ? Tokens.good : isAway ? Tokens.accent : Tokens.subtle)
          if desk.unsent > 0 {
            Row("Waiting", desk.reach == .live ? "Sending \(Say.count(desk.unsent, "change"))\u{2026}" : "\(Say.count(desk.unsent, "change")) will send when your Mac is back.")
          }
          if let at = desk.lastSync { Row("Last updated", at.formatted(.relative(presentation: .named))) }
          ForEach(desk.refusals) { r in
            VStack(alignment: .leading, spacing: 8) {
              Text(r.problem).face(Tokens.body).foregroundStyle(Tokens.ink.color)
              if let t = r.text { Text(t).face(Tokens.body).foregroundStyle(Tokens.subtle.color).textSelection(.enabled) }
              HStack(spacing: 20) {
                if let t = r.text { Button("Copy text") { UIPasteboard.general.string = t }.buttonStyle(.quiet) }
                Button("Remove") { desk.forget(refusal: r.id) }.buttonStyle(.quiet)
              }
            }.padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            Divider().overlay(Tokens.rule.color)
          }
          VStack(spacing: 12) {
            if isAway { Button("Try again") { desk.restart(); stage.images.tryAgain() }.buttonStyle(.main) }
            Button("Connect to another Mac") { stage.sheet = nil; stage.connecting = true }.buttonStyle(SecondButton())
          }.padding(.top, 24)
        }.padding(.horizontal, 20).padding(.bottom, 24)
      }
    }
    .presentationDetents(desk.refusals.isEmpty ? [.medium, .large] : [.large])
  }
  private var isAway: Bool { if case .away = desk.reach { true } else { false } }
  private var status: String {
    switch desk.reach {
    case .live: "Connected"
    case .connecting, .off: "Connecting\u{2026}"
    case .away(let a): a.text
    }
  }
  @MainActor private struct Row: View {
    var title: String, text: String, colour: Tokens.Swatch
    init(_ title: String, _ text: String, colour: Tokens.Swatch? = nil) { (self.title, self.text, self.colour) = (title, text, colour ?? Tokens.subtle) }
    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).face(Tokens.title).foregroundStyle(Tokens.ink.color)
        Text(text).face(Tokens.body).foregroundStyle(colour.color).fixedSize(horizontal: false, vertical: true)
      }.padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
      Divider().overlay(Tokens.rule.color)
    }
  }
}
