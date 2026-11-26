/// Tunables for `KiwiSession`. The defaults follow the spec.
public struct KiwiSessionConfiguration: Sendable, Equatable {

    /// Ask for ADPCM (default true). When false, `SET compression=0` ends
    /// the setup burst. Compression is the server default and uses about a
    /// quarter of the bandwidth, which matters on cellular. Applied per
    /// connection; frames are always decoded by their own flag.
    public var compression: Bool

    /// How the two passwords map onto `p` and `ipl`.
    public var authMapping: KiwiAuthMapping

    /// No message for this long before streaming, or no SND frame for this
    /// long after, means the connection is lost (spec §9.3). Default 10 s.
    public var receiveTimeout: Duration

    /// Delay before retrying after a lost connection or retryable error.
    /// Default 5 s.
    public var retryDelay: Duration

    /// Delay before retrying after `too_busy`. Default 15 s.
    public var busyRetryDelay: Duration

    /// Delay before following `MSG redirect`. Default 1 s.
    public var redirectDelay: Duration

    /// More consecutive `MSG redirect`s than this without reaching
    /// streaming is fatal. Default 5.
    public var maximumConsecutiveRedirects: Int

    /// Deviation from the desktop (spec §9.2, §12 item 2): if no keepalive
    /// has been sent for this long while streaming (because SND frames
    /// stopped), send one from a timer. Default 3 s. Keepalives never go out
    /// more than once per wall-clock second.
    public var keepaliveFallbackInterval: Duration

    /// How often the session's timer checks the timeout and the keepalive
    /// fallback. Default 1 s.
    public var tickInterval: Duration

    /// Spec §12 item 1: back off when the server keeps closing us. If more
    /// than `rapidFailureThreshold` retryable failures happen within
    /// `rapidFailureWindow`, wait at least `rapidFailureDelay`. Defaults:
    /// 3, 60 s, 30 s. `too_busy` is not counted (it has its own delay).
    public var rapidFailureThreshold: Int
    public var rapidFailureWindow: Duration
    public var rapidFailureDelay: Duration

    /// Spec §12 item 14: `badp=2` ("still determining local interface
    /// address") is fatal on the desktop, but its text invites a retry. When
    /// true (default) it is retried after `retryDelay`.
    public var retryBadPasswordCode2: Bool

    public init(
        compression: Bool = true,
        authMapping: KiwiAuthMapping = .independent,
        receiveTimeout: Duration = .seconds(10),
        retryDelay: Duration = .seconds(5),
        busyRetryDelay: Duration = .seconds(15),
        redirectDelay: Duration = .seconds(1),
        maximumConsecutiveRedirects: Int = 5,
        keepaliveFallbackInterval: Duration = .seconds(3),
        tickInterval: Duration = .seconds(1),
        rapidFailureThreshold: Int = 3,
        rapidFailureWindow: Duration = .seconds(60),
        rapidFailureDelay: Duration = .seconds(30),
        retryBadPasswordCode2: Bool = true
    ) {
        self.compression = compression
        self.authMapping = authMapping
        self.receiveTimeout = receiveTimeout
        self.retryDelay = retryDelay
        self.busyRetryDelay = busyRetryDelay
        self.redirectDelay = redirectDelay
        self.maximumConsecutiveRedirects = maximumConsecutiveRedirects
        self.keepaliveFallbackInterval = keepaliveFallbackInterval
        self.tickInterval = tickInterval
        self.rapidFailureThreshold = rapidFailureThreshold
        self.rapidFailureWindow = rapidFailureWindow
        self.rapidFailureDelay = rapidFailureDelay
        self.retryBadPasswordCode2 = retryBadPasswordCode2
    }
}
