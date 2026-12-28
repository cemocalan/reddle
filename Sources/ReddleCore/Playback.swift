import AVFoundation
import Observation

/// One clock for one or two videos. The longer clip sets the length, the shorter holds its last frame.
@MainActor @Observable public final class Playback {
  public private(set) var time = 0.0
  public private(set) var duration = 0.0
  public private(set) var playing = false
  /// Stays the same from clip to clip.
  public private(set) var speed = 1.0
  public private(set) var looping = false
  /// The stretch the next note will be about. Playing stays inside it.
  public private(set) var range: ClosedRange<Double>?
  /// Captures with a sound track, left to right, and the one you hear.
  public private(set) var audible: [String] = []
  public private(set) var heard: String?
  /// Frames so close together that hundredths would not tell them apart.
  public private(set) var fine = false
  public static let speeds = [0.25, 0.5, 1, 2]

  @ObservationIgnored public private(set) var players: [String: AVPlayer] = [:]
  @ObservationIgnored private var lengths: [String: Double] = [:]
  @ObservationIgnored private var tracks: [String: AVAssetTrack] = [:]
  @ObservationIgnored private var lead: String?
  @ObservationIgnored private var observer: (AVPlayer, Any)?
  @ObservationIgnored private var seeking = false
  @ObservationIgnored private var wanted: Double?
  @ObservationIgnored private var wantsSound = false
  /// Goes up with every start and stop, so a start that was still seeking knows it is out of date.
  @ObservationIgnored private var turn = 0
  /// Where each video, or pair, was left. Looking at something else and coming back does not start it over.
  @ObservationIgnored private var places: [String: Double] = [:]
  /// What was open last. Who goes from one video to comparing it, or back, looks at a moment and wants to stay there.
  @ObservationIgnored private var last: (ids: Set<String>, time: Double) = ([], 0)
  @ObservationIgnored private var passing = false
  @ObservationIgnored public var onTick: () -> Void = {}

  public init() {}

  /// `passing` is for a look at something on the way, like a fix. Where that is left says nothing about where to go on later.
  public func load(_ captures: [Capture], passing now: Bool = false) {
    let videos = captures.filter { $0.kind == .video }
    defer { if videos.isEmpty { last = ([], 0) } }  // something else came in between
    guard Set(videos.map(\.id)) != Set(players.keys) else { return }
    clear()
    passing = now
    for c in videos {
      let p = AVPlayer(url: URL(fileURLWithPath: c.file))
      p.isMuted = true
      p.actionAtItemEnd = .pause
      p.automaticallyWaitsToMinimizeStalling = false
      players[c.id] = p
      lengths[c.id] = c.duration ?? 0
      Task { [weak self] in
        guard let asset = p.currentItem?.asset else { return }
        let video = try? await asset.loadTracks(withMediaType: .video).first, sound = try? await asset.loadTracks(withMediaType: .audio).first
        guard let self, self.players[c.id] === p else { return }
        if let video, let rate = try? await video.load(.nominalFrameRate), rate > 100, self.players[c.id] === p { self.fine = true }
        if let video, (try? await video.load(.canProvideSampleCursors)) == true, self.players[c.id] === p { self.tracks[c.id] = video }
        if sound != nil {
          self.audible = videos.map(\.id).filter { $0 == c.id || self.audible.contains($0) }
          if self.wantsSound { self.hear(self.audible.last) }
        }
      }
    }
    duration = lengths.values.max() ?? 0
    defer { if let t = last.ids.isDisjoint(with: players.keys) ? places[key] : last.time, t > 0 { seek(t) } }
    lead = videos.max { ($0.duration ?? 0) < ($1.duration ?? 0) }?.id
    guard let first = lead.flatMap({ players[$0] }) else { return }
    let token = first.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
      MainActor.assumeIsolated { self?.tick(t.seconds) }
    }
    observer = (first, token)
  }

  private var key: String { players.keys.sorted().joined(separator: "+") }

  public func clear() {
    if !players.isEmpty, !passing { places[key] = time; last = (Set(players.keys), time) }
    if let (p, token) = observer { p.removeTimeObserver(token) }
    observer = nil
    players.values.forEach { $0.pause() }
    turn += 1
    (players, lengths, tracks, lead, audible, heard) = ([:], [:], [:], nil, [], nil)
    (time, duration, playing, seeking, wanted, range, looping, fine) = (0, 0, false, false, nil, nil, false, false)
  }

  private func tick(_ t: Double) {
    guard playing, !seeking, t.isFinite else { return }
    let end = range?.upperBound ?? duration
    time = min(t, end)
    if time >= end - (range == nil ? 0.02 : 0.004) {
      if looping { return play(from: range?.lowerBound ?? 0) }
      halt()
      if range == nil { time = duration } else { seek(end) }
    } else if players.count > 1, let first = observer?.0 {
      // Pull a drifting follower back into step.
      for (id, p) in players where p !== first && t < (lengths[id] ?? 0) - 0.1 && abs(p.currentTime().seconds - t) > 0.05 * max(1, speed) {
        p.seek(to: CMTime(seconds: t, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero)
        p.rate = Float(speed)
      }
    }
    onTick()
  }

  private func halt() {
    playing = false
    turn += 1
    players.values.forEach { $0.pause() }
  }

  public func toggle() { playing ? pause() : play() }

  public func play() {
    if let r = range, time < r.lowerBound - 0.004 || time >= r.upperBound - 0.02 { return play(from: r.lowerBound) }
    play(from: time >= duration - 0.05 ? 0 : time)
  }

  private func play(from start: Double) {
    guard !players.isEmpty else { return }
    (time, playing, seeking) = (start, true, true)
    turn += 1
    let mine = turn, group = DispatchGroup()
    for (id, p) in players {
      p.currentItem?.forwardPlaybackEndTime = range.map { CMTime(seconds: $0.upperBound, preferredTimescale: 6000) } ?? .invalid
      group.enter()
      p.seek(to: at(start, id), toleranceBefore: .zero, toleranceAfter: .zero) { _ in group.leave() }
    }
    group.notify(queue: .main) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.turn == mine else { return }
        self.seeking = false
        let host = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 1, timescale: 30)
        for (id, p) in self.players where start < (self.lengths[id] ?? 0) - 0.02 { p.setRate(Float(self.speed), time: self.at(start, id), atHostTime: host) }
      }
    }
  }

  public func pause() {
    guard playing else { return }
    halt()
    if !seeking, let p = observer?.0 { time = min(max(0, p.currentTime().seconds), duration) }
    seeking = false
    seek(time)
  }

  private func at(_ t: Double, _ id: String) -> CMTime {
    CMTime(seconds: min(t, max(0, (lengths[id] ?? 0) - 0.01)), preferredTimescale: 6000)
  }

  /// Exact, and only ever chases the latest request.
  public func seek(_ t: Double) {
    if playing { halt(); seeking = false }
    time = min(max(0, t), duration)
    wanted = time
    if !seeking { chase() }
    onTick()
  }

  private func chase() {
    guard let t = wanted else { return }
    wanted = nil
    seeking = true
    let mine = turn, group = DispatchGroup()
    for (id, p) in players {
      p.currentItem?.forwardPlaybackEndTime = .invalid
      group.enter()
      p.seek(to: at(t, id), toleranceBefore: .zero, toleranceAfter: .zero) { _ in group.leave() }
    }
    group.notify(queue: .main) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.turn == mine else { return }
        self.seeking = false
        self.chase()
      }
    }
  }

  /// The start of the frame `by` frames away, also when frames do not last equally long.
  public func frame(_ by: Int, from t: Double) -> Double {
    if let track = lead.flatMap({ tracks[$0] }), let c = track.makeSampleCursor(presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 6000)) {
      _ = c.stepInPresentationOrder(byCount: Int64(by))
      return min(max(0, c.presentationTimeStamp.seconds + 0.0002), duration)  // just inside the frame, so rounding never lands on the one before
    }
    let rate = players.values.compactMap { $0.currentItem?.tracks.first?.currentVideoFrameRate }.max() ?? 30
    return min(max(0, t + Double(by) / Double(rate > 1 ? rate : 30)), duration)
  }
  public func step(_ frames: Int) {
    pause()
    seek(frame(frames, from: time))
  }

  // MARK: speed, loop and sound

  public func set(speed s: Double) {
    speed = s
    if playing { pause(); play() }
  }
  public func set(looping on: Bool) { looping = on }
  public func hear(_ id: String?) {
    wantsSound = id != nil
    heard = id.flatMap { audible.contains($0) ? $0 : nil }
    for (k, p) in players { p.isMuted = k != heard }
  }

  // MARK: range

  /// Never shorter than one frame. Pass nil to let go of it.
  public func select(_ a: Double?, _ b: Double? = nil) {
    guard let a, let b, duration > 0 else {
      if playing, range != nil { pause() }
      range = nil
      return onTick()
    }
    if playing { pause() }
    let lo = min(max(0, min(a, b)), duration), hi = min(max(0, max(a, b)), duration)
    let least = min(duration, max(1 / 240, frame(1, from: lo) - lo, lo - frame(-1, from: lo)))
    range = hi - lo >= least ? lo...hi : lo + least <= duration ? lo...(lo + least) : max(0, duration - least)...duration
    onTick()
  }
  /// A saved stretch, exactly as it was. How long a frame lasts is not known yet when the clip has only just opened.
  public func restore(_ a: Double, _ b: Double) {
    guard duration > 0, a <= b else { return }
    if playing { pause() }
    range = min(a, duration)...min(b, duration)
    onTick()
  }
  /// One second from here, or the last second near the end.
  public func selectHere() {
    let lo = max(0, min(time, duration - 1))
    select(lo, min(duration, lo + 1))
    if let r = range { seek(r.lowerBound) }
  }
  public func setStart() {
    pause()
    if let r = range, time < r.upperBound - 0.004 { select(time, r.upperBound) } else { selectHere() }
  }
  public func setEnd() {
    pause()
    let t = time > 0 ? time : min(1, duration)
    if let r = range, t > r.lowerBound + 0.004 { select(r.lowerBound, t) } else { select(max(0, t - 1), t) }
  }
}
