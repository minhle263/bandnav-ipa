import Foundation
import AVFoundation
import MediaPlayer

final class NowPlayingBridge {
    static let shared = NowPlayingBridge()

    private var audioPlayer: AVAudioPlayer?
    private var isActive = false
    private var nextTarget: Any?
    private var prevTarget: Any?

    private init() {}

    func start(onNextCommand: @escaping () -> Void, onPreviousCommand: @escaping () -> Void) {
        guard !isActive else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            // Exclusive playback category (no mixWithOthers) lets iOS route metadata to Mi Band 8 Music Control.
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)

            let wavData = makeSilentWavData()
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            player.play()
            audioPlayer = player

            let commandCenter = MPRemoteCommandCenter.shared()
            clearCommandTargets()

            commandCenter.playCommand.isEnabled = true
            commandCenter.pauseCommand.isEnabled = true
            commandCenter.nextTrackCommand.isEnabled = true
            commandCenter.previousTrackCommand.isEnabled = true

            nextTarget = commandCenter.nextTrackCommand.addTarget { _ in
                onNextCommand()
                return .success
            }
            prevTarget = commandCenter.previousTrackCommand.addTarget { _ in
                onPreviousCommand()
                return .success
            }

            isActive = true
        } catch {
            isActive = false
        }
    }

    func update(title: String, artist: String, stepProgress: Double = 0.5) {
        guard isActive else { return }

        let clampedProgress = min(0.98, max(0.02, stepProgress))
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: "BandNav",
            MPMediaItemPropertyPlaybackDuration: 100.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clampedProgress * 100.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        isActive = false
        clearCommandTargets()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // Ignore deactivation errors if another audio app took over.
        }
    }

    private func clearCommandTargets() {
        let commandCenter = MPRemoteCommandCenter.shared()
        if let nextTarget {
            commandCenter.nextTrackCommand.removeTarget(nextTarget)
            self.nextTarget = nil
        }
        if let prevTarget {
            commandCenter.previousTrackCommand.removeTarget(prevTarget)
            self.prevTarget = nil
        }
    }

    /// Generates a 1-second 8kHz mono 16-bit PCM WAV buffer containing silence.
    private func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataSize: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let chunkSize: UInt32 = 36 + dataSize
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)

        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        data.append(littleEndianBytes(chunkSize))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.append(littleEndianBytes(UInt32(16))) // PCM subchunk size
        data.append(littleEndianBytes(UInt16(1)))  // AudioFormat = PCM
        data.append(littleEndianBytes(channels))
        data.append(littleEndianBytes(sampleRate))
        data.append(littleEndianBytes(byteRate))
        data.append(littleEndianBytes(blockAlign))
        data.append(littleEndianBytes(bitsPerSample))
        data.append("data".data(using: .ascii)!)
        data.append(littleEndianBytes(dataSize))
        data.append(Data(count: Int(dataSize)))
        return data
    }

    private func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
        var le = value.littleEndian
        return Data(bytes: &le, count: MemoryLayout<T>.size)
    }
}
