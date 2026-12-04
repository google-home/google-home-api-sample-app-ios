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

import Foundation
import SwiftUI

/// A view for selecting the preferred SDK language.
struct LanguagePreferenceView: View {
  private enum Constants {
    static let sectionHeader = "Select Language"
    static let unsetFooter =
      "No custom language set (using device default). Select a language to apply "
      + "it to SDK web flows, camera captions, and cloud settings."
    static let selectedIconName = "checkmark"
    static let errorAlertTitle = "Failed to Update Language"
    static let okButtonTitle = "OK"

    static func activeFooterText(locale: String) -> String {
      "Active SDK locale: \(locale)"
    }
  }

  @ObservedObject var viewModel: LanguagePreferenceViewModel

  init(viewModel: LanguagePreferenceViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    List {
      Section {
        ForEach(LanguagePreferenceViewModel.supportedLocales) { option in
          self.localeRow(for: option)
        }
      } header: {
        Text(Constants.sectionHeader)
      } footer: {
        if let selectedLocale = self.viewModel.selectedLocale {
          Text(Constants.activeFooterText(locale: selectedLocale))
        } else {
          Text(Constants.unsetFooter)
        }
      }
    }
    .onAppear {
      // The SDK keeps the locale in memory and replaces it with the cloud value after sign-in,
      // so re-read it on every presentation unless a write is still in flight.
      if !self.viewModel.isUpdating {
        self.viewModel.fetchLatestLocale()
      }
    }
    .alert(
      Constants.errorAlertTitle,
      isPresented: Binding(
        get: { self.viewModel.errorMessage != nil },
        set: { if !$0 { self.viewModel.clearError() } }
      ),
      presenting: self.viewModel.errorMessage
    ) { _ in
      Button(Constants.okButtonTitle, role: .cancel) {}
    } message: { message in
      Text(message)
    }
  }

  private func localeRow(for option: LanguagePreferenceViewModel.LocaleOption) -> some View {
    let isSelected =
      self.viewModel.selectedLocale.map {
        Locale.Language(identifier: $0).isEquivalent(to: Locale.Language(identifier: option.id))
      } ?? false
    return Button {
      self.viewModel.selectLocale(option.id)
    } label: {
      HStack {
        VStack(alignment: .leading) {
          Text(option.displayName)
            .foregroundColor(.primary)
          Text(option.id)
            .font(.caption)
            .foregroundColor(.secondary)
        }
        Spacer()
        if isSelected && self.viewModel.isUpdating {
          ProgressView()
        } else if isSelected {
          Image(systemName: Constants.selectedIconName)
            .foregroundColor(.accentColor)
        }
      }
    }
    // Prevent overlapping `Home.setLocale(_:)` calls while a cloud write is in flight.
    .disabled(self.viewModel.isUpdating)
  }
}
