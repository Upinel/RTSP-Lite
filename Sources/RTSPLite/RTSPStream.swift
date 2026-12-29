import AVFoundation
import CFFmpeg
import Foundation

/// One camera connection: FFmpeg reads the RTSP stream, the compressed frames go
/// straight to the system's hardware decoder. Nothing is buffered. Audio is only
/// requested from the camera when enabled.
final class RTSPStream {
    enum State { case connecting, playing, failed(String) }

    private let url: String
    private let audio: Bool
    private let renderer: AVSampleBufferVideoRenderer
    private let onState: (State) -> Void

    private let lock = NSLock()
    private var stopped = false
    private var deadline = DispatchTime.distantFuture

    /// `onState` is called on the stream's own thread.
    init(url: String, audio: Bool, renderer: AVSampleBufferVideoRenderer, onState: @escaping (State) -> Void) {
        self.url = url
        self.audio = audio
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

    /// Polled by FFmpeg during blocking I/O: abort on stop or when the camera goes silent.
    private var shouldAbort: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped || DispatchTime.now() > deadline
    }

    private func arm(seconds: Int) {
        lock.lock()
        deadline = .now() + .seconds(seconds)
        lock.unlock()
    }

    private func run() {
        while !isStopped {
            onState(.connecting)
            let error = session()
            if isStopped { break }
            onState(.failed(error))
            for _ in 0..<30 where !isStopped { usleep(100_000) }
        }
        renderer.flush()
    }

    /// Plays until the connection fails; returns why.
    private func session() -> String {
        var ctx = avformat_alloc_context()
        guard ctx != nil else { return "out of memory" }
        ctx!.pointee.interrupt_callback = AVIOInterruptCB(
            callback: { opaque in
                Unmanaged<RTSPStream>.fromOpaque(opaque!).takeUnretainedValue().shouldAbort ? 1 : 0
            },
            opaque: Unmanaged.passUnretained(self).toOpaque())

        var options: OpaquePointer?
        av_dict_set(&options, "rtsp_transport", "tcp", 0)
        av_dict_set(&options, "allowed_media_types", audio ? "video+audio" : "video", 0)
        av_dict_set(&options, "timeout", "8000000", 0)
        // Local NVRs (UniFi Protect etc.) serve rtsps with a self-signed certificate.
        av_dict_set(&options, "tls_verify", "0", 0)

        arm(seconds: 15)
        let opened = avformat_open_input(&ctx, url, nil, &options)
        av_dict_free(&options)
        guard opened >= 0, let ctx else { return describe(opened) }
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
        guard let builder else { return "no H.264/H.265 video in stream" }

        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        guard let packet else { return "out of memory" }

        renderer.flush()
        var waitingForKeyframe = true
        var playing = false

        while true {
            arm(seconds: 10)
            let read = av_read_frame(ctx, packet)
            if read < 0 { return describe(read) }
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
                    onState(.playing)
                }
            }
        }
    }

    private func describe(_ code: Int32) -> String {
        if shouldAbort && !isStopped { return "timed out" }
        var buf = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buf, buf.count)
        return String(cString: buf)
    }
}
