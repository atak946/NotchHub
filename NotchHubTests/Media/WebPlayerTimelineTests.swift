import Foundation
import JavaScriptCore
import Testing
@testable import NotchHub

/// Runs the real page scripts against a stub page. YouTube Music plays gapless: it appends the next song to the same
/// `<video>`, so the element's clock spans several songs and only the player bar knows the current one.
struct WebPlayerTimelineTests {
    /// Values measured in YouTube Music 15 seconds into the second song.
    private func page(bar: String = "{'aria-valuenow':'15','aria-valuemax':'180'}") throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var attributes=\(bar);
        var video={currentSrc:'blob:x',currentTime:177.8,duration:241.461361,paused:false,ended:false,volume:1,playbackRate:1};
        var progress={getAttribute:function(n){return attributes[n];}};
        var playerBar={getAttribute:function(){return null;},querySelector:function(s){return s==='#progress-bar'?progress:null;}};
        var navigator={mediaSession:{metadata:{title:'Be Alright',artist:'Ariana Grande',album:'',artwork:[]}}};
        var document={title:'',getElementById:function(){return null;},querySelectorAll:function(){return [];},
        querySelector:function(s){return s==='video'?video:(s==='ytmusic-player-bar'?playerBar:null);}};
        """)
        return context
    }

    private func read(_ source: MediaSource, in context: JSContext) throws -> NowPlaying {
        let line = try #require(context.evaluateScript(WebPlayerScripts.read(source))?.toString())
        return try #require(NowPlayingParser.parse(line, source: source))
    }

    @Test func musicReadsTheCurrentSongInsteadOfTheJoinedVideo() throws {
        let track = try read(.youtubeMusic, in: page())

        #expect(track.position == 15)
        #expect(track.duration == 180)
    }

    @Test func musicFallsBackToTheVideoWithoutAUsableBar() throws {
        let track = try read(.youtubeMusic, in: page(bar: "{}"))

        #expect(track.position == 177.8)
        #expect(track.duration == 241.461361)
    }

    @Test func youTubeKeepsReadingTheVideo() throws {
        #expect(try read(.youtube, in: page()).position == 177.8)
    }

    @Test func musicSeeksWithinTheCurrentSong() throws {
        let context = try page()
        context.evaluateScript(WebPlayerScripts.seek(to: 60, in: .youtubeMusic))

        let time = try #require(context.evaluateScript("video.currentTime")?.toDouble())
        #expect(abs(time - 222.8) < 0.001)
    }

    @Test func youTubeSeeksOnTheVideoClock() throws {
        let context = try page()
        context.evaluateScript(WebPlayerScripts.seek(to: 60, in: .youtube))

        #expect(context.evaluateScript("video.currentTime")?.toDouble() == 60)
    }
}
