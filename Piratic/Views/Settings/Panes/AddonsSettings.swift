//
//  AddonsSettings.swift
//  Piratic
//
//  Plugins added by a link, on macOS, iOS and iPadOS: their section in Settings ›
//  Integrations, the sheet that adds one and a plugin's own page. tvOS draws the same through
//  TVSettingKit (`TVSettingsCatalog.addonsSection`). Behind `FeatureFlags.addonsByLink`.
//

import CoreModels
import PiraticUI
import ProviderAddon
import SwiftUI

#if !os(tvOS)
struct AddonsSection: View {
  @State private var isAdding = false

  var body: some View {
    Section {
      ForEach(AddonStore.shared.addons, id: \.id) { addon in
        NavigationLink(value: SettingsDetailRoute.addon(addon.id)) {
          HStack(spacing: 10) {
            AddonIcon()
            Text(verbatim: addon.manifest.name)
              .lineLimit(1)
          }
          .accessibilityElement(children: .combine)
        }
      }
    } header: {
      Text("Addons.title")
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        Text("Addons.footer")
        Button("Addons.add") { isAdding = true }
      }
      .sheet(isPresented: $isAdding) { AddAddonSheet() }
    }
  }
}

private struct AddonIcon: View {
  var size: CGFloat = SettingsIconView.rowSize

  var body: some View {
    SettingsIconView(systemImage: "puzzlepiece.extension.fill", color: .indigo, size: size)
  }
}

/// Who the plugin is, what it does and what it gets to know.
private struct AddonSummary<Footer: View>: View {
  let addon: Addon
  @ViewBuilder var footer: Footer
  @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 64

  var body: some View {
    Section {
      VStack(spacing: 5) {
        AddonIcon(size: iconSize)
        Text(verbatim: addon.manifest.name)
          .font(.title.weight(.bold))
        if !addon.about.isEmpty {
          Text(verbatim: addon.about)
            .font(.callout)
            .lineSpacing(2.5)
            .foregroundStyle(.secondary)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
        }
        Text(verbatim: addon.address.host)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.top, 8)
      .padding(.bottom, 10)
    }

    Section {
      ForEach(addon.uses, id: \.self) { use in
        Label(LocalizedStringKey(use.titleKey), systemImage: use.symbol)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: addon.disclosure)
        footer
      }
    }
  }
}

/// The link, then what answered there, then «Connect».
struct AddAddonSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var link = ""
  @State private var found: Addon?
  @State private var failure: String?
  @State private var isChecking = false

  private var isEmpty: Bool { link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    NavigationStack {
      Form {
        if let found {
          AddonSummary(addon: found) { failureText }
        } else {
          Section {
            TextField("Addons.link", text: $link, prompt: Text(verbatim: "https://…/manifest.json"))
              .autocorrectionDisabled()
#if os(iOS) || os(visionOS)
              .textInputAutocapitalization(.never)
              .keyboardType(.URL)
#endif
              .disabled(isChecking)
              .onSubmit { check() }
          } footer: {
            VStack(alignment: .leading, spacing: 8) {
              Text("Addons.link.footer")
              failureText
            }
          }
        }
      }
      .formStyle(.grouped)
      // One word: the longer title is cut between the buttons on an iPhone.
      .navigationTitle("Addons.page")
#if os(iOS) || os(visionOS)
      .navigationBarTitleDisplayMode(.inline)
#endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if let found {
            Button("Addons.connect") { connect(found) }
          } else if isChecking {
            ProgressView().controlSize(.small)
          } else {
            Button("Verify") { check() }
              .disabled(isEmpty)
          }
        }
      }
    }
#if os(macOS)
    .frame(width: 460, height: 380)
#endif
  }

  @ViewBuilder
  private var failureText: some View {
    if let failure {
      Text(verbatim: failure)
        .foregroundStyle(.red)
    }
  }

  private func check() {
    guard !isEmpty, !isChecking else { return }
    failure = nil
    isChecking = true
    Task {
      let answer = await AddonStore.check(link)
      isChecking = false
      switch answer {
      case .found(let addon): found = addon
      case .refused(let reason): failure = reason
      }
    }
  }

  private func connect(_ addon: Addon) {
    failure = AddonStore.shared.add(addon)
    if failure == nil { dismiss() }
  }
}

/// One plugin's page.
struct AddonDetailView: View {
  let id: ProviderID

  @Environment(\.dismiss) private var dismiss
  @State private var isConfirmingRemoval = false

  var body: some View {
    let addon = AddonStore.shared[id]
    Form {
      if let addon {
        AddonSummary(addon: addon) {
          Button("Disconnect…") { isConfirmingRemoval = true }
        }
      }
    }
    .formStyle(.grouped)
    .confirmationDialog(
      String(format: "Disconnect %@?".localized, addon?.manifest.name ?? ""),
      isPresented: $isConfirmingRemoval
    ) {
      Button("Disconnect", role: .destructive) {
        if let addon { AddonStore.shared.remove(addon) }
      }
    } message: {
      Text("Addons.disconnect.message")
    }
    // Removed here or on another device: there is nothing left to show.
    .onChange(of: addon == nil) { _, isGone in
      if isGone { dismiss() }
    }
  }
}
#endif
