// Copyright 2025 Google LLC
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

import GoogleHomeSDK
import GoogleHomeTypes
import OSLog
import SwiftUI

/// A view for the camera device settings, which is also shown in the OOBE process.
public struct CameraSettingsView<T: DeviceType>: View {

  private enum DoorbellConstants {
    static var spokenQuickResponseLanguageTitle: String { "Spoken Quick Response Language" }
  }

  /// The flow that initiated the camera settings view.
  ///
  /// This is used to determine which settings to show.
  public enum InitiatingFlow {
    /// The default full settings flow.
    case settings

    /// The OOBE flow.
    case oobe
  }

  // Result state for presenting success or error feedback after deleting device history.
  private enum HistoryDeletionResult {
    case success
    // History deletion failed with the provided error message.
    case failure(message: String)

    var title: String {
      switch self {
      case .success:
        return DeleteHistoryConstants.successTitle
      case .failure:
        return DeleteHistoryConstants.failureTitle
      }
    }

    var message: String {
      switch self {
      case .success:
        return DeleteHistoryConstants.successMessage
      case .failure(let message):
        return message
      }
    }
  }

  @Environment(\.dismiss) private var dismiss
  @State private var viewModel: CameraSettingsViewModel<T>
  @State private var showDeleteHistoryAlert = false
  @State private var isDeletingHistory = false
  @State private var historyDeletionResult: HistoryDeletionResult?
  @State private var showDecommissionAlert = false
  @State private var isDecommissioning = false
  @State private var decommissionErrorMessage: String?

  private let initiatingFlow: InitiatingFlow
  private let onDecommission: (() -> Void)?

  /// Initializes the camera settings view.
  ///
  /// - Parameters:
  ///   - home: The home instance.
  ///   - deviceID: The unique device identifier.
  ///   - initiatingFlow: The flow that initiated the camera settings view.
  ///   - onDecommission: Optional callback invoked after decommissioning succeeds. When provided,
  ///     the caller owns navigation; otherwise the view dismisses itself.
  public init(
    home: Home,
    deviceID: String,
    initiatingFlow: InitiatingFlow = .settings,
    onDecommission: (() -> Void)? = nil
  ) {
    self._viewModel = State(
      initialValue: CameraSettingsViewModel<T>(
        home: home, deviceID: deviceID, initiatingFlow: initiatingFlow)
    )
    self.initiatingFlow = initiatingFlow
    self.onDecommission = onDecommission
  }

  public var body: some View {
    guard viewModel.settingsInitialized else {
      return AnyView(ProgressView())
    }

    return AnyView(
      List {
        if viewModel.displayedSettings.contains(.microphone) {
          microphoneSettingsSection
        }
        if viewModel.displayedSettings.contains(.camera) {
          cameraSettingsSection
        }
        if viewModel.displayedSettings.contains(.recording) {
          recordingSettingsSection
        }
        if viewModel.displayedSettings.contains(.activityZones) {
          activityZonesSettingsSection
        }
        if viewModel.displayedSettings.contains(.eventTriggers) {
          eventTriggersSettingsSection
        }
        if viewModel.displayedSettings.contains(.doorbell) {
          doorbellSettingsSection
        }
        if viewModel.displayedSettings.contains(.battery) {
          batterySettingsSection
        }
        if viewModel.displayedSettings.contains(.information) {
          deviceInformationSection
        }
        if viewModel.displayedSettings.contains(.diagnostics) {
          diagnosticsSettingsSection
        }
        if self.initiatingFlow == .settings {
          self.deleteHistorySection
          Section {
            Button(role: .destructive) {
              self.showDecommissionAlert = true
            } label: {
              Text(DecommissionConstants.actionTitle)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                  if self.isDecommissioning {
                    ProgressView()
                  }
                }
            }
            .disabled(self.isDeletingHistory || self.isDecommissioning)
          }
        }
      }
      .alert(
        DecommissionConstants.confirmTitle,
        isPresented: self.$showDecommissionAlert
      ) {
        Button(DecommissionConstants.actionTitle, role: .destructive) {
          Task { @MainActor in
            self.isDecommissioning = true
            defer { self.isDecommissioning = false }
            do {
              let decommissionedDeviceIDs = try await self.viewModel.decommissionDevice()
              Logger().info("Decommissioned devices: \(decommissionedDeviceIDs)")
              if let onDecommission = self.onDecommission {
                onDecommission()
              } else {
                self.dismiss()
              }
            } catch {
              Logger().error("Failed to decommission device: \(error.localizedDescription)")
              self.decommissionErrorMessage = error.localizedDescription
            }
          }
        }
        Button(DecommissionConstants.cancelTitle, role: .cancel) {}
      } message: {
        Text(DecommissionConstants.confirmMessage)
      }
      .alert(
        DecommissionConstants.failureTitle,
        isPresented: Binding(
          get: { self.decommissionErrorMessage != nil },
          set: { if !$0 { self.decommissionErrorMessage = nil } }
        )
      ) {
        Button(DecommissionConstants.okTitle, role: .cancel) {
          self.decommissionErrorMessage = nil
        }
      } message: {
        if let decommissionErrorMessage = self.decommissionErrorMessage {
          Text(decommissionErrorMessage)
        }
      }
      .alert(
        DeleteHistoryConstants.confirmTitle,
        isPresented: self.$showDeleteHistoryAlert
      ) {
        Button(DeleteHistoryConstants.confirmActionTitle, role: .destructive) {
          Task {
            await self.deleteHistory()
          }
        }
        Button(DeleteHistoryConstants.cancelTitle, role: .cancel) {}
      } message: {
        Text(DeleteHistoryConstants.confirmMessage)
      }
      .alert(
        self.historyDeletionResult?.title ?? "",
        isPresented: Binding(
          get: { self.historyDeletionResult != nil },
          set: { if !$0 { self.historyDeletionResult = nil } }
        )
      ) {
        Button(DeleteHistoryConstants.okTitle, role: .cancel) {}
      } message: {
        if let result = self.historyDeletionResult {
          Text(result.message)
        }
      }
    )
  }

  private enum DecommissionConstants {
    static var actionTitle: String { "Decommission" }
    static var confirmTitle: String { "Decommission device?" }
    static var confirmMessage: String {
      "Are you sure you want to decommission this device? This action cannot be undone."
    }
    static var cancelTitle: String { "Cancel" }
    static var failureTitle: String { "Failed to Decommission" }
    static var okTitle: String { "OK" }
  }

  private enum DeleteHistoryConstants {
    static var actionTitle: String { "Delete Device History" }
    static var confirmTitle: String { "Delete history?" }
    static var confirmMessage: String {
      "This will permanently delete all event history for this device."
    }
    static var confirmActionTitle: String { "Delete" }
    static var cancelTitle: String { "Cancel" }
    static var successTitle: String { "History Deleted" }
    static var successMessage: String { "Successfully deleted device history." }
    static var failureTitle: String { "Failed to Delete History" }
    static var okTitle: String { "OK" }
  }

  @MainActor
  private func deleteHistory() async {
    self.isDeletingHistory = true
    defer { self.isDeletingHistory = false }
    do {
      try await self.viewModel.deleteDeviceHistory()
      Logger().info("Deleted device history")
      self.historyDeletionResult = .success
    } catch {
      Logger().error(
        "Failed to delete device history: \(error.localizedDescription, privacy: .public)"
      )
      self.historyDeletionResult = .failure(message: error.localizedDescription)
    }
  }

  // MARK: - Section Views

  private var deleteHistorySection: some View {
    Section {
      Button(role: .destructive) {
        self.showDeleteHistoryAlert = true
      } label: {
        Text(DeleteHistoryConstants.actionTitle)
          .frame(maxWidth: .infinity)
          .overlay(alignment: .trailing) {
            if self.isDeletingHistory {
              ProgressView()
            }
          }
      }
      .disabled(self.isDeletingHistory || self.isDecommissioning)
    }
  }

  private var microphoneSettingsSection: some View {
    Section {
      Toggle(isOn: viewModel.microphoneOnController.binding) {
        HStack {
          Image(systemName: "microphone.fill")
          Text("Microphone")
          if viewModel.microphoneOnController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.microphoneOnController.isEnabled)
      Toggle(isOn: viewModel.audioRecordingOnController.binding) {
        HStack {
          Image(systemName: "waveform")
          Text("Audio Recording")
          if viewModel.audioRecordingOnController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(
        !self.viewModel.audioRecordingOnController.isEnabled
        || !self.viewModel.microphoneOnController.value)
    } header: {
      Text("Microphone Settings")
    } footer: {
      Text(
        "When audio recording is off, the microphone still lets you hear live audio, "
        + "but it won't be saved to your history."
      )
    }
  }

  private var cameraSettingsSection: some View {
    Section {
      Picker(selection: viewModel.imageRotationController.binding) {
        ForEach(viewModel.imageRotationSettings, id: \.self) { imageRotation in
          Text("\(imageRotation)°")
        }
      } label: {
        HStack {
          Text("Image Rotation")
          if viewModel.imageRotationController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.imageRotationController.isEnabled)
      Picker(selection: viewModel.nightVisionController.binding) {
        ForEach(viewModel.nightVisionSettings, id: \.self) { nightVision in
          Text(viewModel.triStateAutoEnumDisplayName(setting: nightVision))
        }
      } label: {
        HStack {
          Text("Night Vision")
          if viewModel.nightVisionController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.nightVisionController.isEnabled)
      VStack {
        HStack {
          Text(
            "Camera Speaker Volume: \(Int(viewModel.speakerVolumeController.binding.wrappedValue))"
          )
          if viewModel.speakerVolumeController.isLoading {
            ProgressView()
          }
          Spacer()
        }
        Slider(
          value: viewModel.speakerVolumeController.binding,
          in: 0...100,
          step: 1,
          onEditingChanged: { editing in
            if !editing {
              Task {
                await viewModel.speakerVolumeController.manualRemoteUpdateValue()
              }
            }
          }
        ).disabled(!viewModel.speakerVolumeController.isEnabled)
      }
      Picker(selection: viewModel.statusLightBrightnessController.binding) {
        ForEach(viewModel.statusLightBrightnessSettings, id: \.self) {
          statusLightBrightness in
          Text(viewModel.threeLevelAutoEnumDisplayName(setting: statusLightBrightness))
        }
      } label: {
        HStack {
          Text("Status Light Brightness")
          if viewModel.statusLightBrightnessController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.statusLightBrightnessController.isEnabled)
    } header: {
      Text("Camera Settings")
    }
  }

  private var recordingSettingsSection: some View {
    Section {
      Picker(selection: viewModel.recordingModeController.binding) {
        ForEach(viewModel.recordingModeSettings, id: \.self) { recordingMode in
          Text(viewModel.recordingModeDisplayName(setting: recordingMode))
        }
      } label: {
        HStack {
          Text("Recording Mode")
          if viewModel.recordingModeController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.recordingModeController.isEnabled)
    } header: {
      Text("Recording Settings")
    }
  }

  private var activityZonesSettingsSection: some View {
    Section {
      NavigationLink {
        ActivityZoneScreen(
          home: viewModel.home,
          deviceID: viewModel.deviceID,
          backgroundImage: nil
        )
      } label: {
        HStack {
          Image(systemName: "polygon.inset.filled")
          Text("Activity Zones")
        }
      }
    } header: {
      Text("Activity Zones")
    }
  }

  private enum EventTriggerConstants {
    static var rowTitle: String { "Event Triggers" }
    static var sectionHeader: String { "Event Settings" }
  }

  private var eventTriggersSettingsSection: some View {
    Section {
      NavigationLink {
        EventTriggerSettingsView(
          eventTriggers: $viewModel.eventTriggers,
          saveCallback: {
            try await viewModel.setEventTriggers()
          }
        )
      } label: {
        HStack {
          Text(EventTriggerConstants.rowTitle)
        }
      }
    } header: {
      Text(EventTriggerConstants.sectionHeader)
    }
  }

  private var doorbellSettingsSection: some View {
    Section {
      Picker(selection: viewModel.doorbellChimeController.binding) {
        ForEach(viewModel.doorbellChimeSettings, id: \.id) { doorbellChime in
          Text("\(doorbellChime.displayName)").tag(doorbellChime)
        }
      } label: {
        HStack {
          Text("Doorbell Chime")
          if viewModel.doorbellChimeController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.doorbellChimeController.isEnabled)
      Picker(selection: viewModel.externalChimeController.binding) {
        ForEach(viewModel.externalChimeSettings, id: \.self) { externalChime in
          Text(viewModel.externalChimeDisplayName(setting: externalChime))
        }
      } label: {
        HStack {
          Text("Doorbell Chime Type")
          if viewModel.externalChimeController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.externalChimeController.isEnabled)
      if !viewModel.spokenQuickResponseLanguageSettings.isEmpty {
        Picker(selection: viewModel.spokenQuickResponseLanguageController.binding) {
          ForEach(viewModel.spokenQuickResponseLanguageSettings, id: \.self) { locale in
            Text(viewModel.localeDisplayName(setting: locale)).tag(locale)
          }
        } label: {
          HStack {
            Text(DoorbellConstants.spokenQuickResponseLanguageTitle)
            if viewModel.spokenQuickResponseLanguageController.isLoading {
              ProgressView()
            }
          }
        }.disabled(!viewModel.spokenQuickResponseLanguageController.isEnabled)
      }
    } header: {
      Text("Doorbell Settings")
    }
  }

  private var batterySettingsSection: some View {
    Section {
      HStack {
        Text("Battery Percentage")
        Spacer()
        Text(viewModel.batteryPercentRemaining.map { "\(Int($0) / 2) %" } ?? "N/A")
          .foregroundColor(.gray)
      }
      HStack {
        Text("Battery Level")
        Spacer()
        Text(viewModel.batteryChargeLevelDisplayName(setting: viewModel.descriptiveCapacityRemaining))
          .foregroundColor(.gray)
      }
      HStack {
        Text("Charging State")
        Spacer()
        Text(viewModel.batteryChargeStateDisplayName(setting: viewModel.chargingState))
          .foregroundColor(.gray)
      }
      Picker(selection: viewModel.wakeUpSensitivityController.binding) {
        ForEach(viewModel.wakeUpSensitivitySettings, id: \.self) { wakeUpSensitivity in
          Text(viewModel.wakeUpSensitivityDisplayName(setting: wakeUpSensitivity))
        }
      } label: {
        HStack {
          Text("Wake Up Sensitivity")
          if viewModel.wakeUpSensitivityController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.wakeUpSensitivityController.isEnabled)
      Picker(selection: viewModel.maxEventLengthController.binding) {
        ForEach(viewModel.maxEventLengthSettings, id: \.self) { maxEventLength in
          Text("\(maxEventLength)s")
        }
      } label: {
        HStack {
          Text("Max Event Length")
          if viewModel.maxEventLengthController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.maxEventLengthController.isEnabled)
      Toggle(isOn: viewModel.autoBatterySaverEnabledController.binding) {
        HStack {
          Text("Auto Battery Saver")
          if viewModel.autoBatterySaverEnabledController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.autoBatterySaverEnabledController.isEnabled)
      Picker(selection: viewModel.batteryUsageController.binding) {
        ForEach(viewModel.batteryUsageSettings, id: \.self) { batteryUsage in
          Text(viewModel.batteryUsageDisplayName(setting: batteryUsage))
        }
      } label: {
        HStack {
          Text("Battery Usage")
          if viewModel.batteryUsageController.isLoading {
            ProgressView()
          }
        }
      }.disabled(!viewModel.batteryUsageController.isEnabled)
    } header: {
      Text("Battery Settings")
    }
  }

  private var deviceInformationSection: some View {
    Section {
      HStack {
        Text("Vendor Name")
        Spacer()
        Text("\(viewModel.vendorName ?? "N/A")")
          .foregroundColor(.gray)
      }
      HStack {
        Text("Model Name")
        Spacer()
        Text("\(viewModel.productName ?? "N/A")")
          .foregroundColor(.gray)
      }
      HStack {
        Text("Software Version")
        Spacer()
        Text("\(viewModel.softwareVersionString ?? "N/A")")
          .foregroundColor(.gray)
      }
      if let otaStatusString = viewModel.otaStatusString {
        HStack {
          Text("OTA Status")
          Spacer()
          Text(otaStatusString)
            .foregroundColor(.gray)
        }
      }
      HStack {
        Text("Serial Number")
        Spacer()
        Text("\(viewModel.serialNumber ?? "N/A")")
          .foregroundColor(.gray)
      }
      HStack {
        Text("Last Connected Time")
        Spacer()
        Text("\(viewModel.lastConnectedTime?.formatted() ?? "N/A")")
          .foregroundColor(.gray)
      }
    } header: {
      Text("Device Information")
    }
  }

  private var diagnosticsSettingsSection: some View {
    Section {
      Toggle(isOn: viewModel.analyticsEnabledController.binding) {
        HStack {
          Text("Analytics Enabled")
          if viewModel.analyticsEnabledController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.analyticsEnabledController.isEnabled)
      Toggle(isOn: viewModel.logUploadEnabledController.binding) {
        HStack {
          Text("Log Upload Enabled")
          if viewModel.logUploadEnabledController.isLoading {
            ProgressView()
          }
        }
      }
      .disabled(!viewModel.analyticsEnabledController.isEnabled
                || !viewModel.logUploadEnabledController.isEnabled)
    } header: {
      Text("Diagnostics Settings")
    }
  }
}
