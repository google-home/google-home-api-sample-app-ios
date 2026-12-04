// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Combine
import Foundation
import GoogleHomeSDK
import OSLog

/// A view model that manages the app-level SDK language preference.
@MainActor
final class LanguagePreferenceViewModel: ObservableObject {

  /// A selectable locale option in the language preference picker.
  struct LocaleOption: Identifiable {
    // The BCP-47 locale identifier (for example, "en-US" or "ja-JP").
    let id: String

    var displayName: String {
      Locale.current.localizedString(forIdentifier: self.id) ?? self.id
    }
  }

  // `Home.setLocale(_:)` accepts any `Locale` and the SDK exposes no supported list, so this
  // sample lists the officially supported Home APIs locales (1.11.1 and 1.12).
  static let supportedLocales = [
    // Supported since Home APIs 1.11.1.
    "en-US", "en-GB", "ja-JP", "es-US",
    // Supported since Home APIs 1.12.
    "fr-FR", "fr-CA",
  ].map {
    LocaleOption(id: $0)
  }

  // The currently active SDK locale identifier, or `nil` when unset.
  @Published private(set) var selectedLocale: String?
  // Indicates whether an asynchronous `Home.setLocale(_:)` update is in flight.
  @Published private(set) var isUpdating: Bool = false
  // The error message from the most recent failed locale update, or `nil` when none.
  @Published private(set) var errorMessage: String?

  /// Synchronizes `selectedLocale` with the current locale stored in `Home.getLocale()`.
  func fetchLatestLocale() {
    // `Locale.identifier` is "en_US"; the BCP-47 form ("en-US") matches the picker IDs.
    if let currentLocale = Home.getLocale()?.identifier(.bcp47), !currentLocale.isEmpty {
      Logger().info("Fetched latest locale: \(currentLocale)")
      self.selectedLocale = currentLocale
    } else {
      Logger().info("No locale found in Home.")
      self.selectedLocale = nil
    }
  }

  /// Applies the selected BCP-47 locale to the SDK via `Home.setLocale(_:)`.
  ///
  /// - Parameter locale: The BCP-47 locale identifier to apply.
  func selectLocale(_ locale: String) {
    guard !self.isUpdating else { return }

    self.errorMessage = nil
    // Show the selection immediately; `Home.setLocale(_:)` also writes the cloud when signed in.
    self.selectedLocale = locale
    self.isUpdating = true

    Task {
      defer { self.isUpdating = false }
      do {
        try await Home.setLocale(Locale(identifier: locale))
        Logger().info("Updated locale to: \(locale)")
      } catch {
        Logger().error("Failed to update locale: \(error.localizedDescription)")
        self.errorMessage = error.localizedDescription
        // On a failed cloud write the SDK keeps its previous locale, so re-read it.
        self.fetchLatestLocale()
      }
    }
  }

  /// Clears the current locale update error message.
  func clearError() {
    self.errorMessage = nil
  }
}
