import Foundation
import Testing
@testable import NotchHub

struct SystemNowPlayingTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func snapshot(title: String = "Song", elapsed: Double = 10, rate: Double = 1) -> SystemNowPlayingSnapshot {
        SystemNowPlayingSnapshot(title: title, elapsed: elapsed, timestamp: 1_000, duration: 200, rate: rate)
    }

    @Test func decodesAWatcherLine() {
        let line = Data(#"{"title":"Song","elapsed":10,"timestamp":1000,"duration":200,"rate":1}"#.utf8)
        #expect(SystemNowPlayingSnapshot.decode(line) == snapshot())
        #expect(SystemNowPlayingSnapshot.decode(Data("{}".utf8)) == nil)
    }

    @Test func extrapolatesWhilePlayingAndClampsToTheEnd() {
        #expect(snapshot().position(at: start.addingTimeInterval(5)) == 15)
        #expect(snapshot(rate: 0).position(at: start.addingTimeInterval(5)) == 10)
        #expect(snapshot().position(at: start.addingTimeInterval(500)) == 200)
    }

    @Test func refinesAWholeSecondReading() {
        let track = TrackFixture.make(.youtubeMusic, position: 12)
        #expect(abs(snapshot().refine(track, at: start.addingTimeInterval(2.6)).position - 12.6) < 0.001)
    }

    @Test func leavesTheReadingAloneWhenItDisagrees() {
        let track = TrackFixture.make(.youtubeMusic, position: 90)
        #expect(snapshot().refine(track, at: start).position == 90)
        #expect(snapshot(title: "Other", elapsed: 90.5).refine(track, at: start).position == 90)
    }

    @Test func splitsChunksIntoLines() {
        var buffer = LineBuffer()
        #expect(buffer.append(Data("one\ntw".utf8)) == [Data("one".utf8)])
        #expect(buffer.append(Data("o\n".utf8)) == [Data("two".utf8)])
    }
}
