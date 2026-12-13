//
//  GeneralSettingsPane.swift
//  Piratic
//

import SwiftUI

#if !os(tvOS)
struct GeneralSettingsPane: View {
  let model: ProfileModel
  @Binding var showLogoutAlert: Bool
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "en"
  )

  var body: some View {
#if os(macOS)
    macBody
#else
    iosBody
#endif
  }

#if os(macOS)
  private var macBody: some View {
    // The account and Logout are the profile row's page (`AccountSettingsPane`), the
    // version is About's. «Show above other windows» left (Sasha 2026-12-13: only the
    // player would want it).
    Form {
      languageSection
    }
    .formStyle(.grouped)
  }
#endif

#if os(iOS) || os(visionOS)
  private var iosBody: some View {
    // The account and Logout are the profile row's page, as on the Mac.
    Form {
      languageSection
    }
  }
#endif

  private var languageSection: some View {
    // One row, so no «Язык» heading over it and no «Выберите язык»: the row says what
    // it is (Sasha 2026-12-13).
    Section {
      Picker("App Language", selection: $selectedLanguage) {
        ForEach(model.availableLanguages.keys.sorted(), id: \.self) { key in
          Text(model.availableLanguages[key] ?? key).tag(key)
        }
      }
      .pickerStyle(.menu)
      .onChange(of: selectedLanguage) { _, newLanguage in
        model.changeLanguage(to: newLanguage)
      }
    }
  }
}
#endif

#if !os(tvOS)
/// The page of the profile row at the top of the Settings sidebar (and of the iOS list): who is signed in, and
/// Logout — as System Settings' account row opens the account's page.
struct AccountSettingsPane: View {
  let model: ProfileModel
  let name: String
  let subtitle: String
  let avatarImage: Image?
  @Binding var showLogoutAlert: Bool
  @EnvironmentObject private var authState: AuthState
  @Environment(\.appContext) private var appContext
  /// «Добавить источник», from here: over Settings (a sheet on iPhone, its own window on
  /// the Mac) the app's own sheet could not come up.
  @State private var showsSignIn = false

  private var isSignedIn: Bool { authState.phase == .signedIn }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        // System Settings' Apple Account page: the picture large and centred, the name,
        // then what the account is (Sasha, 2026-11-09).
        Section {
          VStack(spacing: 5) {
            SettingsSidebarProfileView.Avatar(name: name, image: isSignedIn ? avatarImage : nil)
              .frame(width: 96, height: 96)
              .padding(.bottom, 4)
            Text(verbatim: name)
              .font(.title.weight(.bold))
            Text(verbatim: subtitle)
              .font(.callout)
              .foregroundStyle(.secondary)
            if isSignedIn {
              WatchStatsSummaryView()
                .padding(.top, 14)
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 8)
          .padding(.bottom, 10)
        }
        if isSignedIn {
          Section {
            LabeledContent("User Name", value: model.userData.username)
            LabeledContent("User Subscription", value: model.userData.subscription.settingsValue)
            LabeledContent("Registration Date", value: model.userData.registrationDateFormatted)
          }
        }
        // Browsing needs no account since 2026-12-03; watching needs a source. The
        // connected ones as rows and Add Source under them, as Internet Accounts
        // (Sasha, 2026-12-05: «раз у нас много провайдеров», not kino.pub alone).
        SourceAccountsSection(kinoPubUser: isSignedIn ? model.userData.username : nil,
                              onAdd: { showsSignIn = true },
                              onKinoPubLogout: { showLogoutAlert = true })
#if os(iOS) || os(visionOS)
        if isSignedIn {
          Section {
            Button("Logout", role: .destructive) {
              showLogoutAlert = true
            }
          }
        }
#endif
      }
      .formStyle(.grouped)

      // No account-wide «Выйти…» under the list on the Mac: each source signs out from
      // its own row's «…» (Sasha 2026-12-13: «откуда выйти?»).
    }
    .sheet(isPresented: $showsSignIn) {
#if os(tvOS)
      AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState),
               onClose: { showsSignIn = false })
#else
      AddSourceSheet()
#endif
    }
  }
}

#endif
