import ReddleCore
import ReddleLink
import SwiftUI

// MARK: confirmation copy

/// Truthful, concise confirmation text for removing local offline copies.
struct RemoveCopy: Equatable {
  var title: String
  var message: String
  var button: String

  static func version(_ item: Desk.Storage.VersionItem, offline: Bool) -> RemoveCopy {
    let title = item.isExplicit
      ? "Remove download of \(item.versionName)?"
      : "Remove saved captures from \(item.versionName)?"
    let button = item.isExplicit ? "Remove download" : "Remove saved captures"

    var parts: [String] = []
    if item.freedBytes == 0, item.hasSharedFiles {
      parts.append("Shared with other versions, so this won\u{2019}t free any space.")
    } else if item.freedBytes > 0 {
      parts.append("Removes screenshots and videos from this iPhone and frees \(Say.size(item.freedBytes)).")
    } else {
      parts.append("Removes screenshots and videos from this iPhone.")
    }

    if isTransferring(item) { parts.append("Cancels the active download.") }
    if item.isCurrent, offline { parts.append("Reconnect to your Mac to view them again.") }
    if let work = workProtection(unsent: item.unsentCount > 0, drafts: item.hasDrafts) { parts.append(work) }
    return RemoveCopy(title: title, message: parts.joined(separator: " "), button: button)
  }

  static func project(_ group: Desk.Storage.ProjectGroup, offline: Bool) -> RemoveCopy {
    let title = "Remove downloads from \(group.projectName)?"
    var parts: [String] = []
    if group.freedBytes == 0, group.hasSharedFiles {
      parts.append("Shared with other versions, so this won\u{2019}t free any space.")
    } else if group.freedBytes > 0 {
      parts.append("Removes captures from \(Say.count(group.versions.count, "version")) and frees \(Say.size(group.freedBytes)).")
    } else {
      parts.append("Removes captures from \(Say.count(group.versions.count, "version")) on this iPhone.")
    }

    if group.versions.contains(where: isTransferring) { parts.append("Cancels the active download.") }
    if offline, group.versions.contains(where: \.isCurrent) { parts.append("Reconnect to your Mac to view them again.") }
    let hasUnsent = group.versions.contains { $0.unsentCount > 0 }
    let hasDrafts = group.versions.contains(where: \.hasDrafts)
    if let work = workProtection(unsent: hasUnsent, drafts: hasDrafts) { parts.append(work) }
    return RemoveCopy(title: title, message: parts.joined(separator: " "), button: "Remove downloads")
  }

  static func all(_ storage: Desk.Storage, offline: Bool) -> RemoveCopy {
    let title = "Remove all downloads?"
    let allVersions = storage.projects.flatMap(\.versions) + storage.otherMacProjects.flatMap(\.versions)
    var parts: [String] = []
    if storage.allFreedBytes > 0 {
      parts.append("Frees \(Say.size(storage.allFreedBytes)) on this iPhone.")
    } else {
      parts.append("Removes all downloaded captures from this iPhone.")
    }
    if allVersions.contains(where: isTransferring) { parts.append("Cancels the active download.") }
    if offline, allVersions.contains(where: \.isCurrent) { parts.append("Reconnect to your Mac to view them again.") }
    let hasUnsent = allVersions.contains { $0.unsentCount > 0 }
    let hasDrafts = allVersions.contains(where: \.hasDrafts)
    if let work = workProtection(unsent: hasUnsent, drafts: hasDrafts) { parts.append(work) }
    return RemoveCopy(title: title, message: parts.joined(separator: " "), button: "Remove all downloads")
  }

  private static func isTransferring(_ item: Desk.Storage.VersionItem) -> Bool {
    switch item.status {
    case .downloading, .paused: true
    default: false
    }
  }

  private static func workProtection(unsent: Bool, drafts: Bool) -> String? {
    if unsent, drafts { return "Unsent changes and drafts stay on this iPhone." }
    if unsent { return "Unsent changes stay on this iPhone." }
    if drafts { return "Drafts stay on this iPhone." }
    return nil
  }
}

// MARK: download confirmation sheet

/// Confirms downloading the current version from the workspace More menu.
struct DownloadSheet: View {
  let stage: Stage
  @State private var path: [Route] = []
  @State private var needsLarge = false
  @State private var contentHeight: CGFloat = 290
  @State private var returnToken = 0
  @Environment(\.dynamicTypeSize) private var size

  private enum Route: Hashable { case manage }

  var body: some View {
    NavigationStack(path: $path) {
      if let id = stage.review.ws?.version.id {
        DownloadConfirmView(
          stage: stage,
          versionId: id,
          pushed: false,
          refreshToken: returnToken,
          onNeedsLarge: { needsLarge = $0 },
          onContentHeight: { h in if h > 0 { contentHeight = h } },
          onManage: { path.append(.manage) },
          onStarted: { message in
            stage.sheet = nil
            stage.review.say(message)
          }
        )
        .navigationDestination(for: Route.self) { route in
          switch route {
          case .manage:
            DownloadsContent(stage: stage, pushed: true, onPushDownload: nil)
          }
        }
      } else {
        Empty(title: "No version open", text: nil).padding(20)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Tokens.raised.color)
          .toolbar { ToolbarItem(placement: .topBarTrailing) { CloseButton(stage: stage, name: "Download") } }
      }
    }
    .onChange(of: path.isEmpty) { wasEmpty, isEmpty in
      if !wasEmpty, isEmpty { returnToken += 1 }
    }
    .presentationDragIndicator(.visible)
    .presentationDetents(size >= .xxxLarge || needsLarge || !path.isEmpty ? [.large] : [.height(max(240, contentHeight + 60)), .large])
  }
}

/// Reusable download confirmation body (used standalone from More and pushed from Manage downloads).
struct DownloadConfirmView: View {
  let stage: Stage
  let versionId: String
  var pushed: Bool
  var refreshToken = 0
  var onNeedsLarge: (Bool) -> Void = { _ in }
  var onContentHeight: (CGFloat) -> Void = { _ in }
  var onManage: (() -> Void)?
  var onStarted: (String) -> Void

  @State private var workspace: Workspace?
  @State private var estimate: Files.Estimate?
  @State private var checking = true
  @State private var recheck = 0
  @State private var replaceWarning: (otherName: String, ws: Workspace, isUpdate: Bool)?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var size

  private var ws: Workspace? { workspace ?? (stage.review.ws?.version.id == versionId ? stage.review.ws : nil) }
  private var isUpdate: Bool {
    guard let ws else { return false }
    if case .updateAvailable = stage.desk.downloadState(for: ws) { return true }
    return false
  }
  private var needsOwnership: Bool { stage.desk.isReleased(version: versionId) }
  private var offline: Bool { stage.desk.reach != .live }
  private var alreadyComplete: Bool { !checking && estimate?.missingCaptures == 0 && !needsOwnership }
  private var sharedOnlyRestore: Bool { !checking && estimate?.missingCaptures == 0 && needsOwnership }
  private var versionName: String { ws?.version.name ?? "" }
  private var questionTitle: String { isUpdate ? "Update \(versionName)?" : "Download \(versionName)?" }
  private var placeLine: String? {
    guard let ws else { return nil }
    let siblings = stage.desk.library?.first { $0.id == ws.project.id }?.versions.map(\.version) ?? [ws.version]
    let place = ws.version.placeLabel(among: siblings, full: true)
    return [ws.project.name, place].compactMap { $0 }.joined(separator: " \u{00B7} ")
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let placeLine, !placeLine.isEmpty {
          Text(placeLine).face(Tokens.label).foregroundStyle(Tokens.subtle.color)
        }

        summaryWell

        if let shortfall = estimate?.shortfall, !alreadyComplete, !sharedOnlyRestore {
          lowSpaceWarning(shortfall)
        }

        if offline, !alreadyComplete, !sharedOnlyRestore {
          Text("Connect to your Mac to download this version.")
            .face(Tokens.body).foregroundStyle(Tokens.subtle.color)
            .fixedSize(horizontal: false, vertical: true)
        } else if sharedOnlyRestore {
          Text("Keeps shared captures on this iPhone if other versions are removed.")
            .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
            .fixedSize(horizontal: false, vertical: true)
        }

        actionButtons.padding(.top, 6)
      }
      .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
    }
    .scrollBounceBehavior(.basedOnSize)
    .background(Tokens.raised.color)
    .navigationTitle(questionTitle)
    .toolbarTitleDisplayMode(.inline)
    .toolbar {
      if !pushed {
        ToolbarItem(placement: .topBarTrailing) { CloseButton(stage: stage, name: "Download") }
      }
    }
    .task(id: "\(recheck):\(refreshToken)") { await loadEstimate() }
    .onChange(of: stage.desk.reach) { old, now in
      if old != .live, now == .live { recheck += 1 }
    }
    .confirmationDialog(
      replaceWarning.map { "Pause the download of \($0.otherName)?" } ?? "",
      isPresented: Binding { replaceWarning != nil } set: { if !$0 { replaceWarning = nil } },
      titleVisibility: .visible,
      presenting: replaceWarning
    ) { pending in
      Button("Pause and download") {
        replaceWarning = nil
        beginDownload(pending.ws, isUpdate: pending.isUpdate)
      }
      Button("Cancel", role: .cancel) { replaceWarning = nil }
    } message: { _ in
      Text("Your saved captures will stay on this iPhone.")
    }
  }

  private var summaryWell: some View {
    let hasRetry = !checking && estimate != nil && estimate!.missingCaptures > 0 && estimate!.bytes == nil && !offline
    return VStack(alignment: .leading, spacing: 4) {
      if checking {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text("Checking download size\u{2026}").face(Tokens.body).foregroundStyle(Tokens.subtle.color)
        }
        .frame(minHeight: 74, alignment: .center)
      } else if let e = estimate {
        if e.missingCaptures == 0, !needsOwnership {
          Label("This version is already on this iPhone.", systemImage: "checkmark.circle")
            .face(Tokens.title).foregroundStyle(Tokens.ink.color)
        } else if e.missingCaptures == 0, needsOwnership {
          Text("0 KB more needed")
            .face(Tokens.heading).foregroundStyle(Tokens.ink.color)
          Text("All captures are already on this iPhone, shared with another version.")
            .face(Tokens.label).foregroundStyle(Tokens.ink.color)
          Text(e.availableBytes.map { "\(Say.size($0)) available on this iPhone" } ?? "Available space unknown")
            .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
            .padding(.top, 2)
        } else {
          if let bytes = e.bytes {
            let more = isUpdate || e.completeCaptures > 0
            let prefix = e.estimated ? "About " : ""
            Text("\(prefix)\(Say.size(bytes)) \(more ? "more needed" : "needed")")
              .face(Tokens.heading).foregroundStyle(Tokens.ink.color)
          } else {
            HStack(spacing: 12) {
              Text("Download size unavailable").face(Tokens.title).foregroundStyle(Tokens.ink.color)
              if !offline {
                Button("Try again") { estimate = nil; recheck += 1 }.buttonStyle(.quiet)
              }
            }
          }

          Text(breakdownText(e)).face(Tokens.label).foregroundStyle(Tokens.ink.color)

          if e.completeCaptures == 0, e.hasLocalPreviews {
            Text("Some previews are already on this iPhone.").face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
          }

          Text(e.availableBytes.map { "\(Say.size($0)) available on this iPhone" } ?? "Available space unknown")
            .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
            .padding(.top, 2)
        }
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Tokens.inset.color, in: .rect(cornerRadius: 16, style: .continuous))
    .accessibilityElement(children: hasRetry ? .contain : .combine)
  }

  private func lowSpaceWarning(_ shortfall: Int64) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 16)).accessibilityHidden(true)
        Text("Make room on this iPhone to finish the download.").fixedSize(horizontal: false, vertical: true)
      }.face(Tokens.body).foregroundStyle(Tokens.accent.color)
      Text("Free up at least \(Say.size(shortfall)) more.").face(Tokens.label).foregroundStyle(Tokens.subtle.color)
      if let onManage {
        Button { onManage() } label: { Label("Manage downloads", systemImage: "internaldrive") }
          .buttonStyle(.quiet)
          .padding(.top, 4)
      }
    }
  }

  private var actionButtons: some View {
    VStack(spacing: 10) {
      if alreadyComplete {
        Button("Done") { close() }.buttonStyle(.main)
      } else if sharedOnlyRestore {
        Button("Keep for offline") { confirmStart() }.buttonStyle(.main).disabled(ws == nil)
        Button("Cancel") { close() }.buttonStyle(SecondButton())
      } else {
        let disabled = checking || offline || ws == nil || estimate?.shortfall != nil
        Button(isUpdate ? "Update download" : "Download") { confirmStart() }
          .buttonStyle(.main).disabled(disabled)
        Button("Cancel") { close() }.buttonStyle(SecondButton())
      }
    }
  }

  private func breakdownText(_ e: Files.Estimate) -> String {
    if isUpdate {
      return captureAndVideo(captures: e.missingCaptures, videos: e.missingVideos, word: "new capture")
    }
    if e.completeCaptures > 0 {
      let base = "\(e.missingCaptures) of \(e.totalCaptures) captures left"
      return e.missingVideos > 0 ? "\(base) \u{00B7} \(Say.count(e.missingVideos, "video"))" : base
    }
    return captureAndVideo(captures: e.missingCaptures, videos: e.missingVideos, word: "capture")
  }

  private func captureAndVideo(captures: Int, videos: Int, word: String) -> String {
    if videos > 0, videos == captures { return word == "new capture" ? Say.count(videos, "new video") : Say.count(videos, "video") }
    let base = Say.count(captures, word)
    return videos > 0 ? "\(base) \u{00B7} \(Say.count(videos, "video"))" : base
  }

  private func loadEstimate() async {
    if estimate == nil { checking = true }
    let loaded = await stage.desk.workspace(for: versionId, refresh: stage.desk.reach == .live)
    guard !Task.isCancelled else { return }
    workspace = loaded
    if let loaded {
      let est = await stage.desk.files.estimate(loaded)
      guard !Task.isCancelled else { return }
      estimate = est
      onNeedsLarge(est.shortfall != nil)
    } else {
      estimate = nil
      onNeedsLarge(false)
    }
    checking = false
  }

  private func confirmStart() {
    guard let ws else { return }
    if sharedOnlyRestore {
      _ = stage.startDownload(ws)
      onStarted("Saved for offline")
      return
    }
    // Recheck available space immediately before starting.
    if let bytes = estimate?.bytes, let avail = stage.desk.files.availableSpace(), bytes > avail {
      estimate?.availableBytes = avail
      onNeedsLarge(true)
      return
    }
    if let p = stage.desk.files.progress, !p.finished, !p.paused, p.versionId != ws.version.id {
      let other = versionDisplayName(p.versionId)
      replaceWarning = (other, ws, isUpdate)
      return
    }
    beginDownload(ws, isUpdate: isUpdate)
  }

  private func beginDownload(_ ws: Workspace, isUpdate: Bool) {
    let n = stage.startDownload(ws)
    let word = isUpdate ? "new capture" : "capture"
    onStarted(n > 0 ? "Downloading \(Say.count(n, word))" : "Download complete")
  }

  private func versionDisplayName(_ id: String) -> String {
    for p in stage.desk.library ?? [] {
      if let v = p.versions.first(where: { $0.id == id }) { return "\(p.project.name) \(v.version.name)" }
    }
    return "another version"
  }

  private func close() {
    if pushed { dismiss() } else { stage.sheet = nil }
  }
}

// MARK: manage downloads sheet

struct DownloadsSheet: View {
  let stage: Stage
  @State private var path: [String] = []

  var body: some View {
    NavigationStack(path: $path) {
      DownloadsContent(stage: stage, pushed: false, onPushDownload: { path.append($0) })
        .navigationDestination(for: String.self) { versionId in
          DownloadConfirmView(
            stage: stage,
            versionId: versionId,
            pushed: true,
            onManage: nil,
            onStarted: { message in
              path.removeAll()
              UIAccessibility.post(notification: .announcement, argument: message)
            }
          )
        }
    }
    .presentationDragIndicator(.visible)
    .presentationDetents([.large])
  }
}

/// Manages local offline downloads across projects, versions, and Macs.
struct DownloadsContent: View {
  let stage: Stage
  var pushed: Bool
  var onPushDownload: ((String) -> Void)?

  private enum RemoveTarget: Identifiable {
    case version(Desk.Storage.VersionItem)
    case project(Desk.Storage.ProjectGroup)
    case all(Desk.Storage)
    var id: String {
      switch self {
      case .version(let v): "v:\(v.id)"
      case .project(let p): "p:\(p.id)"
      case .all: "all"
      }
    }
  }

  @State private var storage: Desk.Storage?
  @State private var find = ""
  @State private var confirm: RemoveTarget?
  @State private var banner: (text: String, failed: Bool)?
  @State private var bannerTask: Task<Void, Never>?
  @State private var reloadTask: Task<Void, Never>?
  @State private var lastFailed: RemoveTarget?
  @State private var removing = false
  @State private var refreshedRemote = false
  @Environment(\.dynamicTypeSize) private var size

  private var filtering: Bool { !find.trimmingCharacters(in: .whitespaces).isEmpty }
  private var transfers: [Files.Progress] { stage.desk.files.activeTransfers }

  var body: some View {
    Group {
      if let s = storage, s.totalBytes == 0, s.projects.isEmpty, s.otherMacProjects.isEmpty, transfers.isEmpty {
        emptyState
      } else {
        listView
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let banner {
        VStack(spacing: 0) {
          bannerRow(banner)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Tokens.raised.color)
          Divider().overlay(Tokens.rule.color)
        }
        .transition(.opacity)
      }
    }
    .background(Tokens.desk.color)
    .navigationTitle("Manage downloads")
    .toolbarTitleDisplayMode(.inline)
    .toolbar {
      if !pushed {
        ToolbarItem(placement: .topBarTrailing) { CloseButton(stage: stage, name: "Manage downloads") }
      }
    }
    .task {
      await reload()
      if !refreshedRemote, stage.desk.reach == .live {
        refreshedRemote = true
        await stage.desk.refreshStoredVersions()
        await reload()
      }
    }
    .onChange(of: stage.desk.files.arrivals) { _, _ in scheduleReload(immediate: false) }
    .onChange(of: stage.desk.downloadRevision) { _, _ in scheduleReload(immediate: true) }
    .onChange(of: stage.desk.files.progress) { old, now in
      if let old, !old.finished, now?.finished == true {
        showBanner("Download complete", failed: false)
      }
      scheduleReload(immediate: false)
    }
    .onChange(of: stage.desk.files.paused) { _, _ in scheduleReload(immediate: true) }
    .onDisappear {
      reloadTask?.cancel()
      bannerTask?.cancel()
    }
    .confirmationDialog(
      confirm.map(copy(for:))?.title ?? "",
      isPresented: Binding { confirm != nil } set: { if !$0 { confirm = nil } },
      titleVisibility: .visible,
      presenting: confirm
    ) { target in
      Button(copy(for: target).button, role: .destructive) {
        confirm = nil
        Task { await execute(target) }
      }
      Button("Cancel", role: .cancel) { confirm = nil }
    } message: { target in
      Text(copy(for: target).message)
    }
  }

  private var emptyState: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      Empty(title: "No downloads yet", text: "Open a version and choose Download this version in More.")
        .padding(.horizontal, 24)
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var listView: some View {
    let base = List {
      Section {
        summaryWell
          .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
          .listRowBackground(Tokens.raised.color)
      }

      if !transfers.isEmpty {
        Section {
          ForEach(transfers, id: \.versionId) { p in
            activeTransferRow(p)
              .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
              .listRowBackground(Tokens.raised.color)
              .listRowSeparatorTint(Tokens.rule.color)
          }
        } header: {
          Text(transfers.contains(where: { !$0.paused }) ? "Downloading" : "Paused")
            .face(Tokens.label).fontWeight(.semibold).foregroundStyle(Tokens.subtle.color)
            .textCase(nil)
        }
      }

      if let s = storage {
        let currentHits = filtered(s.projects)
        let otherHits = filtered(s.otherMacProjects)

        ForEach(currentHits) { group in
          projectSection(group)
        }

        if !otherHits.isEmpty {
          let macNames = Array(NSOrderedSet(array: otherHits.map(\.macName))) as? [String] ?? []
          ForEach(macNames, id: \.self) { macName in
            let groups = otherHits.filter { $0.macName == macName }
            ForEach(groups) { group in
              projectSection(group, macHeading: macName)
            }
          }
        }

        if !filtering, s.otherBytes > 0 {
          Section {
            HStack(spacing: 8) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Other cached files").face(Tokens.title).foregroundStyle(Tokens.ink.color)
                Text("Temporary or unlinked captures on this iPhone.").face(Tokens.label).foregroundStyle(Tokens.subtle.color)
              }
              Spacer(minLength: 8)
              Text(Say.size(s.otherBytes)).face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(Tokens.raised.color)
            .listRowSeparatorTint(Tokens.rule.color)
            .accessibilityElement(children: .combine)
          }
        }

        if filtering, currentHits.isEmpty, otherHits.isEmpty {
          Section {
            Text("No matching versions")
              .face(Tokens.body).foregroundStyle(Tokens.subtle.color)
              .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
              .listRowBackground(Tokens.raised.color)
          }
        }

        if !filtering, s.totalBytes > 0 || !s.projects.isEmpty || !s.otherMacProjects.isEmpty {
          Section {
            Button(role: .destructive) { confirm = .all(s) } label: {
              HStack(spacing: 8) {
                Image(systemName: "trash").font(.system(size: 15, weight: .medium))
                Text("Remove all downloads").face(Tokens.control)
              }
              .foregroundStyle(Tokens.accent.color)
              .frame(maxWidth: .infinity, minHeight: 48, alignment: .center)
              .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(removing)
            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
            .listRowBackground(Tokens.raised.color)
          } footer: {
            if s.hasBrowsedCaptures {
              Text("Captures you view are also saved here.")
                .face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
            }
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .listSectionSpacing(16)
    .contentMargins(.top, 8, for: .scrollContent)
    .scrollContentBackground(.hidden)

    if (storage?.totalVersionCount ?? 0) > 8 || filtering {
      base.searchable(text: $find, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a project or version")
    } else {
      base
    }
  }

  private var summaryWell: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let s = storage {
        Text("Downloads use \(Say.size(s.totalBytes))")
          .face(Tokens.heading).foregroundStyle(Tokens.ink.color)
        Text(s.availableBytes.map { "\(Say.size($0)) available on this iPhone" } ?? "Available space unknown")
          .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
      } else {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text("Calculating\u{2026}").face(Tokens.body).foregroundStyle(Tokens.subtle.color)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Downloads on this iPhone")
    .accessibilityValue(storage.map { s in
      [Say.size(s.totalBytes), s.availableBytes.map { "\(Say.size($0)) available" }].compactMap { $0 }.joined(separator: ", ")
    } ?? "Calculating")
  }

  private func bannerRow(_ banner: (text: String, failed: Bool)) -> some View {
    HStack(spacing: 12) {
      Text(banner.text)
        .face(Tokens.label)
        .foregroundStyle(banner.failed ? Tokens.accent.color : Tokens.ink.color)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if banner.failed, let retry = lastFailed {
        Button("Try again") { Task { await execute(retry) } }.buttonStyle(.quiet)
      }
    }
  }

  private func activeTransferRow(_ p: Files.Progress) -> some View {
    let item = storage?.projects.flatMap(\.versions).first { $0.versionId == p.versionId }
    let title = item.map { "\($0.projectName) \($0.versionName)" } ?? versionLabel(p.versionId)
    let savedSize = item.map { Say.size($0.bytes) }
    let fraction = p.total > 0 ? min(1, max(0, CGFloat(p.done) / CGFloat(p.total))) : 0

    return VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        if size >= .xxxLarge {
          Text(title).face(Tokens.control).foregroundStyle(Tokens.ink.color)
          if let savedSize { Text(savedSize).face(Tokens.counter).foregroundStyle(Tokens.subtle.color) }
        } else {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).face(Tokens.control).foregroundStyle(Tokens.ink.color).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let savedSize { Text(savedSize).face(Tokens.counter).foregroundStyle(Tokens.subtle.color) }
          }
        }
        Text("\(p.done) of \(p.total) downloaded").face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
        GeometryReader { g in
          ZStack(alignment: .leading) {
            Capsule().fill(Tokens.line.color)
            Capsule().fill(Tokens.ink.color).frame(width: g.size.width * fraction)
          }
        }
        .frame(height: 4)
        .padding(.top, 2)
        .accessibilityHidden(true)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("\(p.paused ? "Paused" : "Downloading") \(title)")
      .accessibilityValue("\(p.done) of \(p.total) captures downloaded")

      if let problem = p.problem {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "exclamationmark.triangle").font(.system(size: 14)).accessibilityHidden(true)
          Text(problem).fixedSize(horizontal: false, vertical: true)
        }.face(Tokens.label).foregroundStyle(Tokens.accent.color)
      }

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { transferControls(p) }
        VStack(alignment: .leading, spacing: 4) { transferControls(p) }
      }
    }
  }

  @ViewBuilder
  private func transferControls(_ p: Files.Progress) -> some View {
    if p.paused {
      Button {
        Task {
          if let ws = await stage.desk.workspace(for: p.versionId, refresh: false) {
            _ = stage.startDownload(ws)
            showBanner("Download resumed", failed: false)
          }
        }
      } label: { Label("Resume download", systemImage: "arrow.down.circle") }
        .buttonStyle(.quiet)
        .disabled(stage.desk.reach != .live)
    } else {
      Button {
        stage.desk.files.pause()
        showBanner("Download paused", failed: false)
      } label: { Label("Pause download", systemImage: "pause.circle") }
        .buttonStyle(.quiet)
    }
    Button {
      stage.desk.files.cancelDownload(versionId: p.versionId)
      showBanner("Download cancelled", failed: false)
    } label: { Label("Cancel download", systemImage: "xmark.circle") }
      .buttonStyle(.quiet)
  }

  private func projectSection(_ group: Desk.Storage.ProjectGroup, macHeading: String? = nil) -> some View {
    Section {
      ForEach(group.versions) { item in
        versionRow(item)
      }
    } header: {
      projectHeader(group, macHeading: macHeading)
    }
  }

  private func projectHeader(_ group: Desk.Storage.ProjectGroup, macHeading: String?) -> some View {
    let showRemove = group.versions.count > 1 && !filtering
    let headingTitle = macHeading.map { "\(group.projectName) \u{00B7} \($0)" } ?? group.projectName

    return Group {
      if size >= .xxxLarge {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(headingTitle).face(Tokens.label).fontWeight(.semibold).foregroundStyle(Tokens.subtle.color)
            if group.versions.count > 1 {
              Text("\u{00B7}").face(Tokens.label).foregroundStyle(Tokens.muted.color)
              Text(Say.size(group.bytes)).face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
            }
          }
          if showRemove {
            Button("Remove", role: .destructive) { confirm = .project(group) }
              .face(Tokens.label).fontWeight(.medium)
              .foregroundStyle(Tokens.accent.color)
              .buttonStyle(.plain)
              .frame(minHeight: 36, alignment: .leading)
              .contentShape(.rect)
              .accessibilityLabel("Remove downloads from \(group.projectName)")
          }
        }
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(headingTitle).face(Tokens.label).fontWeight(.semibold).foregroundStyle(Tokens.subtle.color)
            .lineLimit(1).truncationMode(.middle)
          if group.versions.count > 1 {
            Text("\u{00B7}").face(Tokens.label).foregroundStyle(Tokens.muted.color)
            Text(Say.size(group.bytes)).face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
          }
          Spacer(minLength: 8)
          if showRemove {
            Button("Remove", role: .destructive) { confirm = .project(group) }
              .face(Tokens.label).fontWeight(.medium)
              .foregroundStyle(Tokens.accent.color)
              .buttonStyle(.plain)
              .padding(.vertical, 4)
              .contentShape(.rect)
              .accessibilityLabel("Remove downloads from \(group.projectName)")
          }
        }
      }
    }
    .textCase(nil)
    .accessibilityElement(children: .contain)
  }

  private func versionRow(_ item: Desk.Storage.VersionItem) -> some View {
    let sizeText = Say.size(item.bytes)
    let isLarge = size >= .xxxLarge

    return HStack(alignment: .center, spacing: 4) {
      Button {
        guard item.isCurrentMac else { return }
        stage.sheet = nil
        stage.openVersion(item.versionId)
      } label: {
        HStack(alignment: .center, spacing: 8) {
          VStack(alignment: .leading, spacing: 4) {
            if isLarge {
              Text(item.versionName).face(Tokens.title).foregroundStyle(Tokens.ink.color)
              if let place = item.place {
                Text(place).face(Tokens.label).foregroundStyle(Tokens.subtle.color)
              }
              if item.isCurrent { openBadge }
              Text(sizeText).face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
            } else {
              HStack(alignment: .center, spacing: 6) {
                Text(item.versionName).face(Tokens.title).foregroundStyle(Tokens.ink.color)
                if let place = item.place {
                  Text("\u{00B7}").face(Tokens.label).foregroundStyle(Tokens.muted.color)
                  Text(place).face(Tokens.label).foregroundStyle(Tokens.subtle.color).lineLimit(1).truncationMode(.middle)
                }
                if item.isCurrent { openBadge }
              }
            }

            statusLine(item.status)

            if item.unsentCount > 0 || item.hasDrafts {
              HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 13)).accessibilityHidden(true)
                Text(item.unsentCount > 0 ? "\(Say.count(item.unsentCount, "change")) waiting" : "Unsent draft")
              }.face(Tokens.label).foregroundStyle(Tokens.pending.color)
            }

            if !item.isCurrentMac {
              Text("Connect to \(item.macName) to open or update this version.")
                .face(Tokens.caption).foregroundStyle(Tokens.subtle.color)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer(minLength: 4)
          if !isLarge {
            Text(sizeText).face(Tokens.counter).foregroundStyle(Tokens.subtle.color)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(!item.isCurrentMac)
      .accessibilityElement(children: .combine)
      .accessibilityLabel([item.projectName, item.versionName, item.place].compactMap { $0 }.joined(separator: ", "))
      .accessibilityValue(accessibilitySummary(item))
      .accessibilityAddTraits(item.isCurrent ? [.isButton, .isSelected] : (item.isCurrentMac ? .isButton : []))
      .accessibilityActions { rowActions(item) }

      Menu {
        rowActions(item)
      } label: {
        Label("Actions for \(item.projectName) \(item.versionName)", systemImage: "ellipsis")
          .labelStyle(.iconOnly)
          .font(.system(size: 16))
          .foregroundStyle(Tokens.subtle.color)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .menuLook()
      .disabled(removing)
    }
    .padding(.vertical, 8)
    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
    .listRowBackground(Tokens.raised.color)
    .listRowSeparatorTint(Tokens.rule.color)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button("Remove", role: .destructive) { confirm = .version(item) }
    }
  }

  private var openBadge: some View {
    Text("Open")
      .face(Tokens.caption)
      .foregroundStyle(Tokens.ink.color)
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(Tokens.inset.color, in: .capsule)
      .accessibilityLabel("Open now")
  }

  @ViewBuilder
  private func statusLine(_ status: Desk.Storage.Status) -> some View {
    switch status {
    case .downloaded(let count):
      HStack(spacing: 5) {
        Image(systemName: "checkmark.circle").font(.system(size: 13)).accessibilityHidden(true)
        Text("Downloaded \u{00B7} \(Say.count(count, "capture"))")
      }.face(Tokens.label).foregroundStyle(Tokens.subtle.color)
    case .partial(let saved, let total):
      Text("\(saved) of \(total) captures saved")
        .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
    case .previewsOnly:
      Text("Previews only")
        .face(Tokens.label).foregroundStyle(Tokens.subtle.color)
    case .downloading(let done, let total):
      HStack(spacing: 5) {
        Image(systemName: "arrow.down.circle").font(.system(size: 13)).accessibilityHidden(true)
        Text("Downloading \u{00B7} \(done) of \(total)")
      }.face(Tokens.label).foregroundStyle(Tokens.ink.color)
    case .paused(let done, let total, _):
      HStack(spacing: 5) {
        Image(systemName: "pause.circle").font(.system(size: 13)).accessibilityHidden(true)
        Text("Paused \u{00B7} \(done) of \(total)")
      }.face(Tokens.label).foregroundStyle(Tokens.subtle.color)
    case .updateAvailable(let newCaptures, _, _):
      HStack(spacing: 5) {
        Image(systemName: "arrow.down.circle").font(.system(size: 13)).accessibilityHidden(true)
        Text(Say.count(newCaptures, "new capture"))
      }.face(Tokens.label).foregroundStyle(Tokens.ink.color)
    }
  }

  @ViewBuilder
  private func rowActions(_ item: Desk.Storage.VersionItem) -> some View {
    if item.isCurrentMac {
      Button("Open", systemImage: "arrow.up.forward.app") {
        stage.sheet = nil
        stage.openVersion(item.versionId)
      }
      switch item.status {
      case .downloading:
        Button("Pause download", systemImage: "pause.circle") {
          stage.desk.files.pause()
          showBanner("Download paused", failed: false)
        }
        Button("Cancel download", systemImage: "xmark.circle") {
          stage.desk.files.cancelDownload(versionId: item.versionId)
          showBanner("Download cancelled", failed: false)
        }
      case .paused:
        Button("Resume download", systemImage: "arrow.down.circle") {
          Task {
            if let ws = await stage.desk.workspace(for: item.versionId, refresh: false) {
              _ = stage.startDownload(ws)
              showBanner("Download resumed", failed: false)
            }
          }
        }.disabled(stage.desk.reach != .live)
        Button("Cancel download", systemImage: "xmark.circle") {
          stage.desk.files.cancelDownload(versionId: item.versionId)
          showBanner("Download cancelled", failed: false)
        }
      case .updateAvailable:
        if let onPushDownload {
          Button("Update download", systemImage: "arrow.down.circle") { onPushDownload(item.versionId) }
            .disabled(stage.desk.reach != .live)
        }
      case .partial, .previewsOnly:
        if let onPushDownload {
          Button("Download remaining captures", systemImage: "arrow.down.circle") { onPushDownload(item.versionId) }
            .disabled(stage.desk.reach != .live)
        }
      case .downloaded:
        EmptyView()
      }
      Divider()
    }
    Button(
      item.isExplicit ? "Remove download\u{2026}" : "Remove saved captures\u{2026}",
      systemImage: "trash",
      role: .destructive
    ) { confirm = .version(item) }
  }

  private func accessibilitySummary(_ item: Desk.Storage.VersionItem) -> String {
    let statusText: String = switch item.status {
    case .downloaded(let c): "Downloaded, \(Say.count(c, "capture"))"
    case .partial(let s, let t): "\(s) of \(t) captures saved"
    case .previewsOnly: "Previews only"
    case .downloading(let d, let t): "Downloading, \(d) of \(t)"
    case .paused(let d, let t, _): "Paused, \(d) of \(t)"
    case .updateAvailable(let n, _, _): "\(Say.count(n, "new capture")) available"
    }
    return [
      statusText,
      Say.size(item.bytes),
      item.isCurrent ? "open now" : nil,
      item.unsentCount > 0 ? "\(Say.count(item.unsentCount, "change")) waiting" : (item.hasDrafts ? "unsent draft" : nil),
      item.isCurrentMac ? nil : "on \(item.macName)"
    ].compactMap { $0 }.joined(separator: ", ")
  }

  private func filtered(_ groups: [Desk.Storage.ProjectGroup]) -> [Desk.Storage.ProjectGroup] {
    let q = find.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return groups }
    return groups.compactMap { g in
      let versions = g.versions.filter { v in
        [g.projectName, v.versionName, v.place ?? "", g.macName].contains {
          $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
      }
      if versions.isEmpty { return nil }
      var copy = g
      copy.versions = versions
      return copy
    }
  }

  private func copy(for target: RemoveTarget) -> RemoveCopy {
    let offline = stage.desk.isAway
    switch target {
    case .version(let item): return RemoveCopy.version(item, offline: offline)
    case .project(let group): return RemoveCopy.project(group, offline: offline)
    case .all(let s): return RemoveCopy.all(s, offline: offline)
    }
  }

  private func execute(_ target: RemoveTarget) async {
    removing = true
    defer { removing = false }
    let res: Desk.RemovalResult
    let successText: String
    switch target {
    case .version(let item):
      res = await stage.removeDownload(item)
      let label = item.isExplicit ? "Download removed" : "Saved captures removed"
      successText = res.freedBytes > 0 ? "\(label) \u{00B7} \(Say.size(res.freedBytes)) freed" : label
    case .project(let group):
      res = await stage.removeProjectDownloads(group)
      let label = "Downloads removed from \(group.projectName)"
      successText = res.freedBytes > 0 ? "\(label) \u{00B7} \(Say.size(res.freedBytes)) freed" : label
    case .all:
      res = await stage.removeAllDownloads()
      successText = res.freedBytes > 0 ? "All downloads removed \u{00B7} \(Say.size(res.freedBytes)) freed" : "All downloads removed"
    }
    await reload()
    if res.failedFiles > 0 {
      lastFailed = target
      showBanner("Some files couldn\u{2019}t be removed.", failed: true)
    } else {
      lastFailed = nil
      showBanner(successText, failed: false)
    }
  }

  private func showBanner(_ text: String, failed: Bool) {
    bannerTask?.cancel()
    withAnimation(Tokens.fast.animation) { banner = (text, failed) }
    UIAccessibility.post(notification: .announcement, argument: text)
    if !failed {
      bannerTask = Task {
        try? await Task.sleep(for: .seconds(4))
        if !Task.isCancelled { withAnimation(Tokens.fast.animation) { banner = nil } }
      }
    }
  }

  private func scheduleReload(immediate: Bool) {
    reloadTask?.cancel()
    reloadTask = Task {
      if !immediate { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled else { return }
      await reload()
    }
  }

  private func reload() async {
    storage = await stage.desk.storage(draftVersionIds: stage.draftVersionIds(), draftNoteIds: stage.draftNoteIds())
  }

  private func versionLabel(_ id: String) -> String {
    for p in stage.desk.library ?? [] {
      if let v = p.versions.first(where: { $0.id == id }) { return "\(p.project.name) \(v.version.name)" }
    }
    return id
  }
}
