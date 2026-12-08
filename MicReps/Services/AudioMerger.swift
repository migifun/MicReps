@preconcurrency import AVFAudio
import Foundation

/// 複数の音声を、短い無音を挟んで1つの CAF にまとめる。元のファイルには触れない。
enum AudioMerger {
    /// つなぎ目に入れる無音(秒)。文字起こしで、つなぎ目の前後が必ず別の文になる長さにする。
    static let gap = SentenceBuilder.longPause

    /// 戻り値は、それぞれの音声が始まる時刻。
    @concurrent
    static func merge(_ sources: [URL], to target: URL, freeSpace: Int64?) async throws -> [Double] {
        try? FileManager.default.removeItem(at: target)
        do {
            let files: [AVAudioFile]
            do { files = try sources.map { try AVAudioFile(forReading: $0) } } catch { throw AudioImporter.Failure.noAudio }
            let seconds = files.reduce(0) { $0 + Double($1.length) / $1.processingFormat.sampleRate }
            try AudioImporter.check(freeSpace, seconds: seconds + gap * Double(files.count - 1))

            let writer = try CaptureWriter(url: target)
            defer { writer.close() }
            var starts: [Double] = []
            for (index, file) in files.enumerated() {
                if index > 0 { writer.append(silence(seconds: gap)) }
                starts.append(writer.snapshot.duration)
                try AudioImporter.read(file, into: writer, onProgress: { _ in })
            }
            let result = writer.close()
            if let error = result.error { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: error]) }
            guard result.frames > 0 else { throw AudioImporter.Failure.noAudio }
            return starts
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private static func silence(seconds: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: CaptureWriter.sampleRate, channels: 1)!
        let count = AVAudioFrameCount(seconds * CaptureWriter.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        buffer.floatChannelData![0].update(repeating: 0, count: Int(count))
        return buffer
    }
}
