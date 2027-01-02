import AVFoundation
import CFFmpeg
import Foundation

/// One camera connection: FFmpeg reads the RTSP stream, the compressed frames go
/// straight to the system's hardware decoder. Nothing is buffered. Audio is only
/// requested from the camera when enabled.
///
/// A camera may have backup addresses. The first address is the primary: when it
/// fails the next one is tried, and while a backup is playing the primary is
/// checked now and then so playback can return to it. Only one stream is ever
/// played at a time; a check is a short-lived second connection that is closed
/// as soon as it has seen one packet.
///
/// Plain `rtsp://` addresses are tried over UDP first and fall back to TCP when
/// UDP delivers nothing (FFmpeg always uses TCP for `rtsps://`).
final class RTSPStream {
    enum State {
        case connecting
        /// `source` is 0 for the primary address, 1... for a backup.
        case playing(source: Int)
        case failed(String)
    }

    private enum Outcome {
        case primaryIsBack
        case retryOverTCP
        case failed(String, played: Bool)
    }

    private let urls: [String]
    private let audio: Bool
    private let preferUDP: Bool
    /// Addresses where UDP delivered nothing but TCP then worked. Stream thread only.
    private var tcpOnlySources = Set<Int>()
    private let renderer: AVSampleBufferVideoRenderer
    private let onState: (State) -> Void

    // Everything below is shared between the stream thread, a primary check
    // thread and FFmpeg's interrupt callbacks, and is guarded by `lock`.
    private let lock = NSLock()
    private var stopped = false
    private var deadline = DispatchTime.distantFuture
    private var onBackup = false
    private var primaryIsBack = false
    private var checking = false
    private var checkDeadline = DispatchTime.distantFuture
    private var nextCheck = DispatchTime.distantFuture

    /// Seconds between primary checks; grows if the primary keeps dropping right after a return.
    private var checkInterval = RTSPStream.baseCheckInterval
    private static let baseCheckInterval = 30
    private static let firstCheckDelay = 10

    /// `urls[0]` is the primary address. `onState` is called on the stream's own thread.
    init(urls: [String], audio: Bool, preferUDP: Bool, renderer: AVSampleBufferVideoRenderer, onState: @escaping (State) -> Void) {
        self.urls = urls
        self.audio = audio
        self.preferUDP = preferUDP
        self.renderer = renderer
        self.onState = onState
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "rtsp"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func arm(seconds: Int) {
        lock.lock()
        deadline = .now() + .seconds(seconds)
        lock.unlock()
    }

    // MARK: Stream thread

    private func run() {
        var source = 0
        var failures = 0
        var lastReturn: DispatchTime?
        var forceTCP = false

        while !isStopped {
            var outcome = Outcome.failed("", played: false)
            // Drained per attempt so a camera that is down for days cannot pile anything up.
            autoreleasepool {
                onState(.connecting)
                outcome = session(source: source, forceTCP: forceTCP)
                if case .failed(let reason, _) = outcome, !isStopped { onState(.failed(reason)) }
            }
            if isStopped { break }
            forceTCP = false

            switch outcome {
            case .retryOverTCP:
                forceTCP = true  // same address again, at once
            case .primaryIsBack:
                source = 0
                failures = 0
                lastReturn = .now()
            case .failed(_, let played):
                if source == 0 {
                    // A primary that drops straight after we returned to it is flapping: check it less often.
                    let flapping = lastReturn.map { DispatchTime.now() < $0 + .seconds(60) } ?? false
                    checkInterval = flapping ? min(checkInterval * 2, 300) : RTSPStream.baseCheckInterval
                }
                if played { failures = 0 }
                failures += 1
                source = (source + 1) % urls.count
                // Move to the next address at once; pause only when every address has just failed.
                if failures >= urls.count {
                    for _ in 0..<30 where !isStopped { usleep(100_000) }
                }
            }
        }
        renderer.flush()
    }

    /// Plays `urls[source]` until it fails or, on a backup, until the primary is reachable again.
    private func session(source: Int, forceTCP: Bool) -> Outcome {
        let canUDP = preferUDP && urls[source].lowercased().hasPrefix("rtsp://")
        let useUDP = canUDP && !forceTCP && !tcpOnlySources.contains(source)
        lock.lock()
        onBackup = source > 0
        primaryIsBack = false
        let firstDelay = checkInterval > RTSPStream.baseCheckInterval ? checkInterval : RTSPStream.firstCheckDelay
        nextCheck = .now() + .seconds(firstDelay)
        lock.unlock()
        defer {
            lock.lock()
            onBackup = false
            lock.unlock()
        }

        arm(seconds: 15)
        let (opened, code) = open(urls[source], audio: audio, udp: useUDP, interrupt: RTSPStream.sessionInterrupt)
        guard let ctx = opened else { return useUDP ? .retryOverTCP : .failed(describe(code), played: false) }
        defer {
            var c: UnsafeMutablePointer<AVFormatContext>? = ctx
            avformat_close_input(&c)
        }

        var videoIndex: Int32 = -1
        var builder: SampleBuilder?
        var audioIndex: Int32 = -1
        var player: AudioPlayer?
        for i in 0..<Int(ctx.pointee.nb_streams) {
            guard let stream = ctx.pointee.streams[i], let par = stream.pointee.codecpar else { continue }
            let codec: SampleBuilder.Codec?
            switch par.pointee.codec_id {
            case AV_CODEC_ID_H264: codec = .h264
            case AV_CODEC_ID_HEVC: codec = .hevc
            default: codec = nil
            }
            if videoIndex < 0, par.pointee.codec_type == AVMEDIA_TYPE_VIDEO, let codec {
                videoIndex = Int32(i)
                let b = SampleBuilder(codec: codec)
                if let extra = par.pointee.extradata, par.pointee.extradata_size > 0 {
                    b.ingestParameterSets(extra, Int(par.pointee.extradata_size))
                }
                builder = b
            } else if audio, player == nil, par.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
                      let p = AudioPlayer(parameters: par) {
                audioIndex = Int32(i)
                player = p
            } else {
                stream.pointee.discard = AVDISCARD_ALL
            }
        }
        guard let builder else { return .failed("no H.264/H.265 video in stream", played: false) }

        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        guard let packet else { return .failed("out of memory", played: false) }

        renderer.flush()
        var waitingForKeyframe = true
        var playing = false
        var receiving = false

        while true {
            // UDP that is blocked on the way delivers nothing at all: give up on it sooner.
            arm(seconds: useUDP && !receiving ? 6 : 10)
            let read = av_read_frame(ctx, packet)
            if source > 0 && takePrimaryIsBack() { return .primaryIsBack }
            if read < 0 {
                if useUDP && !receiving && !isStopped { return .retryOverTCP }
                return .failed(describe(read), played: playing)
            }
            if !receiving {
                receiving = true
                // TCP worked right after UDP did not: stay on TCP for this address.
                if canUDP && forceTCP { tcpOnlySources.insert(source) }
            }
            if source > 0 { checkPrimaryIfDue() }

            // This loop runs for as long as the camera is up, so objects the system
            // frameworks autorelease per frame must be drained here or they pile up.
            autoreleasepool {
                defer { av_packet_unref(packet) }

                if packet.pointee.stream_index == audioIndex {
                    player?.decode(packet)
                    return
                }

                guard packet.pointee.stream_index == videoIndex,
                      let data = packet.pointee.data, packet.pointee.size > 0 else { return }

                if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                    renderer.flush()
                    waitingForKeyframe = true
                }
                guard let (sample, isKey) = builder.makeSample(data, Int(packet.pointee.size)) else { return }
                if waitingForKeyframe && !isKey { return }
                waitingForKeyframe = false
                renderer.enqueue(sample)
                if !playing {
                    playing = true
                    onState(.playing(source: source))
                }
            }
        }
    }

    // MARK: Returning to the primary

    private func takePrimaryIsBack() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return primaryIsBack
    }

    /// Called per packet while a backup plays: starts a primary check when one is due.
    private func checkPrimaryIfDue() {
        lock.lock()
        let due = !checking && DispatchTime.now() > nextCheck
        if due {
            checking = true
            checkDeadline = .now() + .seconds(8)
        }
        lock.unlock()
        guard due else { return }

        let thread = Thread { [self] in
            let alive = primaryDelivers()
            lock.lock()
            checking = false
            nextCheck = .now() + .seconds(checkInterval)
            if alive && onBackup && !stopped { primaryIsBack = true }
            lock.unlock()
        }
        thread.name = "rtsp-check"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// True if the primary connects and actually sends data within the check's deadline.
    private func primaryDelivers() -> Bool {
        let (opened, _) = open(urls[0], audio: false, udp: false, interrupt: RTSPStream.checkInterrupt)
        guard let ctx = opened else { return false }
        defer {
            var c: UnsafeMutablePointer<AVFormatContext>? = ctx
            avformat_close_input(&c)
        }
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        return packet != nil && av_read_frame(ctx, packet) >= 0
    }

    // MARK: FFmpeg

    /// Polled by FFmpeg during the playing connection's blocking I/O: abort on stop,
    /// when the camera goes silent, or when a backup should give way to the primary.
    private static let sessionInterrupt: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { opaque in
        let s = Unmanaged<RTSPStream>.fromOpaque(opaque!).takeUnretainedValue()
        s.lock.lock()
        defer { s.lock.unlock() }
        return s.stopped || s.primaryIsBack || DispatchTime.now() > s.deadline ? 1 : 0
    }

    /// Same, for a primary check's connection.
    private static let checkInterrupt: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { opaque in
        let s = Unmanaged<RTSPStream>.fromOpaque(opaque!).takeUnretainedValue()
        s.lock.lock()
        defer { s.lock.unlock() }
        return s.stopped || DispatchTime.now() > s.checkDeadline ? 1 : 0
    }

    private func open(
        _ url: String, audio: Bool, udp: Bool, interrupt: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Int32
    ) -> (UnsafeMutablePointer<AVFormatContext>?, Int32) {
        var ctx = avformat_alloc_context()
        guard ctx != nil else { return (nil, -1) }
        ctx!.pointee.interrupt_callback = AVIOInterruptCB(
            callback: interrupt, opaque: Unmanaged.passUnretained(self).toOpaque())

        var options: OpaquePointer?
        av_dict_set(&options, "rtsp_transport", udp ? "udp" : "tcp", 0)
        av_dict_set(&options, "allowed_media_types", audio ? "video+audio" : "video", 0)
        av_dict_set(&options, "timeout", "8000000", 0)
        // Local NVRs (UniFi Protect etc.) serve rtsps with a self-signed certificate.
        av_dict_set(&options, "tls_verify", "0", 0)

        let code = avformat_open_input(&ctx, url, nil, &options)
        av_dict_free(&options)
        return code >= 0 ? (ctx, code) : (nil, code)
    }

    private func describe(_ code: Int32) -> String {
        lock.lock()
        let timedOut = !stopped && DispatchTime.now() > deadline
        lock.unlock()
        if timedOut { return "timed out" }
        var buf = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buf, buf.count)
        return String(cString: buf)
    }
}
