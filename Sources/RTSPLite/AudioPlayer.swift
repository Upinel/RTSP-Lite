import AVFoundation
import CFFmpeg

/// Optional per-camera audio: FFmpeg decodes, AVAudioEngine plays.
/// Used from the stream's thread only. Never holds more than half a second of sound,
/// so a camera clock running fast cannot make it grow.
final class AudioPlayer {
    private var codec: UnsafeMutablePointer<AVCodecContext>?
    private var frame = av_frame_alloc()
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?

    private let lock = NSLock()
    private var queuedFrames = 0

    init?(parameters: UnsafePointer<AVCodecParameters>) {
        guard let decoder = avcodec_find_decoder(parameters.pointee.codec_id),
              let context = avcodec_alloc_context3(decoder) else { return nil }
        codec = context
        guard avcodec_parameters_to_context(context, parameters) >= 0,
              avcodec_open2(context, decoder, nil) >= 0 else { return nil }
        engine.attach(node)
    }

    deinit {
        engine.stop()
        avcodec_free_context(&codec)
        av_frame_free(&frame)
    }

    func decode(_ packet: UnsafePointer<AVPacket>) {
        guard avcodec_send_packet(codec, packet) >= 0 else { return }
        while avcodec_receive_frame(codec, frame) == 0 {
            play()
            av_frame_unref(frame)
        }
    }

    private func play() {
        guard let f = frame?.pointee, let planes = f.extended_data else { return }
        let channels = Int(f.ch_layout.nb_channels)
        let count = Int(f.nb_samples)
        let isFloat = f.format == AV_SAMPLE_FMT_FLTP.rawValue
            || (f.format == AV_SAMPLE_FMT_FLT.rawValue && channels == 1)
        guard isFloat, count > 0, (1...2).contains(channels) else { return }

        if format?.sampleRate != Double(f.sample_rate) || format?.channelCount != AVAudioChannelCount(channels) {
            guard let new = AVAudioFormat(standardFormatWithSampleRate: Double(f.sample_rate),
                                          channels: AVAudioChannelCount(channels)) else { return }
            engine.stop()
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: new)
            format = new
        }
        guard let format else { return }

        // Also restarts after the output device changes (headphones, sleep).
        if !engine.isRunning {
            lock.lock()
            queuedFrames = 0
            lock.unlock()
            guard (try? engine.start()) != nil else { return }
            node.play()
        }

        lock.lock()
        let backlog = queuedFrames
        if backlog <= Int(format.sampleRate) / 2 { queuedFrames += count }
        lock.unlock()
        guard backlog <= Int(format.sampleRate) / 2 else { return }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let out = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        for c in 0..<channels {
            guard let plane = planes[c] else { return }
            memcpy(out[c], plane, count * MemoryLayout<Float>.size)
        }
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queuedFrames = max(0, self.queuedFrames - count)
            self.lock.unlock()
        }
    }
}
