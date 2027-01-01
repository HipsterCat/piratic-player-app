//
//  WatchTrackingSettingsView.swift
//  Piratic
//
//  Settings › Integrations › Watch Tracking: every account told what the viewer watches, on
//  one page (Sasha, 2026-12-23, after Zaply: «понятно объясняют… где будет трекинг просмотра
//  работать, что для этого нужно»). On top, what goes where right now; then the services
//  signed in to with their switches; then the rest with what signing in gives. Signing in
//  itself stays on the service's own page.
//

import Integrations
import SwiftUI
import PiraticUI

#if !os(tvOS)
struct WatchTrackingSettingsView: View {
  var body: some View {
    // Drawn from storage (`Integration.isTracking`), again when a name or a switch changes,
    // here or on a service's page.
    let _ = IntegrationChanges.shared.count
    let connected = Integration.trackers.filter(\.isConnected)
    let others = Integration.trackers.filter { !$0.isConnected }
    Form {
      Section {
        ForEach(Integration.Tracked.allCases) { tracked in
          TrackedRow(tracked: tracked, active: tracked.trackers.filter { $0.isTracking(tracked) })
        }
      } header: {
        Text("Tracking.where")
      } footer: {
        Text("Tracking.where.footer")
      }

      ForEach(connected) { integration in
        Section {
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            HStack(spacing: 10) {
              IntegrationIconView(integration: integration)
              Text(verbatim: integration.name)
              Spacer(minLength: 8)
              Text(verbatim: integration.status.title)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
          }
          ForEach(integration.trackingSwitches) { TrackingToggle(item: $0) }
        } footer: {
          if let history = integration.trackingSwitches.first {
            Text(LocalizedStringKey(history.footerKey))
          }
        }
      }

      if !others.isEmpty {
        Section {
          ForEach(others) { integration in
            NavigationLink(value: SettingsDetailRoute.integration(integration)) {
              HStack(spacing: 10) {
                IntegrationIconView(integration: integration)
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: integration.name)
                  Text(LocalizedStringKey(integration.trackingBenefitKey))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
              }
              .accessibilityElement(children: .combine)
            }
          }
        } header: {
          Text("Tracking.connect")
        } footer: {
          Text("Tracking.connect.footer")
        }
      }
    }
    .formStyle(.grouped)
    .animation(.smooth, value: connected)
#if os(iOS) || os(visionOS)
    .navigationTitle("Tracking.title")
    .navigationBarTitleDisplayMode(.inline)
#endif
  }
}

/// One kind of record and the services it can go to: bright where it goes now.
private struct TrackedRow: View {
  let tracked: Integration.Tracked
  let active: [Integration]
  @Environment(\.colorScheme) private var colorScheme
  @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 20

  var body: some View {
    ViewThatFits(in: .horizontal) {
      // The spacer is the only gap: with the stack's own on both sides of it, six marks
      // missed a phone's line by 11 pt.
      HStack(spacing: 0) {
        title
        Spacer(minLength: 10)
        marks
      }
      VStack(alignment: .leading, spacing: 8) {
        title
        marks
          // Under the title's text, not its icon.
          .padding(.leading, SettingsIconView.rowSize + 10)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(LocalizedStringKey(tracked.titleKey)))
    .accessibilityValue(active.isEmpty ? Text("Tracking.nowhere")
                                       : Text(verbatim: active.map(\.name).formatted(.list(type: .and))))
  }

  private var title: some View {
    HStack(spacing: 10) {
      SettingsIconView(systemImage: tracked.symbol, color: tracked.color.color)
      Text(LocalizedStringKey(tracked.titleKey))
        .lineLimit(1)
    }
  }

  private var marks: some View {
    HStack(spacing: 5) {
      ForEach(tracked.trackers) { integration in
        let isActive = active.contains(integration)
        IntegrationIconView(integration: integration, size: markSize)
          .grayscale(isActive ? 0 : 1)
          // Lifted as `MediaScoreLogo` does: MyShows' dark red vanished on a dark page.
          .brightness(!isActive && colorScheme == .dark ? 0.35 : 0)
          .opacity(isActive ? 1 : 0.4)
      }
    }
    .animation(.smooth, value: active)
  }
}

/// A tracker's switch, on its own page and on Watch Tracking alike.
struct TrackingToggle: View {
  private let titleKey: String
  @AppStorage private var isOn: Bool

  init(item: Integration.Switch) {
    titleKey = item.titleKey
    _isOn = AppStorage(wrappedValue: item.isOnByDefault, item.key)
  }

  var body: some View {
    Toggle(LocalizedStringKey(titleKey), isOn: $isOn)
  }
}

#Preview {
  NavigationStack { WatchTrackingSettingsView() }
}
#endif
