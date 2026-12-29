import Accelerate
import AVFoundation
import MediaToolbox

@_silgen_name("miru_glide_under_ceiling")
private func miruGlideUnderCeiling(_ room: UnsafeMutablePointer<Float>, _ channels: UnsafePointer<UnsafeMutablePointer<Float>>, _ channelCount: Int32,
                                   _ stride: Int32, _ count: Int32, _ scratch: UnsafeMutablePointer<Float>, _ from: Float, _ to: Float, _ rate: Float)

/// Evens out loud and quiet stretches on the device as the sound plays (for Apple's player;
/// mpv uses MiruLeveler.c, with the same rule). No extra data and nothing on the server.
///
/// A bang out of nowhere is held under a ceiling, sample by sample, shared with mpv's filter (MiruLeveler.c).
///
/// It listens to each short chunk of sound, works out how loud it is, and nudges the volume
/// toward one steady level: quickly down when something is too loud (an ad, an explosion),
/// slowly up when it's quiet, and not at all through silence.
enum VolumeLeveler {
    /// One mix covering every audio track, so it keeps working after an audio track change.
    static func audioMix(for tracks: [AVAssetTrack]) -> AVAudioMix? {
        let inputs = tracks.compactMap { track -> AVMutableAudioMixInputParameters? in
            guard let tap = makeTap() else { return nil }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            return parameters
        }
        guard !inputs.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputs
        return mix
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        let storage = Unmanaged.passRetained(LevelerState())
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: storage.toOpaque(),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in Unmanaged<LevelerState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, most, format in
                let state = Unmanaged<LevelerState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = format.pointee
                state.usable = f.mFormatID == kAudioFormatLinearPCM && (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32
                state.prepare(most: Int(most), rate: Float(f.mSampleRate))
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                let state = Unmanaged<LevelerState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard state.usable else { return }
                state.level(UnsafeMutableAudioBufferListPointer(bufferList))
            }
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr, let tap else {
            storage.release()
            return nil
        }
        return tap
    }
}

/// The leveler's memory between chunks. Touched only on the audio thread.
final class LevelerState {
    var usable = false
    private(set) var gain: Float = 1
    private var room: Float = 4
    #if DEBUG
    private var said = false
    #endif
    private var rate: Float = 48_000
    /// Made before the sound starts. The audio thread must never wait for memory.
    private var scratch: UnsafeMutableBufferPointer<Float>?
    private static let mostChannels = 16

    deinit { scratch?.deallocate() }

    func prepare(most: Int, rate: Float) {
        scratch?.deallocate()
        scratch = .allocate(capacity: max(most, 1) * 2)
        self.rate = rate
    }

    /// Aim for about -20 dB, between roughly -9 dB and +12 dB of change.
    static let target: Float = 0.1
    static let quietest: Float = 0.003
    static let range: ClosedRange<Float> = 0.35...4

    func level(_ buffers: UnsafeMutableAudioBufferListPointer) {
        var sum: Float = 0
        var count = 0
        for buffer in buffers {
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let length = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            var squares: Float = 0
            vDSP_svesq(samples, 1, &squares, vDSP_Length(length))
            sum += squares
            count += length
        }
        guard count > 0 else { return }
        let next = Self.nextGain(from: gain, loudness: sqrt(sum / Float(count)))
        #if DEBUG
        if !said {
            said = true
            let held = holdDown(buffers, to: next)
            NSLog("[sound] Apple's player: %d buffers of %d channels, %d samples, ceiling %@", buffers.count, Int(buffers.first?.mNumberChannels ?? 0), count, held ? "on" : "OFF")
            if held { gain = next; return }
        }
        #endif
        if holdDown(buffers, to: next) {
            gain = next
            return
        }
        for buffer in buffers {
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let length = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard length > 0 else { continue }
            // Glide from the old volume to the new one across the chunk, so there are no clicks.
            var start = gain
            var step = (next - gain) / Float(length)
            vDSP_vrampmul(samples, 1, &start, &step, samples, 1, vDSP_Length(length))
            var low: Float = -1
            var high: Float = 1
            vDSP_vclip(samples, 1, &low, &high, samples, 1, vDSP_Length(length))
        }
        gain = next
    }

    /// The glide with the ceiling over it. False when the sound isn't laid out in a way it knows.
    private func holdDown(_ buffers: UnsafeMutableAudioBufferListPointer, to next: Float) -> Bool {
        guard let scratch, let into = scratch.baseAddress, let first = buffers.first else { return false }
        let each = Int(first.mNumberChannels), channels = each * buffers.count
        guard each > 0, channels <= Self.mostChannels else { return false }
        let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size / each
        guard count > 0, count * 2 <= scratch.count,
              buffers.allSatisfy({ $0.mData != nil && $0.mNumberChannels == first.mNumberChannels && $0.mDataByteSize == first.mDataByteSize }) else { return false }
        withUnsafeTemporaryAllocation(of: UnsafeMutablePointer<Float>.self, capacity: channels) { list in
            var n = 0
            for buffer in buffers {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                for c in 0..<each { list.initializeElement(at: n, to: samples + c); n += 1 }
            }
            miruGlideUnderCeiling(&room, UnsafePointer(list.baseAddress!), Int32(channels), Int32(each), Int32(count), into, gain, next, rate)
        }
        return true
    }

    /// Down fast, up slow, and left alone through silence.
    static func nextGain(from gain: Float, loudness: Float) -> Float {
        guard loudness > quietest else { return gain }
        let wanted = min(max(target / loudness, range.lowerBound), range.upperBound)
        let speed: Float = wanted < gain ? 0.25 : 0.03
        return gain + (wanted - gain) * speed
    }
}
