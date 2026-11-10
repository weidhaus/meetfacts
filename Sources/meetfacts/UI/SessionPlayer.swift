import AVFoundation
import SwiftUI

/// Playback for one session's two tracks.
///
/// Two `AVAudioPlayer`s rather than one mixed file. The tracks are recorded
/// separately and stay that way on disk — mixing them down to play would mean
/// writing a third copy of every meeting — so they are started against a
/// shared device time instead. That is exactly what `play(atTime:)` is for:
/// both players already run on the same output clock, and seeking each and
/// calling `play()` in turn lets the second drift by however long the first
/// took to start.
@MainActor
final class SessionPlayer: ObservableObject {
    /// The longer of the two tracks. They start together and stop together,
    /// but a tap that was torn down early leaves one short.
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var playing = false
    /// Seconds into the recording. Written by the tick, and by seeking.
    @Published private(set) var time: TimeInterval = 0
    /// Per-track listening. One voice at a time is the whole reason the
    /// tracks are separate, so it belongs in the transport rather than in a
    /// menu somewhere.
    @Published var youOn = true { didSet { applyVolume() } }
    @Published var themOn = true { didSet { applyVolume() } }
    @Published private(set) var trouble: String?

    private var you: AVAudioPlayer?
    private var them: AVAudioPlayer?
    private var ticker: Timer?
    /// The session whose audio is open, and its track files as they were
    /// when they were opened.
    private(set) var dir: URL?
    private var stamp: [TrackStamp] = []

    /// Where playback is this instant, read from the track that is running
    /// rather than from `time`, which the ticker moves four times a second:
    /// for the scrubber, which is redrawn every frame while it plays.
    var now: TimeInterval { players.first(where: \.isPlaying)?.currentTime ?? time }

    var hasYou: Bool { you != nil }
    var hasThem: Bool { them != nil }
    var isEmpty: Bool { you == nil && them == nil }

    /// Open a session's audio. Safe to call for a session that has none —
    /// a recording whose tracks were moved or never written still opens in
    /// the window, it just has nothing to play.
    func load(_ dir: URL) {
        // Let go of by a closed window (`release`): back where it was.
        let resume = dir == self.dir && isEmpty ? time : 0
        stop()
        self.dir = dir
        stamp = Self.stamp(of: dir)
        trouble = nil
        you = open(dir.appendingPathComponent("mic.caf"))
        them = open(dir.appendingPathComponent("system.caf"))
        // A damaged file can report NaN or infinity, and either one reaching
        // the scrubber's Slider crashes it.
        let longest = max(you?.duration ?? 0, them?.duration ?? 0)
        // Nor a length no recording has (`recordedLength`): a 1e-12 Hz
        // header makes one, and the clock's Int() traps on it.
        duration = SessionStore.recordedLength(longest) ?? 0
        applyVolume()
        if resume > 0 { seek(to: resume) }
    }

    /// Open a session's audio unless it is the one already open, which keeps
    /// its place: the window closing and opening again is not a reason to
    /// start the recording over. The same folder with different files is
    /// different audio, though — a session selected while it was still
    /// recording has its tracks replaced when it finishes — so that reloads.
    func open(_ dir: URL) {
        guard dir != self.dir || Self.stamp(of: dir) != stamp else { return }
        load(dir)
    }

    /// One track file as found on disk; nil fields when it is not there.
    struct TrackStamp: Equatable {
        let modified: Date?
        let size: Int?
    }

    nonisolated static func stamp(of dir: URL) -> [TrackStamp] {
        ["mic.caf", "system.caf"].map { name in
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: dir.appendingPathComponent(name).path)
            return TrackStamp(
                modified: attributes?[.modificationDate] as? Date,
                size: (attributes?[.size] as? NSNumber)?.intValue)
        }
    }

    func toggle() {
        if playing {
            pause()
            return
        }
        // Pressing play at the end starts it again rather than doing nothing.
        if time >= duration - 0.05 { time = 0 }
        play()
    }

    /// Jump to a point — the scrubber, the skip buttons, or a timestamp in
    /// the transcript.
    func seek(to seconds: TimeInterval) {
        time = max(0, min(seconds, duration))
        guard playing else {
            for player in players { player.currentTime = min(time, player.duration) }
            return
        }
        // Restart both from the new position, so they stay in step.
        play()
    }

    func seek(toMs milliseconds: Int) { seek(to: Double(milliseconds) / 1000) }

    func skip(_ delta: TimeInterval) { seek(to: time + delta) }

    func pause() {
        for player in players { player.pause() }
        playing = false
        stopTicking()
    }

    /// Close the track files and keep the session and the place: a closed
    /// window held them open, and the drive they were on would not eject.
    /// The next `open` of the session opens them again where it was.
    func release() {
        pause()
        you = nil
        them = nil
        stamp = []
    }

    func stop() {
        pause()
        dir = nil
        stamp = []
        you = nil
        them = nil
        duration = 0
        time = 0
    }

    // MARK: -

    private var players: [AVAudioPlayer] { [you, them].compactMap { $0 } }

    private func open(_ url: URL) -> AVAudioPlayer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let player = try? AVAudioPlayer(contentsOf: url) else {
            trouble = "\(url.lastPathComponent) could not be played"
            return nil
        }
        player.prepareToPlay()
        return player
    }

    private func play() {
        guard let reference = players.first else { return }
        // One start time for both, read once. `deviceCurrentTime` is the
        // output device's clock, which is the clock they share.
        let start = reference.deviceCurrentTime + 0.06
        for player in players {
            player.currentTime = min(time, player.duration)
            player.play(atTime: start)
        }
        playing = true
        startTicking()
    }

    /// Silence rather than pause, so a muted track stays in step with the one
    /// you are listening to and unmuting lands where you already are.
    private func applyVolume() {
        you?.volume = youOn ? 1 : 0
        them?.volume = themOn ? 1 : 0
    }

    private func startTicking() {
        stopTicking()
        // Four a second: enough for a moving playhead, few enough that a
        // meeting playing in the background is not a wakeup source.
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        // Follow whichever track is still running. The shorter one stops
        // first, and following that one would freeze the playhead mid-meeting.
        if let running = players.first(where: { $0.isPlaying }) {
            time = running.currentTime
        } else {
            time = duration
            playing = false
            stopTicking()
        }
    }
}

/// The transport, under the session's title.
///
/// A raised strip on the reading surface, lifted by one soft shadow rather
/// than outlined by a hairline: it is a control sitting on the document, not
/// a box drawn round part of it. It disappears entirely when there is nothing
/// to play — an empty transport is a control that teaches you it does not
/// work — and settles in and out on a spring with no overshoot, or simply
/// appears with Reduce Motion.
struct PlayerBar: View {
    @ObservedObject var player: SessionPlayer
    /// The session this page is for. The player follows the selection
    /// before the pages crossfade (`SessionsModel.selection`), so a page on
    /// its way out finds another session's audio open: it keeps the room
    /// its bar had, empty, rather than showing the other session's times or
    /// dropping out and sliding the page under the fade.
    let dir: URL
    @State private var hadBar = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Non-nil while the scrubber is being dragged. The player is left alone
    /// until the drag ends: seeking on every frame restarts both tracks
    /// dozens of times and stutters.
    @State private var scrub: Double?

    var body: some View {
        let mine = player.dir == dir
        VStack(spacing: 0) {
            // One branch, so the bar on its way out stays the same view and
            // only fades: two branches swapped it for another in its place.
            if (mine && !player.isEmpty) || (!mine && hadBar) {
                bar.opacity(mine ? 1 : 0)
                    .allowsHitTesting(mine)
                    .accessibilityHidden(!mine)
                    .transition(.opacity)
            }
        }
        .animation(Motion.spring(reduceMotion), value: player.duration)
        .onChange(of: mine && !player.isEmpty, initial: true) { _, shown in if mine { hadBar = shown } }
    }

    private var bar: some View {
            VStack(alignment: .leading, spacing: Studio.Space.xs) {
                HStack(spacing: Studio.Space.m) {
                    transport
                    elapsed
                    scrubber
                    total
                    if player.hasYou && player.hasThem { tracks }
                }
                if let trouble = player.trouble {
                    Label(trouble, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                }
            }
            .padding(.horizontal, Studio.Space.m)
            .padding(.vertical, Studio.Space.s)
            .floatingSurface()
            .readingColumn()
            .padding(.bottom, Studio.Space.m)
    }

    private var transport: some View {
        HStack(spacing: Studio.Space.xs) {
            button("gobackward.15", "Back 15 seconds", key: "⌘←") { player.skip(-15) }
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Studio.accentInk)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(player.playing ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(player.playing ? "Pause" : "Play")
            button("goforward.15", "Forward 15 seconds", key: "⌘→") { player.skip(15) }
        }
    }

    private func button(_ symbol: String, _ label: String, key: String, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(label) (\(key))")
        .accessibilityLabel(label)
    }

    /// Redrawn while it plays, from where the audio actually is: moved by
    /// the four-a-second ticker, the knob jumped twenty points a step on a
    /// short recording. Every frame for a short one, and a 4000th of the
    /// length for a long one, a fraction of a point a step, rather than 60
    /// redraws a second for an hour. Paused, the timeline stops.
    private var scrubber: some View {
        TimelineView(.animation(
            minimumInterval: max(1.0 / 60, player.duration / 4000), paused: !player.playing || scrub != nil)
        ) { _ in slider }
    }

    private var slider: some View {
        Slider(
            value: Binding(get: { scrub ?? player.now }, set: { scrub = $0 }),
            // Never zero: a slider with an empty range draws as a dead line.
            in: 0...max(player.duration, 0.01),
            onEditingChanged: { editing in
                guard !editing, let value = scrub else { return }
                player.seek(to: value)
                scrub = nil
            }
        )
        .tint(Studio.accentInk)
        // To VoiceOver, a slider of SwiftUI's own that steps as the skip
        // buttons do. AppKit's, underneath, increments by a tenth of the
        // range — on an hour, six minutes a step — and takes no
        // adjustable action.
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { player.time }, set: { player.seek(to: $0) }),
                in: 0...max(player.duration, 0.01),
                step: Self.voiceOverStep(upTo: max(player.duration, 0.01)))
                .accessibilityLabel("Position")
                .accessibilityValue(Self.position(player.time, of: player.duration))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: player.skip(Self.step)
                    case .decrement: player.skip(-Self.step)
                    @unknown default: break
                    }
                }
        }
    }

    /// The VoiceOver slider's step: `step`, or the whole range when that is
    /// shorter. SwiftUI traps on a step longer than the range ("max stride
    /// must be positive"), so a recording under 15 s, or one whose length had
    /// not loaded yet, crashed the app when the player opened.
    nonisolated static func voiceOverStep(upTo upper: TimeInterval) -> TimeInterval {
        min(step, upper)
    }

    /// One VoiceOver increment of the scrubber, in seconds.
    nonisolated static let step: TimeInterval = 15

    /// "0:18 of 1:00": where, and out of how long.
    nonisolated static func position(_ time: TimeInterval, of duration: TimeInterval) -> String {
        "\(Format.clock(Int(time * 1000))) of \(Format.clock(Int(duration * 1000)))"
    }

    private var elapsed: some View {
        clock(scrub ?? player.time).foregroundStyle(Studio.textPrimary)
    }

    private var total: some View {
        clock(player.duration).foregroundStyle(Studio.textSecondary)
    }

    /// As wide as the recording's length takes and no wider, so the layout
    /// does not shuffle as the digits change: a fixed 46 pt left a gap after
    /// the skip button on anything under ten minutes.
    private func clock(_ seconds: TimeInterval) -> some View {
        ZStack(alignment: .trailing) {
            Text(Format.clock(Int(player.duration * 1000))).hidden()
            Text(Format.clock(Int(seconds * 1000)))
        }
        .font(.system(size: 11).monospacedDigit())
    }

    /// The two tracks, in the transcript's own words: the microphone is
    /// "me" there and the call is "them", so the player says the same.
    private var tracks: some View {
        HStack(spacing: Studio.Space.xs) {
            track("Me", on: $player.youOn, ink: Studio.Tokens.trackYouInk, fill: Studio.Tokens.trackYou)
            track("Them", on: $player.themOn, ink: Studio.Tokens.trackThemInk, fill: Studio.Tokens.trackThem)
        }
    }

    /// On, in the track's own colour: your microphone amber, the call blue.
    private func track(_ name: String, on: Binding<Bool>, ink: Studio.Token, fill: Studio.Token) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(on.wrappedValue ? ink.color : Studio.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    on.wrappedValue ? fill.color.opacity(0.14) : .clear, in: Capsule())
                // Muted is an outline in the full control ink: 4.5:1 on the
                // raised strip in light, 4.1:1 in dark. At 60% it was 2.2:1.
                .overlay(
                    Capsule().strokeBorder(on.wrappedValue ? .clear : Studio.controlBorder, lineWidth: 1))
                .animation(Motion.spring(reduceMotion), value: on.wrappedValue)
        }
        .buttonStyle(.plain)
        .help(on.wrappedValue ? "Mute \(name) (Controls › Mute \(name))" : "Unmute \(name)")
        .accessibilityLabel(VoiceControl.track(name).label)
        // What is printed on it, for Voice Control.
        .accessibilityInputLabels(VoiceControl.track(name).said.map { Text($0) })
        .accessibilityValue(on.wrappedValue ? "on" : "muted")
    }
}
