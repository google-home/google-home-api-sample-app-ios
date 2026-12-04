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

// Factory that creates the corresponding device control for a `HomeDevice`.
@MainActor
struct DeviceControlFactory {
  /// List of supported device types. Order matters because some types can overlap, like
  /// `OnOffLightDeviceType` and `DimmableLightDeviceType`.
  private static let supportedDeviceTypes: [any DeviceType.Type] = [
    GoogleDoorbellDeviceType.self,
    GoogleCameraDeviceType.self,
    ChimeDeviceType.self,
    SpeakerDeviceType.self,
    ExtendedColorLightDeviceType.self,
    ColorTemperatureLightDeviceType.self,
    DimmableLightDeviceType.self,
    OnOffLightDeviceType.self,
    DoorLockDeviceType.self,
    FanDeviceType.self,
    WindowCoveringDeviceType.self,
    TemperatureSensorDeviceType.self,
    ThermostatDeviceType.self,
    OnOffPluginUnitDeviceType.self,
    OccupancySensorDeviceType.self,
    GoogleTVDeviceType.self,
    BasicVideoPlayerDeviceType.self,
    GoogleDisplayDeviceType.self,
    RootNodeDeviceType.self,
  ]

  private static let deviceControlBuilders: [String: @MainActor (HomeDevice) throws -> DeviceControl] = [
    ExtendedColorLightDeviceType.identifier: LightControl<ExtendedColorLightDeviceType>.init,
    ColorTemperatureLightDeviceType.identifier: LightControl<ColorTemperatureLightDeviceType>.init,
    DimmableLightDeviceType.identifier: LightControl<DimmableLightDeviceType>.init,
    OnOffLightDeviceType.identifier: LightControl<OnOffLightDeviceType>.init,
    DoorLockDeviceType.identifier: DoorLockControl.init,
    FanDeviceType.identifier: FanControl.init,
    WindowCoveringDeviceType.identifier: WindowCoveringControl.init,
    TemperatureSensorDeviceType.identifier: TemperatureSensorControl.init,
    ThermostatDeviceType.identifier: ThermostatControl.init,
    OnOffPluginUnitDeviceType.identifier: OnOffPlugInUnitControl.init,
    OccupancySensorDeviceType.identifier: OccupancySensorControl.init,
    GoogleTVDeviceType.identifier: TVControl.init,
    BasicVideoPlayerDeviceType.identifier: TVControl.init,
    GoogleDisplayDeviceType.identifier: TVControl.init,
    GoogleCameraDeviceType.identifier: CameraControl.init,
    GoogleDoorbellDeviceType.identifier: DoorbellControl.init,
    ChimeDeviceType.identifier: ChimeControl.init,
    SpeakerDeviceType.identifier: SpeakerControl.init,
    RootNodeDeviceType.identifier: RootNodeControl.init,
  ]

  /// Returns the highest-priority supported `DeviceType` identifier for a device.
  ///
  /// - Parameter device: The device to inspect.
  /// - Returns: The matching device type identifier, or `nil` if none matches.
  static func primaryDeviceTypeIdentifier(for device: HomeDevice) -> String? {
    self.supportedDeviceTypes.first { device.types.contains($0) }?.identifier
  }

  /// Factory method that builds a `DeviceControl` based on the supported `DeviceType` of a
  /// `HomeDevice`. If the device doesn't support any known `DeviceType` return a
  /// `GenericDeviceControl`.
  static func make(device: HomeDevice) throws -> DeviceControl {
    guard let typeIdentifier = self.primaryDeviceTypeIdentifier(for: device) else {
      return try GenericDeviceControl(device: device)
    }
    guard let builder = self.deviceControlBuilders[typeIdentifier] else {
      assertionFailure("No builder found for device type: \(typeIdentifier)")
      return try GenericDeviceControl(device: device)
    }
    return try builder(device)
  }
}
