import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample

/// Reads short stretches of a video's sound straight from the server, apart from the player, so nothing that's
/// playing is touched. The picture's data is skipped over, never decoded.
/// One reader per video. It keeps its connection, so only the first piece pays for opening the file.
actor SoundReader {
    struct Piece: Sendable {
        let start: Double
        let samples: [Float]
        /// The captions inside the file along this stretch, by the track's position in the file. They pass by on the
        /// way to the sound, so reading them costs nothing.
        var lines: [Int: [SubtitleCue]] = [:]
        static let rate = 16_000.0
        var length: Double { Double(samples.count) / Self.rate }
    }

    enum Trouble: Error { case cantOpen, noSound, stopped, tooBig, broken }

    /// Read by the video library while it waits on the network. Setting it ends whatever is going on.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var deadline = Date.distantFuture
        func stop() { lock.withLock { stopped = true } }
        func allow(_ seconds: Double) { lock.withLock { deadline = Date().addingTimeInterval(seconds) } }
        var isOver: Bool { lock.withLock { stopped || Date() > deadline } }
    }

    private let url: URL
    private let stop = Stop()
    private var file: UnsafeMutablePointer<AVFormatContext>?
    private var decoder: UnsafeMutablePointer<AVCodecContext>?
    private var stream: Int32 = -1
    /// The picture's stream in a file that can only be looked up by it.
    private var map: Int32 = -1
    /// Caption tracks in words, not pictures, and how each writes its lines.
    private var captionTracks: [Int32: AVCodecID] = [:]
    private(set) var bytesRead: Int64 = 0

    init(url: URL) { self.url = url }

    deinit {
        avcodec_free_context(&decoder)
        avformat_close_input(&file)
    }

    /// Ends a read that's going on, right away. The reader can't be used after it.
    nonisolated func cancel() { stop.stop() }

    /// The sound from `start` for `length` seconds, as one channel. Gives up after `patience` seconds or `most` bytes.
    func piece(at start: Double, length: Double, patience: Double = 20, most: Int64 = 60_000_000) throws -> Piece {
        stop.allow(patience)
        try open()
        guard let file, let decoder, let source = file.pointee.streams[Int(stream)] else { throw Trouble.cantOpen }
        let base = av_q2d(source.pointee.time_base)
        // Players count from the first picture, which isn't always at zero in the file.
        let zero = file.pointee.start_time > 0 ? Double(file.pointee.start_time) / Double(AV_TIME_BASE) : 0
        let from = max(0, start) + zero, to = from + length
        // An MKV's table of contents only lists the picture. Asked for a spot in the sound, it reads the whole file up to
        // there, gigabytes of a movie. So it's asked for the picture, and the sound is right behind it.
        let guide = map >= 0 ? map : stream
        let ticks = file.pointee.streams[Int(guide)].map { av_q2d($0.pointee.time_base) } ?? base
        let before = file.pointee.pb.pointee.bytes_read
        guard av_seek_frame(file, guide, Int64(from / ticks), AVSEEK_FLAG_BACKWARD) >= 0 else { throw stop.isOver ? Trouble.stopped : Trouble.broken }
        avcodec_flush_buffers(decoder)

        var packet = av_packet_alloc(), frame = av_frame_alloc()
        var resampler: OpaquePointer?
        defer { av_packet_free(&packet); av_frame_free(&frame); swr_free(&resampler) }
        guard let packet, let frame else { throw Trouble.broken }

        var samples: [Float] = []
        samples.reserveCapacity(Int(length * Piece.rate) + 4096)
        var began: Double?
        var lines: [Int: [SubtitleCue]] = [:]
        var finished = false
        while !finished {
            let read = av_read_frame(file, packet)
            bytesRead = file.pointee.pb.pointee.bytes_read
            if stop.isOver { throw Trouble.stopped }
            guard bytesRead - before <= most else { throw Trouble.tooBig }
            if read < 0 { break }
            defer { av_packet_unref(packet) }
            if let kind = captionTracks[packet.pointee.stream_index], let cue = Self.line(packet, kind, in: file, zero: zero) {
                lines[Int(packet.pointee.stream_index), default: []].append(cue)
            }
            guard packet.pointee.stream_index == stream else { continue }
            guard avcodec_send_packet(decoder, packet) >= 0 else { continue }
            while avcodec_receive_frame(decoder, frame) >= 0 {
                defer { av_frame_unref(frame) }
                let at = Double(frame.pointee.best_effort_timestamp) * base
                let frameLength = Double(frame.pointee.nb_samples) / Double(max(frame.pointee.sample_rate, 1))
                if at + frameLength <= from { continue }
                if at >= to { finished = true; break }
                if resampler == nil {
                    resampler = Self.resampler(for: frame)
                    guard resampler != nil else { throw Trouble.broken }
                }
                if began == nil { began = at }
                samples += Self.convert(frame, with: resampler!)
            }
        }
        guard let began, !samples.isEmpty else { throw Trouble.noSound }
        return Piece(start: began - zero, samples: samples, lines: lines)
    }

    /// Every line of the captions inside the file. In an MP4 that's a few small reads. An MKV has to be read from end to end.
    func allLines(patience: Double = 1800) throws -> [Int: [SubtitleCue]] {
        stop.allow(patience)
        try open()
        guard let file, let sound = file.pointee.streams[Int(stream)] else { throw Trouble.cantOpen }
        sound.pointee.discard = AVDISCARD_ALL
        defer { sound.pointee.discard = AVDISCARD_DEFAULT }
        let zero = file.pointee.start_time > 0 ? Double(file.pointee.start_time) / Double(AV_TIME_BASE) : 0
        guard av_seek_frame(file, -1, 0, AVSEEK_FLAG_BACKWARD) >= 0 else { throw Trouble.broken }
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        guard let packet else { throw Trouble.broken }
        var lines: [Int: [SubtitleCue]] = [:]
        while av_read_frame(file, packet) >= 0 {
            if let kind = captionTracks[packet.pointee.stream_index], let cue = Self.line(packet, kind, in: file, zero: zero) {
                lines[Int(packet.pointee.stream_index), default: []].append(cue)
            }
            av_packet_unref(packet)
        }
        guard !stop.isOver else { throw Trouble.stopped }
        return lines
    }

    private func open() throws {
        guard file == nil else { return }
        guard !stop.isOver else { throw Trouble.stopped }
        var context = avformat_alloc_context()
        context?.pointee.interrupt_callback = AVIOInterruptCB(callback: { box in
            Unmanaged<Stop>.fromOpaque(box!).takeUnretainedValue().isOver ? 1 : 0
        }, opaque: Unmanaged.passUnretained(stop).toOpaque())
        context?.pointee.probesize = 1_000_000
        context?.pointee.max_analyze_duration = Int64(AV_TIME_BASE)
        var options: OpaquePointer?
        defer { av_dict_free(&options) }
        if !url.isFileURL {
            // Skipping the picture's data in the same stream is far quicker than a new request for every bit of sound.
            av_dict_set(&options, "short_seek_size", "3000000", 0)
            av_dict_set(&options, "multiple_requests", "1", 0)
            // Plex sometimes hangs up partway through a big file. Pick up where it stopped.
            av_dict_set(&options, "reconnect", "1", 0)
            av_dict_set(&options, "reconnect_delay_max", "4", 0)
        }
        guard avformat_open_input(&context, url.isFileURL ? url.path : url.absoluteString, nil, &options) >= 0, let opened = context else {
            throw stop.isOver ? Trouble.stopped : Trouble.cantOpen
        }
        file = opened
        avformat_find_stream_info(opened, nil)
        var codec: UnsafePointer<AVCodec>?
        stream = av_find_best_stream(opened, AVMEDIA_TYPE_AUDIO, Self.english(in: opened), -1, &codec, 0)
        guard stream >= 0, let codec, let source = opened.pointee.streams[Int(stream)] else { throw Trouble.noSound }
        if let kind = opened.pointee.iformat?.pointee.name, String(cString: kind).contains("matroska") {
            map = av_find_best_stream(opened, AVMEDIA_TYPE_VIDEO, -1, stream, nil, 0)
        }
        for i in 0..<Int(opened.pointee.nb_streams) where i != Int(stream) {
            guard let other = opened.pointee.streams[i], let about = other.pointee.codecpar else { continue }
            if about.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE, Self.inWords.contains(about.pointee.codec_id) {
                captionTracks[Int32(i)] = about.pointee.codec_id
            } else {
                other.pointee.discard = AVDISCARD_ALL
            }
        }
        decoder = avcodec_alloc_context3(codec)
        guard let decoder, avcodec_parameters_to_context(decoder, source.pointee.codecpar) >= 0, avcodec_open2(decoder, codec, nil) >= 0 else { throw Trouble.broken }
    }

    private static let inWords: [AVCodecID] = [AV_CODEC_ID_SUBRIP, AV_CODEC_ID_TEXT, AV_CODEC_ID_MOV_TEXT, AV_CODEC_ID_ASS, AV_CODEC_ID_WEBVTT]

    /// One caption line as the file carries it.
    private static func line(_ packet: UnsafeMutablePointer<AVPacket>, _ kind: AVCodecID,
                             in file: UnsafeMutablePointer<AVFormatContext>, zero: Double) -> SubtitleCue? {
        guard let bytes = packet.pointee.data, packet.pointee.size > 0, let stream = file.pointee.streams[Int(packet.pointee.stream_index)] else { return nil }
        var data = Data(bytes: bytes, count: Int(packet.pointee.size))
        if kind == AV_CODEC_ID_MOV_TEXT {
            // Two bytes say how long the words are. Styling follows them.
            guard data.count > 2 else { return nil }
            data = Data(data.dropFirst(2).prefix(Int(data[0]) << 8 | Int(data[1])))
        }
        var text = String(decoding: data, as: UTF8.self)
        if kind == AV_CODEC_ID_ASS {
            // ReadOrder, layer, style, name, three margins and an effect come before the words.
            let fields = text.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return nil }
            text = fields[8].replacingOccurrences(of: "\\N", with: "\n")
        }
        text = SubtitleParser.stripTags(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = av_q2d(stream.pointee.time_base), start = Double(packet.pointee.pts) * base - zero
        guard !text.isEmpty else { return nil }
        return SubtitleCue(start: start, end: start + (packet.pointee.duration > 0 ? Double(packet.pointee.duration) * base : 3), text: text)
    }

    /// The first English track that isn't somebody talking about the movie. -1 leaves it to the file.
    private static func english(in file: UnsafeMutablePointer<AVFormatContext>) -> Int32 {
        func tag(_ stream: UnsafeMutablePointer<AVStream>, _ name: String) -> String {
            guard let entry = av_dict_get(stream.pointee.metadata, name, nil, 0) else { return "" }
            return String(cString: entry.pointee.value).lowercased()
        }
        for i in 0..<Int(file.pointee.nb_streams) {
            guard let stream = file.pointee.streams[i], stream.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO else { continue }
            if ["eng", "en"].contains(tag(stream, "language")), !tag(stream, "title").contains("comment") { return Int32(i) }
        }
        return -1
    }

    private static func resampler(for frame: UnsafeMutablePointer<AVFrame>) -> OpaquePointer? {
        var made: OpaquePointer?
        var mono = AVChannelLayout()
        av_channel_layout_default(&mono, 1)
        guard swr_alloc_set_opts2(&made, &mono, AV_SAMPLE_FMT_FLT, Int32(Piece.rate), &frame.pointee.ch_layout,
                                  AVSampleFormat(rawValue: frame.pointee.format), frame.pointee.sample_rate, 0, nil) >= 0,
              swr_init(made) >= 0 else { return nil }
        return made
    }

    private static func convert(_ frame: UnsafeMutablePointer<AVFrame>, with resampler: OpaquePointer) -> [Float] {
        let room = swr_get_out_samples(resampler, frame.pointee.nb_samples)
        guard room > 0 else { return [] }
        return [Float](unsafeUninitializedCapacity: Int(room)) { buffer, count in
            var out: UnsafeMutablePointer<UInt8>? = UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self)
            let input = UnsafeRawPointer(frame.pointee.extended_data)?.assumingMemoryBound(to: UnsafePointer<UInt8>?.self)
            count = Int(max(0, swr_convert(resampler, &out, room, input, frame.pointee.nb_samples)))
        }
    }
}
