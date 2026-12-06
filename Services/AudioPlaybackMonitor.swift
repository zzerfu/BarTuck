import CoreAudio
import Foundation

/// Event-driven monitor that observes CoreAudio output device activity without polling.
@MainActor
final class AudioPlaybackMonitor {
    var onPlaybackStateChanged: ((Bool) -> Void)?
    private(set) var isPlaying = false

    private let listenerQueue = DispatchQueue(label: "com.bartuck.audio-monitor")
    private var isStarted = false
    private var monitoredDeviceIDs: [AudioDeviceID] = []
    private var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]

    isolated deinit {
        stop()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        var devicesAddress = Self.hardwareDevicesAddress()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncDevicesAndState(notify: true)
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            listenerQueue,
            block
        )
        if status == noErr {
            hardwareListenerBlock = block
        }

        syncDevicesAndState(notify: false)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        if let hardwareListenerBlock {
            var devicesAddress = Self.hardwareDevicesAddress()
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                listenerQueue,
                hardwareListenerBlock
            )
            self.hardwareListenerBlock = nil
        }

        removeAllDeviceListeners()
    }

    private func syncDevicesAndState(notify: Bool) {
        guard isStarted else { return }
        let outputDevices = Self.outputDeviceIDs()

        let currentSet = Set(outputDevices)
        for deviceID in monitoredDeviceIDs where !currentSet.contains(deviceID) {
            removeDeviceListener(for: deviceID)
        }

        let monitoredSet = Set(monitoredDeviceIDs)
        for deviceID in outputDevices where !monitoredSet.contains(deviceID) {
            addDeviceListener(for: deviceID)
        }

        monitoredDeviceIDs = outputDevices
        refreshPlaybackState(notify: notify)
    }

    private func addDeviceListener(for deviceID: AudioDeviceID) {
        var runningAddress = Self.runningAddress()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshPlaybackState(notify: true)
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            deviceID,
            &runningAddress,
            listenerQueue,
            block
        )
        if status == noErr {
            deviceListenerBlocks[deviceID] = block
        }
    }

    private func removeDeviceListener(for deviceID: AudioDeviceID) {
        guard let block = deviceListenerBlocks.removeValue(forKey: deviceID) else { return }
        var runningAddress = Self.runningAddress()
        AudioObjectRemovePropertyListenerBlock(
            deviceID,
            &runningAddress,
            listenerQueue,
            block
        )
    }

    private func removeAllDeviceListeners() {
        let deviceIDs = monitoredDeviceIDs
        monitoredDeviceIDs = []
        for deviceID in deviceIDs {
            removeDeviceListener(for: deviceID)
        }
        deviceListenerBlocks.removeAll()
    }

    private func refreshPlaybackState(notify: Bool) {
        guard isStarted else { return }
        let running = monitoredDeviceIDs.contains { Self.isDeviceRunning($0) }
        guard running != isPlaying else { return }
        isPlaying = running
        if notify {
            onPlaybackStateChanged?(running)
        }
    }

    private static func hardwareDevicesAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func runningAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func outputDeviceIDs() -> [AudioDeviceID] {
        var address = hardwareDevicesAddress()
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &devices
        ) == noErr else {
            return []
        }

        return devices.filter { hasOutputStreams($0) }
    }

    private static func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func isDeviceRunning(_ deviceID: AudioDeviceID) -> Bool {
        var address = runningAddress()
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }
}
