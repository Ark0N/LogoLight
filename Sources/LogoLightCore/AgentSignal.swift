import Foundation

/// What an AI coding agent is doing, shown on the logo so you can tell from across the room, with the
/// lid closed too. Whatever the agent is, its plugin hands its signals to the running LogoLight:
///
///     LogoLight --signal working|waiting|done|gone [--agent name] [--session id]
///
/// (`exitStatus(for:)`. ZCode's and pi's plugins are in `plugins/`, with what sends what.) and
/// `LogoController.signal(_:from:)` shows them:
///
/// - `working`: the agent has started on a request. Nothing blinks: the chosen effect and brightness
///   are back, and the Mac is kept awake behind a closed lid on power, so the logo can blink when the
///   agent is done or waiting.
/// - `waiting`: the agent is waiting for you (a question, a choice, a permission). Two flashes, over
///   and over at full brightness, until the session is `working` again, or for `blinkLimit`.
/// - `done`: the agent has finished. Three flashes, the same way.
/// - `gone`: the session is over, e.g. the agent was closed or killed, so nothing more will come from
///   it. A session that was `working` or `waiting` is forgotten at once; one that said `done` is left
///   to finish blinking, as an agent that runs once (`pi -p …`) says `done` and exits right after.
///
/// Every agent's every session counts by itself (`Source`), as several run at once: ZCode's sessions,
/// and pi's in a terminal. What they ask for between them shows: a session waiting for you comes
/// before one that's done, and a session that gets back to `working` only ends its own blinking.
///
/// Each flash is a quick fade up from dark and back, as Morse code's are. With the logo switched off
/// or every display asleep, it lights for the blinking only, and is dark again after
/// (`LogoController.signal(_:from:)`). A signal that can't be shown now (the logo is lent to Codeman,
/// or being switched) is forgotten, not kept for later.
public enum AgentSignal: String, CaseIterable, Sendable, Codable {
    case working
    case waiting
    case done
    case gone

    /// Its name on the command line.
    public var name: String { rawValue }

    public init?(named name: String) { self.init(rawValue: name) }

    // MARK: - The blinking

    /// How long each flash takes to fade in or out, as Morse code's do: two of corebrightnessd's 17.5 ms
    /// frames, so the edges are crisp but not a hard snap.
    public static let edge = 0.04

    /// One group of flashes, then the dark before the next. Nothing blinks for `working` or `gone`.
    public var cycle: [FadeStep] {
        func flash(_ lit: Double) -> FadeStep { FadeStep(lit: true, fade: Self.edge, hold: lit) }
        func gap(_ dark: Double) -> FadeStep { FadeStep(lit: false, fade: Self.edge, hold: dark) }
        switch self {
        case .working, .gone: return []
        // Two flashes 0.3 s apart, then a rest: "flash-flash ... flash-flash".
        case .waiting: return [flash(0.08), gap(0.12), flash(0.08), gap(1.1)]
        // Three flashes 0.35 s apart, then a rest.
        case .done: return [flash(0.1), gap(0.15), flash(0.1), gap(0.15), flash(0.1), gap(1.0)]
        }
    }

    /// How long the logo blinks for it, in seconds: at most, as the session carrying on (`working`) or
    /// ending (`gone`) ends it sooner. Long enough to be seen from another room, and no longer, so a
    /// logo left blinking all night doesn't keep anyone awake. A starting value, to tune by eye.
    public var blinkLimit: Double {
        switch self {
        case .working, .gone: 0
        case .waiting: 300
        case .done: 20
        }
    }

    // MARK: - Where it comes from

    /// One agent's one session, as `--agent` and `--session` tell them apart.
    public struct Source: Hashable, Sendable {
        /// What a signal says that names no agent.
        public static let defaultAgent = "agent"

        /// What a signal says that names no session: all of that agent's signals count as one session,
        /// as they did before sessions were told apart.
        public static let defaultSession = ""

        public var agent: String
        public var session: String

        public init(agent: String = defaultAgent, session: String = defaultSession) {
            self.agent = agent.isEmpty ? Self.defaultAgent : agent
            self.session = session.isEmpty ? Self.defaultSession : session
        }
    }

    /// A signal on its way to the app: which one, and from which agent's session. `ControlLink` has
    /// it as JSON (`data`), whatever the agent's plugin wrote.
    public struct Message: Equatable, Sendable, Codable, CustomStringConvertible {
        public var signal: AgentSignal
        public var agent: String
        public var session: String

        public init(_ signal: AgentSignal, from source: Source = Source()) {
            self.signal = signal
            agent = source.agent
            session = source.session
        }

        public var source: Source { Source(agent: agent, session: session) }

        /// For a log: `waiting from pi, session 0192ab`. An agent that doesn't name itself isn't named,
        /// nor is a session that doesn't.
        public var description: String {
            var text = signal.name
            if agent != Source.defaultAgent { text += " from \(agent)" }
            if !session.isEmpty { text += ", session \(session)" }
            return text
        }

        public var data: Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(self)) ?? Data()
        }

        /// `nil` if it isn't a message, or names a signal this version doesn't know: then there's
        /// nothing to show for it.
        public init?(data: Data) {
            guard let decoded = try? JSONDecoder().decode(Message.self, from: data) else { return nil }
            self = Message(decoded.signal, from: decoded.source)
        }
    }

    // MARK: - The command

    /// `LogoLight --signal working|waiting|done|gone [--agent name] [--session id]`: hands a signal to
    /// the running LogoLight, then exits. It's the app's own executable, as the lid guard is.
    public static let argument = "--signal"

    /// What a wrong call gets.
    static let usage = "usage: LogoLight --signal working|waiting|done|gone [--agent name] [--session id]\n"

    /// Handles `arguments` if they are that call, and returns the status to exit with; `nil` if they
    /// aren't. The message goes to the app with `bundleID` through `send`. Nothing is printed and the
    /// status is 0 when LogoLight isn't running, as a plugin wants it: there's nothing to tell. A name
    /// that isn't a signal, or an option without its value, has `usage` printed (`Self.usage`, to
    /// standard error) and ends with 64 (`EX_USAGE`).
    public static func exitStatus(for arguments: [String], bundleID: String, send: (Message, String) -> Void,
                                  usage: (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }) -> Int32? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        guard let message = message(in: arguments, after: index) else {
            usage(Self.usage)
            return 64
        }
        send(message, bundleID)
        return 0
    }

    /// The message in the arguments from `index + 1` on: the signal's name, then `--agent` and
    /// `--session`, each with its value, in either order. `nil` for anything else.
    private static func message(in arguments: [String], after index: Int) -> Message? {
        var rest = Array(arguments.dropFirst(index + 1))
        guard let name = rest.first, let signal = AgentSignal(named: name) else { return nil }
        rest.removeFirst()
        var agent = Source.defaultAgent, session = Source.defaultSession
        while let option = rest.first {
            rest.removeFirst()
            guard option == "--agent" || option == "--session", let value = rest.first else { return nil }
            rest.removeFirst()
            if option == "--agent" { agent = value } else { session = value }
        }
        return Message(signal, from: Source(agent: agent, session: session))
    }
}
