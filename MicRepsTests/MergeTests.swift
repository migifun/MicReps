import AVFAudio
import Foundation
import Testing
@testable import MicReps

@MainActor
struct MergeTests {
    let paths: AppPaths
    let model: AppModel
    let capture = FakeCapture()
    let transcriber = FakeTranscriber()

    init() throws {
        paths = try makePaths()
        model = try AppModel(
            paths: paths, capture: capture, transcriber: transcriber, generator: FakeGenerator(), reviewer: FakeReviewer()
        )
    }

    private var store: RecordingStore { model.store }

    private func record(seconds: Double, continuing target: Recording? = nil) async throws -> Recording {
        await model.recorder.start(continuing: target)
        let recording = try #require(model.recorder.current)
        capture.onBuffer?(tone(seconds: seconds))
        await model.recorder.finish()?.value
        return recording
    }

    /// つなげる処理は裏で進むので、終わるまで待つ。
    private func waitForMerges() async {
        while model.isMerging { await Task.yield() }
        for task in store.finalizations.values { await task.value }
        await model.queue.waitUntilIdle()
    }

    private func visible() throws -> [Recording] {
        let hidden = try store.hiddenIDs()
        return try store.all().filter { $0.trashedAt == nil && !hidden.contains($0.id) }
    }

    @Test func 間を挟んでつなげ元の録音は残して一覧から隠す() async throws {
        let first = try await record(seconds: 2)
        let second = try await record(seconds: 1)
        await model.queue.waitUntilIdle()
        let firstFile = try Data(contentsOf: paths.audio(first))

        model.merge([first, second])
        await waitForMerges()

        let merged = try #require(try store.all().first { $0.isMerged })
        #expect(merged.state == .ready)
        #expect(merged.sourceIDs == [first.id, second.id])
        #expect(merged.title == first.title)
        #expect(merged.createdAt == first.createdAt)
        #expect(merged.segmentStarts.count == 2)
        #expect(abs(merged.seams[0] - (2 + AudioMerger.gap)) < 0.05)
        #expect(abs(merged.duration - (3 + AudioMerger.gap)) < 0.1)
        #expect(merged.transcriptState == .done)
        #expect(model.selection == merged.id)
        // 元の音声はそのまま。
        #expect(try Data(contentsOf: paths.audio(first)) == firstFile)
        #expect(exists(paths.audio(second)))
        #expect(try visible().map(\.id) == [merged.id])
    }

    @Test func つなぎを解除すると元の録音が一覧に戻る() async throws {
        let first = try await record(seconds: 1)
        let second = try await record(seconds: 1)
        model.merge([first, second])
        await waitForMerges()
        let merged = try #require(try store.all().first { $0.isMerged })

        model.moveToTrash(merged)
        #expect(Set(try visible().map(\.id)) == [first.id, second.id])
        model.restore(merged)
        #expect(try visible().map(\.id) == [merged.id])
    }

    @Test func つなげた録音をさらにつなげると元の録音に戻して置き換える() async throws {
        let a = try await record(seconds: 1)
        let b = try await record(seconds: 1)
        let c = try await record(seconds: 1)
        model.merge([a, b])
        await waitForMerges()
        let ab = try #require(try store.all().first { $0.isMerged })
        let abID = ab.id

        model.merge([ab, c])
        await waitForMerges()

        #expect(store.recording(abID) == nil)
        #expect(!exists(paths.m4a(abID)))
        let abc = try #require(try store.all().first { $0.isMerged })
        #expect(abc.sourceIDs == [a.id, b.id, c.id])
        #expect(abc.segmentStarts.count == 3)
        #expect(try visible().map(\.id) == [abc.id])
    }

    @Test func 続きを録音すると元の録音の後ろにつながる() async throws {
        let original = try await record(seconds: 2)
        await model.queue.waitUntilIdle()
        let calls = transcriber.calls.count

        let take = try await record(seconds: 1, continuing: original)
        #expect(take.title == "\(original.title)の続き")
        await waitForMerges()

        let merged = try #require(try store.all().first { $0.isMerged })
        #expect(merged.sourceIDs == [original.id, take.id])
        #expect(merged.title == original.title)
        #expect(take.continuationOf == nil)
        #expect(model.selection == merged.id)
        #expect(try visible().map(\.id) == [merged.id])
        // 続きの録音だけを文字起こしすることはしない。
        #expect(transcriber.calls.count == calls + 1)
        #expect(transcriber.calls.last == paths.audio(merged))

        // さらに続けると、元の録音3つをつなげた1本に置き換わる。
        let more = try await record(seconds: 1, continuing: merged)
        await waitForMerges()
        let all = try #require(try store.all().first { $0.isMerged })
        #expect(all.sourceIDs == [original.id, take.id, more.id])
        #expect(try visible().map(\.id) == [all.id])
    }

    @Test func つなげる先が消えていれば別の録音として残す() async throws {
        let original = try await record(seconds: 1)
        await model.recorder.start(continuing: original)
        capture.onBuffer?(tone(seconds: 1))
        model.moveToTrash(original)
        let take = try #require(model.recorder.current)
        await model.recorder.finish()?.value
        await waitForMerges()

        #expect(take.continuationOf == nil)
        #expect(try store.all().allSatisfy { !$0.isMerged })
        #expect(try visible().map(\.id) == [take.id])
        #expect(model.notices.contains { $0.contains("別の録音として残しました") })
    }

    @Test func つなげる前に落ちた続きの録音は次の起動でつなげる() async throws {
        let original = try await record(seconds: 1)
        let take = try store.createForRecording(continuing: original)
        let writer = try CaptureWriter(url: paths.caf(take.id))
        writer.append(tone(seconds: 1))
        writer.close()
        // 保存は終わったが、つなげる前に落ちたことにする。
        let onReady = store.onReady
        store.onReady = { _ in }
        await store.beginFinalizing(take).value
        store.onReady = onReady
        #expect(try visible().map(\.id) == [original.id])

        // 起動時の処理で拾い直す。
        model.launch()
        await waitForMerges()
        let merged = try #require(try store.all().first { $0.isMerged })
        #expect(merged.sourceIDs == [original.id, take.id])
        #expect(try visible().map(\.id) == [merged.id])
    }
}

struct SeamAnalysisTests {
    @Test func つなぎ目の無音は間にも雑音の基準にも数えない() {
        // 雑音0.4秒・声1.6秒・つなぎ目の無音3秒・声1.6秒・雑音0.4秒。
        let frames = VoiceFrames(
            level: Array(repeating: -60, count: 20) + Array(repeating: -30, count: 80)
                + Array(repeating: -120, count: 150) + Array(repeating: -30, count: 80) + Array(repeating: -60, count: 20),
            pitch: Array(repeating: 0, count: 350)
        )
        let sentences = [Sentence(start: 0.4, end: 2, text: "はい。"), Sentence(start: 5, end: 6.6, text: "いいえ。")]
        let plain = SpeakingAnalyzer.analyze(frames, sentences: sentences)
        #expect(plain.pauses.count == 1)
        #expect(plain.noiseFloor == -120)

        let merged = SpeakingAnalyzer.analyze(frames, sentences: sentences, seams: [5])
        #expect(merged.pauses.isEmpty)
        #expect(merged.noiseFloor == -60)
        #expect(abs(merged.speakingTime - 3.2) < 0.05)
    }
}
