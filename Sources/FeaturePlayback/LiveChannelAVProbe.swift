#if DEBUG
import AVFoundation
import CoreModels
import CoreVideo
import MediaToolbox
import UIKit

/// DEBUG-only probes for a playing Live TV channel, logged every 5 s as
/// `PLZXHAND LIVE_TV event=avProbe kind=<player|video|audio|mount> …`. They exist so a black or
/// silent channel can be told apart from a mis-mounted view without the screen in front of you.
///
/// - `kind=video`: mean luma (0–255) and variance of the frame the player is presenting now, read
///   through an `AVPlayerItemVideoOutput`, and whether the frame time advanced since the last probe.
///   AVFoundation has no presented-frame total, so `dropped` (the access log's count) and
///   `advanced` stand in for it.
/// - `kind=audio`: RMS (linear and dBFS) of the item's audio since the last probe, from an
///   `MTAudioProcessingTap`. `tap=none` means no audio track was loaded yet; `tap=failed` that the
///   tap could not be created; `samples=0` with `tap=installed` means the tap never ran (the route
///   gave AVFoundation no audio to process).
/// - `kind=player`: `AVPlayer` rate, volume, mute, time-control status, and the audio session's
///   output volume and route.
/// - `kind=mount`: one line per `VideoPresentationView` showing this engine.
///
/// The output and tap are attached to the item only while probing and removed when it stops. Nothing
/// here is compiled into Release.
@MainActor
final class LiveChannelAVProbe {
    static let interval: Duration = .seconds(5)

    private let meter = LiveChannelAudioMeter()
    private var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var tapState = TapState.none
    private var lastFrameTime: Double?

    private enum TapState: String { case none, installed, failed }

    /// Probes `engine` until cancelled, then detaches what it attached.
    static func run(engine: any LiveChannelEngine) async {
        let probe = LiveChannelAVProbe()
        let pane = String(UInt(bitPattern: ObjectIdentifier(engine).hashValue) & 0xFFFFFF, radix: 16)
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { break }
            guard HandoffDiagnostics.isEnabled else { continue }
            await probe.sample(engine: engine, pane: pane)
        }
        probe.detach()
    }

    private func emit(_ pane: String, _ kind: String, _ fields: String) {
        HandoffDiagnostics.emit("LIVE_TV event=avProbe kind=\(kind) pane=\(pane) \(fields)")
    }

    private func sample(engine: any LiveChannelEngine, pane: String) async {
        guard let player = engine.nowPlayingPlayer else {
            emit(pane, "player", "player=none route=\(engine.liveSnapshot.route.rawValue)")
            emitMounts(engine: engine, pane: pane)
            return
        }
        emitPlayer(player, pane: pane)
        if let current = player.currentItem {
            attach(to: current)
            await emitVideo(pane: pane)
            emitAudio(pane: pane)
        }
        emitMounts(engine: engine, pane: pane)
    }

    // MARK: Player and session

    private func emitPlayer(_ player: AVPlayer, pane: String) {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        emit(pane, "player",
             "rate=\(Self.number(Double(player.rate))) volume=\(Self.number(Double(player.volume)))"
                + " muted=\(player.isMuted) timeControl=\(player.timeControlStatus.rawValue)"
                + " item=\(player.currentItem?.status.rawValue ?? -1)"
                + " sessionVolume=\(Self.number(Double(session.outputVolume))) route=[\(route)]")
    }

    // MARK: Attach / detach

    private func attach(to current: AVPlayerItem) {
        if item !== current {
            detach()
            item = current
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            current.add(output)
            self.output = output
            lastFrameTime = nil
        }
        if tapState != .installed { installTap(on: current) }
    }

    func detach() {
        if let item {
            if let output { item.remove(output) }
            if tapState == .installed { item.audioMix = nil }
        }
        output = nil
        item = nil
        tapState = .none
    }

    private func installTap(on current: AVPlayerItem) {
        guard let track = current.tracks.compactMap(\.assetTrack).first(where: { $0.mediaType == .audio }) else {
            tapState = .none
            return
        }
        let retainedMeter = Unmanaged.passRetained(meter)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retainedMeter.toOpaque(),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<LiveChannelAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<LiveChannelAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().setFormat(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr
                else { return }
                Unmanaged<LiveChannelAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().accumulate(bufferList)
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            retainedMeter.release()
            tapState = .failed
            return
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        current.audioMix = mix
        tapState = .installed
    }

    // MARK: Video

    private func emitVideo(pane: String) async {
        guard let output else { return }
        var display = CMTime.zero
        var buffer: CVPixelBuffer?
        for _ in 0..<8 {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time) {
                buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &display)
                if buffer != nil { break }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let dropped = item?.accessLog()?.events.last?.numberOfDroppedVideoFrames ?? -1
        guard let buffer, let stats = Self.lumaStatistics(buffer) else {
            emit(pane, "video", "frame=none dropped=\(dropped)")
            return
        }
        let time = display.seconds
        let advanced = lastFrameTime.map { time > $0 + 0.001 }
        lastFrameTime = time
        emit(pane, "video",
             "luma=\(Self.number(stats.mean)) variance=\(Self.number(stats.variance))"
                + " size=\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
                + " frameTime=\(Self.number(time)) advanced=\(advanced.map(String.init) ?? "first")"
                + " dropped=\(dropped)")
    }

    /// Mean and variance of Rec.709 luma on a coarse grid of a BGRA buffer.
    static func lumaStatistics(_ buffer: CVPixelBuffer) -> (mean: Double, variance: Double)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return nil }
        let columnStep = max(1, width / 64), rowStep = max(1, height / 36)
        var sum = 0.0, sumSquares = 0.0, count = 0.0
        for y in stride(from: 0, to: height, by: rowStep) {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: width, by: columnStep) {
                let pixel = row + x * 4
                let luma = 0.0722 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.2126 * Double(pixel[2])
                sum += luma
                sumSquares += luma * luma
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let mean = sum / count
        return (mean, max(0, sumSquares / count - mean * mean))
    }

    // MARK: Audio

    private func emitAudio(pane: String) {
        let drained = meter.drain()
        let rms = drained.samples > 0 ? (drained.sumSquares / Double(drained.samples)).squareRoot() : 0
        let decibels = rms > 0 ? 20 * log10(rms) : -160
        emit(pane, "audio",
             "tap=\(tapState.rawValue) samples=\(drained.samples) rms=\(Self.number(rms, places: 5))"
                + " dBFS=\(Self.number(decibels)) silent=\(drained.samples == 0 || decibels < -80)")
    }

    // MARK: Mount

    private func emitMounts(engine: any LiveChannelEngine, pane: String) {
        let lines = LiveChannelMountRegistry.descriptions(for: engine)
        if lines.isEmpty { emit(pane, "mount", "views=0") }
        for line in lines { emit(pane, "mount", line) }
    }

    static func number(_ value: Double, places: Int = 3) -> String {
        value.isFinite ? String(format: "%.\(places)f", value) : "nan"
    }
}

/// Collects audio level from the audio thread; read and reset by the probe.
final class LiveChannelAudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var isFloat = true
    private var bitsPerChannel: UInt32 = 32
    private var sumSquares = 0.0
    private var samples = 0

    func setFormat(_ format: AudioStreamBasicDescription) {
        lock.lock()
        defer { lock.unlock() }
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        bitsPerChannel = format.mBitsPerChannel == 0 ? 32 : format.mBitsPerChannel
    }

    func accumulate(_ list: UnsafeMutablePointer<AudioBufferList>) {
        lock.lock()
        defer { lock.unlock() }
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            guard let data = buffer.mData else { continue }
            let bytes = Int(buffer.mDataByteSize)
            switch (isFloat, bitsPerChannel) {
            case (true, 32):
                let values = data.assumingMemoryBound(to: Float.self)
                for index in 0..<(bytes / 4) { sumSquares += Double(values[index] * values[index]) }
                samples += bytes / 4
            case (false, 16):
                let values = data.assumingMemoryBound(to: Int16.self)
                for index in 0..<(bytes / 2) {
                    let value = Double(values[index]) / 32_768
                    sumSquares += value * value
                }
                samples += bytes / 2
            case (false, 32):
                let values = data.assumingMemoryBound(to: Int32.self)
                for index in 0..<(bytes / 4) {
                    let value = Double(values[index]) / 2_147_483_648
                    sumSquares += value * value
                }
                samples += bytes / 4
            default:
                break
            }
        }
    }

    func drain() -> (sumSquares: Double, samples: Int) {
        lock.lock()
        defer { lock.unlock() }
        let result = (sumSquares, samples)
        sumSquares = 0
        samples = 0
        return result
    }
}

/// The live `VideoPresentationView`s, so the probe can report where a channel's picture is mounted.
@MainActor
enum LiveChannelMountRegistry {
    private struct Entry { weak var view: VideoPresentationView? }
    private static var entries: [Entry] = []

    static func register(_ view: VideoPresentationView) {
        entries.removeAll { $0.view == nil }
        if !entries.contains(where: { $0.view === view }) { entries.append(Entry(view: view)) }
    }

    static func descriptions(for engine: AnyObject) -> [String] {
        entries.compactMap { $0.view?.mountProbe(for: engine) }
    }
}
#endif
