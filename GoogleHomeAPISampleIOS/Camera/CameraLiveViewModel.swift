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

import Combine
import Dispatch
import GoogleHomeSDK
import GoogleHomeTypes
import OSLog
import Observation
import WebRTC

/// A viewModel handling camera livestreaming and control.
@Observable
@MainActor
class CameraLiveViewModel: CameraTimelineDelegate {
  private enum Constants {
    static let defaultPlaybackDuration: TimeInterval = 1800  // 30 minutes

    // Query parameter names accepted by the Google Camera Manifest Service.
    enum HLSQueryParam {
      static let startTime = "start_time"
      static let endTime = "end_time"
      static let includeInitSegment = "include_init_segment"
      static let mediaTypes = "types"
    }

    // Media stream types defined by the Google Camera Manifest Service.
    enum HLSMediaType: String {
      // Primary recorded video stream.
      case video = "1"
      // Primary recorded audio stream.
      case audio = "2"
    }

    enum PlaybackErrorReason {
      static let noRecordingAvailable = "No recording available at this time."
      static let timelineURLNotAvailable = "Timeline URL template not available."
      static let playbackURLBuildFailed = "Unable to build the historical playback URL."
      static let authorizationFailed = "Unable to authorize video playback. Please try again."
    }
  }

  private static let supportedDeviceTypes: [any DeviceType.Type] = [
    GoogleCameraDeviceType.self,
    GoogleDoorbellDeviceType.self,
  ]
  private let home: Home
  private var player: WebRtcPlayer?
  private var renderer: RTCVideoRenderer
  public private(set) var device: HomeDevice?
  private var liveViewTrait: Google.WebRtcLiveViewTrait?
  private var pushAvStreamTransportTrait: Google.PushAvStreamTransportTrait?
  private var cameraTimelineTrait: Google.CameraTimelineTrait?
  private var presetMessageTrait: Google.PresetMessageTrait?

  // Whether the doorbell supports preset quick response messages via `Google.PresetMessageTrait`.
  var isPresetMessageAvailable: Bool {
    return self.presetMessageTrait != nil
  }

  var availablePhrases: [String] {
    return self.presetMessageTrait?.attributes.availablePhraseTypes?.map(\.phraseType) ?? []
  }

  // MARK: - CameraTimelineDelegate Properties
  public private(set) var timelinePeriods: CameraTimelinePeriodList = CameraTimelinePeriodList()
  public private(set) var isTimelineLoading: Bool = false
  public var currentTimelineDate: Date?
  private var cameraTimelineFetcher: CameraTimelineFetcher?
  private var onPrioritizedTimeChanged: ((Date) -> Void)?
  private var playbackStartTime: Date?

  public var playerState: CameraPlayerState = .live

  var isTwoWayTalkOn: Bool = false

  var uiState: CameraUIState = .loading {
    didSet {
      if uiState != .live {
        self.isTwoWayTalkOn = false
      }
    }
  }

  private var cancellables = Set<AnyCancellable>()

  /// Initializes the camera live view model.
  ///
  /// - Parameters:
  ///   - home: The user's home to which the camera device belongs.
  ///   - deviceID: The device id of the camera device.
  ///   - renderer: The `RTCVideoRenderer` to display the video stream.
  init(home: Home, deviceID: String, renderer: RTCVideoRenderer) {
    Logger().info("Init CameraLiveViewModel")

    self.home = home
    self.renderer = renderer

    Logger().info("Getting device from home...")
    self.home.device(id: deviceID)
      .receive(on: DispatchQueue.main)
      .removeDuplicates()
      .sink(
        receiveCompletion: { [weak self] completion in
          guard self != nil else { return }
          switch completion {
          case .finished:
            Logger().info("Received unexpected device finished unexpectedly")
          case .failure(let error):
            Logger().info("Received unexpected device subscription completion: \(String(describing: error))")
          }
        },
        receiveValue: { [weak self] device in
          guard let self = self else { return }
          Logger().info("Fetched device: \(device.name)")
          self.device = device

          Task {
            guard
              let deviceSupportedType =
                Self.supportedDeviceTypes.first(where: { device.types.contains($0) }),
              let deviceType = await device.types.get(deviceSupportedType)
            else {
              Logger().error("Device is not a supported device type.")
              return
            }
            guard let liveViewTrait = deviceType.traits[Google.WebRtcLiveViewTrait.self] else {
              Logger().error("Device does not have a WebRtcLiveViewTrait.")
              return
            }
            self.liveViewTrait = liveViewTrait
            guard
              let pushAvStreamTransportTrait =
                deviceType.traits[Google.PushAvStreamTransportTrait.self]
            else {
              Logger().error("Device does not have a PushAvStreamTransportTrait.")
              return
            }
            self.pushAvStreamTransportTrait = pushAvStreamTransportTrait

            self.cameraTimelineTrait = deviceType.traits[Google.CameraTimelineTrait.self]
            // Fall back to the doorbell device type when the primary camera type does not carry
            // PresetMessageTrait.
            if let presetMessageTrait = deviceType.traits[Google.PresetMessageTrait.self] {
              self.presetMessageTrait = presetMessageTrait
            } else if device.types.contains(GoogleDoorbellDeviceType.self),
              let doorbellType = await device.types.get(GoogleDoorbellDeviceType.self)
            {
              self.presetMessageTrait = doorbellType.traits[Google.PresetMessageTrait.self]
            } else {
              self.presetMessageTrait = nil
            }

            if self.cameraTimelineTrait != nil, self.cameraTimelineFetcher == nil {
              self.cameraTimelineFetcher = CameraTimelineFetcher(
                cameraTimelineTraitProvider: { [weak self] in return await self?.cameraTimelineTrait },
                accessTokenProvider: { [weak self] in
                  guard let self = self else { throw HomeError.notFound("ViewModel deallocated") }
                  let (accessToken, _) = try await self.home.permissions.authorization()
                  return accessToken
                }
              )
              await self.initializeCameraTimelineFetcher()
            }

            await self.initializePlayer()
            // Case where the player has been turned on by another controller.
            if self.uiState == .off && self.isDeviceRecording() {
              await self.initializePlayer()
            }
          }
        }
      )
      .store(in: &self.cancellables)
  }

  /// Checks for an active livestream connection.
  public func isDeviceRecording() -> Bool {
    guard let pushAvStreamTransportTrait else {
      Logger().error("PushAvStreamTransportTrait not found.")
      return false
    }
    let hasActiveConnection =
      pushAvStreamTransportTrait
      .attributes
      .currentConnections?
      .contains(where: { $0.transportStatus == .active }) ?? false
    return hasActiveConnection
  }

  /// Toggles the camera's recording state by setting the `PushAvStreamTransportTrait`.
  ///
  /// - Parameters:
  ///   - isOn: A Boolean value indicating whether to enable (`true`) or disable (`false`) recording.
  public func toggleIsRecording(isOn: Bool) {
    self.uiState = .loading

    guard let pushAvStreamTransportTrait else {
      Logger().error("PushAvStreamTransportTrait not found.")
      return
    }
    Task {
      do {
        Logger().debug("Toggling onOff to \(isOn ? "ON" : "OFF")...")
        try await pushAvStreamTransportTrait.setTransportStatus(
          transportStatus: isOn ? .active : .inactive
        )
        if isOn {
          do {
            self.player = try self.createWebRtcPlayer()
          } catch {
            Logger().error("Failed to create WebRtcPlayer: \(error)")
            self.uiState = .disconnected
            return
          }
          if await self.player?.initialize() ?? false {
            self.uiState = .live
          } else {
            Logger().error("Failed to initialize WebRtcPlayer.")
            self.uiState = .disconnected
          }
        } else {
          self.player = nil
          self.uiState = .off
        }
      } catch {
        Logger().error("Failed to toggle onOff: \(error)")
      }
    }
  }

  /// Toggles the two-way talk feature.
  ///
  /// - Parameters:
  ///   - isOn: A Boolean value indicating whether to enable (`true`) or disable (`false`) two-way talk.
  public func toggleTwoWayTalk(isOn: Bool) {
    Task { @MainActor in
      try await self.player?.toggleTwoWayTalk(isOn: isOn)
      self.isTwoWayTalkOn = isOn
    }
  }

  /// Plays a preset quick response message on the doorbell speaker.
  ///
  /// - Parameter phraseType: The preset phrase identifier from `availablePhrases` to play.
  func playPresetMessage(phraseType: String) {
    Task { [weak self] in
      guard let self, let presetMessageTrait = self.presetMessageTrait else { return }
      do {
        // The spoken language comes from the doorbell's `LocalizationConfigurationTrait`.
        try await presetMessageTrait.playPresetMessage(phraseType: phraseType)
      } catch {
        Logger().error("Failed to play preset message: \(error)")
      }
    }
  }

  /// Leaves the livestream view and disposes of the player.
  public func leaveStreamView() {
    Logger().info("Left livestream view.")
    self.player = nil
    self.playerState = .live
  }

  /// Reconnects to the livestream.
  public func reconnectStream() {
    self.uiState = .loading
    Task {
      await self.initializePlayer()
    }
  }

  private func initializePlayer() async {

    guard self.player == nil else {
      Logger().info("Player already initialized.")
      return
    }
    guard liveViewTrait != nil else {
      Logger().error("LiveViewTrait not found.")
      return
    }

    if self.isDeviceRecording() {
      self.uiState = .loading
      do {
        self.player = try self.createWebRtcPlayer()
      } catch {
        Logger().error("Failed to initialize WebRtcPlayer: \(error)")
        self.uiState = .disconnected
        return
      }
      let success = await self.player?.initialize() ?? false

      if success {
          self.uiState = .live
      } else {
          Logger().error("Player failed to initialize")
          self.uiState = .disconnected
      }
      self.uiState = .live
    } else {
      self.uiState = .off
    }
  }

  private func createWebRtcPlayer() throws -> WebRtcPlayer {
    guard let liveViewTrait else {
      throw HomeError.failedPrecondition("LiveViewTrait not found.")
    }
    do {
      return try WebRtcPlayer(
        liveViewTrait: liveViewTrait,
        renderer: self.renderer,
        onStreamDidDisconnect: { @MainActor @Sendable [weak self] in
          self?.streamDidDisconnect()
        }
      )
    } catch {
      self.uiState = .disconnected
      throw error
    }
  }

  private func streamDidDisconnect() {
    Logger().info("Stream disconnected.")
    self.player = nil
    self.reconnectStream()
  }

  // MARK: - CameraTimelineDelegate implementation

  private func initializeCameraTimelineFetcher() async {
    guard let cameraTimelineFetcher = self.cameraTimelineFetcher else { return }

    let (periodsStream, onPrioritizedTimeChanged) =
      await cameraTimelineFetcher.fetchTimeline(
        startDate: self.currentTimelineDate ?? Date()
      )

    self.isTimelineLoading = true
    Task { [weak self] in
      var iterator = periodsStream.makeAsyncIterator()
      let firstPeriodList = await iterator.next()

      // Handle the initial emission. Using optional chaining avoids creating a strong self reference.
      if let firstPeriodList = firstPeriodList {
        self?.timelinePeriods = firstPeriodList
      }
      self?.isTimelineLoading = false

      // Monitor subsequent period list updates. Checking `self` weakly in each iteration
      // ensures that when the view model is deallocated, the loop breaks, the task terminates,
      // and we avoid a retain cycle / memory leak.
      while let nextPeriodList = await iterator.next() {
        guard let self = self else { break }
        self.timelinePeriods = nextPeriodList
      }
    }

    self.onPrioritizedTimeChanged = onPrioritizedTimeChanged
    self.onPrioritizedTimeChanged?(self.currentTimelineDate ?? Date())
  }

  public func timelineTimeDidChange(_ time: Date) {
    self.currentTimelineDate = time
    self.onPrioritizedTimeChanged?(time)
  }

  public func timelineStateDidChange(_ state: CameraTimelineState) {
    switch state {
    case .scrubbing:
      self.playerState = .scrubbing
      self.playbackStartTime = nil
    case .live:
      self.playerState = .live
      self.playbackStartTime = nil
      self.reconnectStream()
    case .stopped:
      guard let currentTimelineDate = self.currentTimelineDate else { return }

      let intersectingRecording = self.timelinePeriods.intersectingPeriods(
        in: currentTimelineDate...currentTimelineDate
      ).recording

      guard !intersectingRecording.isEmpty else {
        self.playerState = .noVideo(reason: Constants.PlaybackErrorReason.noRecordingAvailable)
        return
      }

      guard
        let urlTemplateString = self.cameraTimelineTrait?.attributes.hlsMasterPlaylistUrlTemplate,
        !urlTemplateString.isEmpty
      else {
        Logger().error("No HLS playlist template available on CameraTimelineTrait.")
        self.playerState = .noVideo(reason: Constants.PlaybackErrorReason.timelineURLNotAvailable)
        return
      }

      guard
        let url = self.buildHistoricalPlaybackURL(
          template: urlTemplateString,
          startTime: currentTimelineDate,
          duration: Constants.defaultPlaybackDuration
        )
      else {
        Logger().error("Failed to build a historical playback URL from the timeline template.")
        self.playerState = .noVideo(reason: Constants.PlaybackErrorReason.playbackURLBuildFailed)
        return
      }

      self.playbackStartTime = currentTimelineDate

      // The delegate callback is synchronous but the token fetch is not, so it runs in an
      // unstructured Task, which inherits this type's @MainActor isolation.
      Task { [weak self] in
        guard let self else { return }
        do {
          let (accessToken, _) = try await self.home.permissions.authorization()
          guard self.playbackStartTime == currentTimelineDate else { return }
          let headers = ["Authorization": "Bearer \(accessToken)"]
          self.player = nil
          self.playerState = .historicalPlayback(playbackURL: url, headers: headers)
        } catch {
          guard self.playbackStartTime == currentTimelineDate else { return }
          Logger().error("Failed to authorize historical playback: \(error)")
          self.playbackStartTime = nil
          self.playerState = .noVideo(reason: Constants.PlaybackErrorReason.authorizationFailed)
        }
      }
    }
  }

  public func onPlaybackTimeChanged(offset: TimeInterval) {
    guard let playbackStartTime = self.playbackStartTime else { return }
    let currentPlaybackDate = playbackStartTime.addingTimeInterval(offset)
    self.currentTimelineDate = currentPlaybackDate
  }

  private func buildHistoricalPlaybackURL(
    template: String,
    startTime: Date,
    duration: TimeInterval
  ) -> URL? {
    guard var components = URLComponents(string: template) else { return nil }

    let endTime = min(startTime.addingTimeInterval(duration), Date())
    guard endTime > startTime else {
      Logger().error("Historical playback window is invalid or in the future.")
      return nil
    }

    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

    components.queryItems =
      (components.queryItems ?? [])
      + [
        URLQueryItem(
          name: Constants.HLSQueryParam.startTime,
          value: formatter.string(from: startTime)
        ),
        URLQueryItem(
          name: Constants.HLSQueryParam.endTime,
          value: formatter.string(from: endTime)
        ),
        URLQueryItem(name: Constants.HLSQueryParam.includeInitSegment, value: "true"),
        // `types` is intentionally repeated: the manifest service treats each occurrence as one
        // requested stream, so video and audio must be listed separately.
        URLQueryItem(
          name: Constants.HLSQueryParam.mediaTypes,
          value: Constants.HLSMediaType.video.rawValue
        ),
        URLQueryItem(
          name: Constants.HLSQueryParam.mediaTypes,
          value: Constants.HLSMediaType.audio.rawValue
        ),
      ]

    // Deliberately unlogged: the path carries a stable device identifier and the query string
    // carries the recording window. A nil result is reported by the caller.
    return components.url
  }

}

enum CameraPlayerState: Equatable {
  case live
  case historicalPlayback(playbackURL: URL, headers: [String: String])
  case scrubbing
  case noVideo(reason: String?)
}

enum CameraUIState {
  case loading
  case live
  case off
  case disconnected
}
