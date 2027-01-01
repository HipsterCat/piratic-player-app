//
//  DownloadsActivityView.swift
//  Piratic
//
//  The Mac's view of downloads in flight, as the Apple TV app on the Mac has it
//  (Sasha, 2026-11-16): Window › Activity (⌥⌘L) — a «Downloads» list with a ring and a
//  pause button per row, Simultaneous Downloads and Pause Downloads at the foot — and the
//  download button at the top of the sidebar, which shows the same list in a popover.
//  macOS has no Dynamic Island or ongoing notification for this; these are its places.
//

#if os(macOS)
import SwiftUI
import PiraticUI

enum ActivityWindow {
  static let id = "activity"
}

/// Window › Activity.
struct DownloadsActivityView: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    VStack(spacing: 0) {
      if center.activities.isEmpty {
        Text("There’s no activity to display")
          .font(.title3)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        // No page of its own to open it on: a window, as «Open in New Window».
        DownloadsActivityList(center: center, openTitle: { id in
          TitleWindow.open(TitleWindowRequest(itemID: id, knownItem: nil))
        })
      }
      Divider()
      DownloadsActivityFooter(center: center)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
    .frame(minWidth: 360, minHeight: 300)
  }
}

/// The «Downloads» section of rows — the window's body and the sidebar popover's.
/// Rows go as a Mac list's do (Sasha 2026-12-10, «кнопку убрать все и или свайп… выбор
/// по шифту»): a trackpad swipe, or ⇧/⌘-click to select and Delete or the context menu;
/// «Отменить все» in the header, as Safari's Downloads has Clear at its top.
/// By title (Sasha, 2027-01-01): a series' name over its episodes, and every name opens its page.
struct DownloadsActivityList: View {
  @ObservedObject var center: DownloadsCenter
  /// The popover's header opens the Downloads page; nil in the Activity window.
  var openPage: (() -> Void)?
  let openTitle: (Int) -> Void
  /// The titles as listed so far: a download that starts or pauses moves nothing.
  @State private var order: [Int] = []
  @State private var selection = Set<String>()
  @State private var confirmsCancelAll = false

  init(center: DownloadsCenter, openPage: (() -> Void)? = nil, openTitle: @escaping (Int) -> Void) {
    self.center = center
    self.openPage = openPage
    self.openTitle = openTitle
  }

  var body: some View {
    let groups = DownloadsLibrary.activityGroups(center.activities, keeping: order)
    List(selection: $selection) {
      Section {
        ForEach(groups) { group in
          // The header draws a line of its own: the first row's made it double.
          let leads = group.id == groups.first?.id
          if group.hasHeading {
            heading(group)
              .listRowSeparator(leads ? .hidden : .automatic, edges: .top)
          }
          ForEach(group.activities) { activity in
            row(activity, place: group.hasHeading ? .underSeries(showsSeason: group.soleSeason == nil) : .alone)
              .listRowSeparator(leads && !group.hasHeading && activity.id == group.activities.first?.id ? .hidden : .automatic,
                                edges: .top)
          }
        }
      } header: {
        header
      } footer: {
        DownloadsHeldBackNote(center: center)
      }
      .listSectionSeparator(.hidden, edges: .top)
    }
    .listStyle(.inset)
    .contextMenu(forSelectionType: String.self) { ids in
      let picked = center.activities.filter { ids.contains($0.id) }
      if picked.count == 1, let activity = picked.first {
        DownloadActivityMenuItems(activity: activity, center: center) { openTitle(activity.meta.id) }
      } else if !picked.isEmpty {
        Button(role: .destructive) { cancel(picked) } label: {
          Label("Downloads_CancelSelected".localized, systemImage: "xmark")
        }
        .systemDestructiveTint()
      }
    }
    .onDeleteCommand {
      cancel(center.activities.filter { selection.contains($0.id) })
    }
    .onChange(of: groups.map(\.id), initial: true) { _, ids in order = ids }
    .onChange(of: center.activities.map(\.id)) { _, ids in
      let live = Set(ids)
      if !selection.isSubset(of: live) { selection.formIntersection(live) }
    }
    .confirmationDialog("Downloads_CancelAllTitle".localized,
                        isPresented: $confirmsCancelAll, titleVisibility: .visible) {
      Button("Downloads_CancelAll".localized, role: .destructive) { cancel(center.activities) }
      Button("Cancel".localized, role: .cancel) {}
    } message: {
      Text("Downloads_CancelAllMessage".localized)
    }
  }

  private func row(_ activity: DownloadActivity, place: DownloadActivityRow.Place) -> some View {
    DownloadActivityRow(activity: activity, center: center, place: place) { openTitle(activity.meta.id) }
      .tag(activity.id)
      .swipeActions(edge: .trailing, allowsFullSwipe: true) {
        Button(role: .destructive) { center.cancel(activity) } label: {
          Label("Cancel Download", systemImage: "xmark")
        }
      }
  }

  /// A series' name over its episodes, with the season when they are all from one.
  private func heading(_ group: DownloadActivityGroup) -> some View {
    HStack(spacing: 8) {
      DownloadTitleLink(title: group.title, isSeries: true) { openTitle(group.id) }
        .fontWeight(.semibold)
      Spacer(minLength: 0)
      if let season = group.soleSeason {
        Text(verbatim: SeasonsRailView.seasonName(nil, number: season))
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
    .selectionDisabled()
    .listRowSeparator(.hidden, edges: .bottom)
  }

  private var header: some View {
    HStack {
      if let openPage {
        Button(action: openPage) {
          let chevron = Text(Image(systemName: "chevron.forward")).font(.caption.weight(.semibold))
          Text("\(Text("Downloads"))\u{00A0}\(chevron)")
            .contentShape(Rectangle())
            .accessibilityLabel(Text("Downloads"))
        }
        .buttonStyle(.plain)
        .help(Text("Downloads_OpenPage".localized))
      } else {
        Text("Downloads")
      }
      Spacer()
      if !center.activities.isEmpty {
        Button("Downloads_CancelAll".localized) { confirmsCancelAll = true }
          .buttonStyle(.borderless)
      }
    }
  }

  private func cancel(_ activities: [DownloadActivity]) {
    for activity in activities { center.cancel(activity) }
    selection.subtract(activities.map(\.id))
  }
}

/// Simultaneous Downloads and Pause / Resume Downloads, as the TV app's window ends.
struct DownloadsActivityFooter: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    HStack {
      // One word: the long label wrapped onto two lines in the popover (Sasha 2026-12-10).
      Toggle("Downloads_Simultaneous".localized, isOn: $center.simultaneous)
        .toggleStyle(.checkbox)
      Spacer()
      if center.isAnyActive || !center.hasActivity {
        Button("Pause Downloads") { center.pauseAll() }
          .disabled(!center.isAnyActive)
      } else {
        Button("Resume Downloads") { center.resumeAll() }
      }
    }
  }
}

/// The sidebar's toolbar item: the button while anything is downloading, nothing else.
struct MacSidebarDownloadsItem: View {
  @ObservedObject var center: DownloadsCenter
  /// Shows the Downloads page (the sidebar's «Загружено»).
  var openPage: () -> Void
  /// Shows a title's page, over the place on screen.
  var openTitle: (Int) -> Void

  var body: some View {
    if center.hasActivity {
      SidebarDownloadsButton(center: center, openPage: openPage, openTitle: openTitle)
    }
  }
}

/// The arrow at the top of the sidebar, beside the window's buttons, as in the TV app:
/// there while something downloads, its ring filling; a click shows what is downloading.
struct SidebarDownloadsButton: View {
  @ObservedObject var center: DownloadsCenter
  var openPage: () -> Void
  var openTitle: (Int) -> Void
  @State private var showsPopover = false

  var body: some View {
    Button {
      showsPopover.toggle()
    } label: {
      ZStack {
        CircularProgressRing(progress: center.overallProgress, lineWidth: 1.6,
                             color: .accentColor, track: .secondary.opacity(0.45))
        Image(systemName: "arrow.down")
          .font(.system(size: 9, weight: .bold))
      }
      .frame(width: 18, height: 18)
    }
    .help("Downloads")
    .accessibilityLabel(Text("Downloads"))
    .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
      VStack(spacing: 0) {
        DownloadsActivityList(center: center, openPage: {
          showsPopover = false
          openPage()
        }, openTitle: { id in
          showsPopover = false
          openTitle(id)
        })
        Divider()
        DownloadsActivityFooter(center: center)
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
      }
      .frame(width: 360, height: 320)
      // Watched since the last look: gone before the list shows them.
      .onAppear { DownloadsCleanup.cancelWatchedUnfinished(center: center) }
    }
  }
}

#endif
