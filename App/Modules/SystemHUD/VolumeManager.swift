import Foundation
import CoreAudio
import AudioToolbox
import Combine
import AppKit

struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let icon: String
}

@MainActor
final class VolumeManager: ObservableObject {
    static let shared = VolumeManager()
    var onVolumeChanged: (() -> Void)?

    @Published var volume: Float = 0
    @Published private(set) var volumeAvailable = false
    @Published private(set) var muteAvailable = false
    var volumeText: String { volumeAvailable ? "\(volumePercentage)%" : "—" }
    @Published var isMuted: Bool = false
    @Published private(set) var outputDeviceName: String?
    var outputDisplayName: String { outputDeviceName ?? L10n.text("Unknown") }
    @Published private(set) var canSetVolume = false
    @Published private(set) var canMute = false
    @Published private(set) var outputDevices: [AudioOutputDevice] = []
    var selectedOutputDeviceID: AudioDeviceID { defaultDeviceID }
    @Published private(set) var controlError: String?

    private var isEnabled = false
    private var lifecycleGeneration = UUID()
    private var defaultDeviceID: AudioDeviceID = 0
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var outputsListenerBlock: AudioObjectPropertyListenerBlock?
    private init() {}

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        if enabled {
            setupDefaultDevice()
            updateVolume()
            updateMuteState()
            updateDeviceName()
            startMonitoring()
        } else {
            onVolumeChanged = nil
            outputDevices = []
            stopMonitoring()
        }
    }

    private func stopMonitoring() {
        var volumeAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var deviceAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if let block = volumeListenerBlock { AudioObjectRemovePropertyListenerBlock(defaultDeviceID, &volumeAddress, DispatchQueue.main, block) }
        if let block = muteListenerBlock { AudioObjectRemovePropertyListenerBlock(defaultDeviceID, &muteAddress, DispatchQueue.main, block) }
        if let block = deviceListenerBlock { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, DispatchQueue.main, block) }
        if let block = outputsListenerBlock {
            deviceAddress.mSelector = kAudioHardwarePropertyDevices
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, .main, block)
        }
        outputsListenerBlock = nil
        volumeListenerBlock = nil
        muteListenerBlock = nil
        deviceListenerBlock = nil
    }

    // MARK: - Setup

    private func setupDefaultDevice() {
        defaultDeviceID = 0
        volumeAvailable = false
        muteAvailable = false
        volume = 0
        isMuted = false
        outputDeviceName = nil
        canSetVolume = false
        canMute = false
        controlError = nil
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        )

        if status == noErr {
            defaultDeviceID = deviceID
            var volumeAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var settable: DarwinBoolean = false
            canSetVolume = AudioObjectIsPropertySettable(deviceID, &volumeAddress, &settable) == noErr && settable.boolValue
            var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            canMute = AudioObjectIsPropertySettable(deviceID, &muteAddress, &settable) == noErr && settable.boolValue
        }
        refreshOutputDevices()
    }

    // MARK: - Monitoring

    private func startMonitoring() {
        let generation = lifecycleGeneration
        // Listen for volume changes
        var volumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let volumeBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                self.updateVolume()
                self.onVolumeChanged?()
            }
        }
        volumeListenerBlock = volumeBlock

        AudioObjectAddPropertyListenerBlock(
            defaultDeviceID, &volumeAddress,
            DispatchQueue.main, volumeBlock
        )

        // Listen for mute changes
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let muteBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                self.updateMuteState()
                self.onVolumeChanged?()
            }
        }
        muteListenerBlock = muteBlock

        AudioObjectAddPropertyListenerBlock(
            defaultDeviceID, &muteAddress,
            DispatchQueue.main, muteBlock
        )

        // Listen for default device changes
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let deviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                self.stopMonitoring()
                self.lifecycleGeneration = UUID()
                self.setupDefaultDevice()
                self.updateVolume()
                self.updateMuteState()
                self.updateDeviceName()
                self.startMonitoring()
            }
        }
        deviceListenerBlock = deviceBlock

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            DispatchQueue.main, deviceBlock
        )

        // Adding an output does not necessarily change the default device.
        deviceAddress.mSelector = kAudioHardwarePropertyDevices
        let outputsBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                self.refreshOutputDevices()
            }
        }
        outputsListenerBlock = outputsBlock
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, .main, outputsBlock)
    }

    // MARK: - State Updates

    private func updateVolume() {
        let value = readVolume()
        volumeAvailable = value != nil
        if let value { volume = value }
    }

    private func readVolume() -> Float? {
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            defaultDeviceID, &address, 0, nil, &size, &vol
        )

        if status == noErr, vol.isFinite {
            return max(0, min(1, vol))
        }
        return nil
    }

    private func updateMuteState() {
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            defaultDeviceID, &address, 0, nil, &size, &muted
        )

        muteAvailable = status == noErr
        isMuted = muteAvailable && muted != 0
    }

    private func updateDeviceName() {
        // Core Audio writes a retained CFStringRef into an untyped output buffer.
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            defaultDeviceID, &address, 0, nil, &size, &name
        )

        guard status == noErr, let name else {
            outputDeviceName = nil
            return
        }
        let value = name.takeRetainedValue() as String
        outputDeviceName = value.isEmpty ? nil : value
    }

    // MARK: - Volume Control

    func refreshOutputDevices() {
        guard isEnabled else { return }
        outputDevices = Self.availableOutputs()
    }

    static func availableOutputs() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes { AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { return [] }
        return ids.compactMap { id -> AudioOutputDevice? in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceNameCFString, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &name) == noErr, let name else { return nil }
            var transport: UInt32 = 0
            var transportSize = UInt32(MemoryLayout<UInt32>.size)
            var transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectGetPropertyData(id, &transportAddress, 0, nil, &transportSize, &transport)
            let icon: String
            switch transport {
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: icon = "headphones"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: icon = "display"
            case kAudioDeviceTransportTypeAirPlay: icon = "airplayaudio"
            default: icon = "speaker.wave.2"
            }
            let label = name.takeRetainedValue() as String
            return AudioOutputDevice(id: id, uid: uid(for: id) ?? "", name: label, icon: icon)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func uid(for id: AudioDeviceID) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// The menu uses transient CoreAudio IDs. Rules persist a UID and re-check
    /// the actual default device immediately before reading or writing.
    func currentOutput() -> AutomationOutput? {
        guard isEnabled, defaultDeviceID != 0 else { return nil }
        var actual = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &actual) == noErr,
              actual == defaultDeviceID, let uid = Self.uid(for: actual) else { return nil }
        return AutomationOutput(uid: uid, volume: readVolume(), writable: canSetVolume)
    }

    func selectOutputDevice(_ device: AudioOutputDevice) {
        guard isEnabled else { return }
        guard !device.uid.isEmpty, Self.uid(for: device.id) == device.uid,
              outputDevices.contains(where: { $0.id == device.id && $0.uid == device.uid }) else {
            controlError = L10n.text("Output device change failed.")
            refreshOutputDevices()
            return
        }
        var target = device.id
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &target)
        guard status == noErr else { controlError = L10n.text("Output device change failed."); return }
        stopMonitoring()
        lifecycleGeneration = UUID()
        setupDefaultDevice()
        updateVolume()
        updateMuteState()
        updateDeviceName()
        startMonitoring()
    }

    func setVolume(_ newVolume: Float) {
        guard isEnabled, canSetVolume, newVolume.isFinite else { return }
        var vol = max(0, min(1, newVolume))
        let size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(
            defaultDeviceID, &address, 0, nil, size, &vol
        )
        controlError = status == noErr ? nil : L10n.text("Volume change failed.")
        updateVolume()
    }

    func toggleMute() {
        guard isEnabled, canMute, muteAvailable else { return }
        var muted: UInt32 = isMuted ? 0 : 1
        let size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(
            defaultDeviceID, &address, 0, nil, size, &muted
        )
        controlError = status == noErr ? nil : L10n.text("Mute change failed.")
        updateMuteState()
    }

    var volumeIconName: String {
        if isMuted || (volumeAvailable && volume == 0) {
            return "speaker.slash.fill"
        } else if !volumeAvailable {
            return "speaker.badge.exclamationmark"
        } else if volume < 0.33 {
            return "speaker.wave.1.fill"
        } else if volume < 0.66 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    var volumePercentage: Int {
        Int(volume * 100)
    }
}
