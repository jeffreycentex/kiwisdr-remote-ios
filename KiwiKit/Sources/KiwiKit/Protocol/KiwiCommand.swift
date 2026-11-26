import Foundation

/// Builders for every client command (spec §2, §4, §9). All commands are
/// sent as single WebSocket text frames, no terminator.
public enum KiwiCommand {

    // MARK: - Authentication (§3)

    /// The sentinel sent as `p` when only an exemption password is given.
    /// It is sent unencoded; a real password `#` is encoded as `%23`.
    public static let noPasswordSentinel = "#"

    /// `SET auth t=kiwi p=<P>[ ipl=<IPL>]` per the §3.2 table. `nil` and
    /// empty mean "no password". Passwords are percent-encoded (§3.2) and are
    /// not trimmed.
    public static func auth(password: String?, exemptionPassword: String?) -> String {
        let access = password ?? ""
        let exemption = exemptionPassword ?? ""
        switch (access.isEmpty, exemption.isEmpty) {
        case (true, true):
            return "SET auth t=kiwi p="
        case (false, true):
            return "SET auth t=kiwi p=\(KiwiEncoding.percentEncode(access))"
        case (false, false):
            return "SET auth t=kiwi p=\(KiwiEncoding.percentEncode(access)) ipl=\(KiwiEncoding.percentEncode(exemption))"
        case (true, false):
            return "SET auth t=kiwi p=\(noPasswordSentinel) ipl=\(KiwiEncoding.percentEncode(exemption))"
        }
    }

    /// The auth command for `server` using `mapping` (see `KiwiAuthMapping`).
    public static func auth(for server: KiwiServer, mapping: KiwiAuthMapping) -> String {
        let access = server.password ?? ""
        let exemption = server.exemptionPassword ?? ""
        switch mapping {
        case .independent:
            return auth(password: access, exemptionPassword: exemption)
        case .desktopCompatible:
            // Spec §3.3 / §12 item 4: when only one field is filled, the
            // desktop sends that value as both `p` and `ipl`.
            if !access.isEmpty && exemption.isEmpty {
                return auth(password: access, exemptionPassword: access)
            }
            if access.isEmpty && !exemption.isEmpty {
                return auth(password: exemption, exemptionPassword: exemption)
            }
            return auth(password: access, exemptionPassword: exemption)
        }
    }

    // MARK: - Fixed commands

    /// Reply to `MSG audio_rate=<n>`: `SET AR OK in=<n> out=44100`. The `out`
    /// value is always the literal 44100.
    public static func audioRateOK(audioRate: Int) -> String {
        "SET AR OK in=\(audioRate) out=44100"
    }

    /// Squelch off (§4.9).
    public static let squelchOff = "SET squelch=0 max=0"
    /// Test generator attenuation.
    public static let generatorAttenuation = "SET genattn=0"
    /// Test generator off.
    public static let generatorOff = "SET gen=0 mix=-1"
    /// The single AGC command (§4.5).
    public static let agc = "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50"
    /// Turns ADPCM compression off (§7.5). `SET compression=1` is never sent.
    public static let compressionOff = "SET compression=0"
    /// Keepalive (§9).
    public static let keepalive = "SET keepalive"

    // MARK: - User name (§4.3)

    /// The default user name.
    public static let defaultIdentity = "kiwiremote"

    /// `SET ident_user=<name>`. The name is whitespace-trimmed, empty becomes
    /// `kiwiremote`, and the result is percent-encoded with the §3.2 rules.
    ///
    /// Spec §12 item 6: the desktop sends the name verbatim, but the Kiwi
    /// tokenises on spaces before URL-decoding, so names with spaces or `%`
    /// would be mangled. We encode, as the spec recommends. Plain names made
    /// of unreserved characters (such as `kiwiremote`) are unchanged.
    public static func identUser(_ name: String) -> String {
        "SET ident_user=\(KiwiEncoding.percentEncode(effectiveIdentity(name)))"
    }

    /// The trimmed name, or `kiwiremote` if empty.
    public static func effectiveIdentity(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultIdentity : trimmed
    }

    // MARK: - Mode, passband, frequency (§4.4)

    /// `SET mod=<m> low_cut=<lc> high_cut=<hc> freq=<kHz>`.
    ///
    /// `frequencyHz` is the displayed frequency. It is clamped to `limits`,
    /// then the server's frequency offset is subtracted, and the result is
    /// written in kHz with exactly three decimals.
    public static func mod(
        mode: KiwiMode,
        passband: Passband,
        frequencyHz: Int,
        limits: FrequencyLimits = FrequencyLimits()
    ) -> String {
        let clamped = limits.clamp(frequencyHz)
        let baseband = clamped - limits.offsetHz
        return "SET mod=\(mode.wireName) low_cut=\(passband.lowHz) high_cut=\(passband.highHz) freq=\(formatKHz(hz: baseband))"
    }

    /// Formats whole Hz as kHz with exactly three decimals: 7074000 →
    /// `7074.000`, 14070500 → `14070.500`.
    public static func formatKHz(hz: Int) -> String {
        let magnitude = hz.magnitude
        let whole = magnitude / 1000
        var fraction = String(magnitude % 1000)
        while fraction.count < 3 {
            fraction = "0" + fraction
        }
        return (hz < 0 ? "-" : "") + "\(whole).\(fraction)"
    }

    // MARK: - Noise blanker (§4.6)

    /// The seven commands that (re)configure and enable the blanker, in
    /// order. `SET nb algo=1` comes first because it clears all enables.
    public static func noiseBlankerEnable(gateMicroseconds: Int, thresholdPercent: Int) -> [String] {
        [
            "SET nb algo=1",
            "SET nb type=0 param=0 pval=\(gateMicroseconds)",
            "SET nb type=0 param=1 pval=\(thresholdPercent)",
            "SET nb type=0 en=1",
            "SET nb type=2 param=0 pval=1",
            "SET nb type=2 param=1 pval=1",
            "SET nb type=2 en=0",
        ]
    }

    /// Turns the blanker off.
    public static let noiseBlankerDisable = "SET nb type=0 en=0"

    /// Commands that move the server from `applied` to `desired`.
    ///
    /// - Enabled and different from what was applied: all seven commands.
    /// - Disabled after having been applied enabled: `SET nb type=0 en=0`.
    /// - Otherwise (including value changes while disabled): nothing.
    ///
    /// Start each connection with `applied = .off`.
    public static func noiseBlanker(applied: NoiseBlankerSettings, desired: NoiseBlankerSettings) -> [String] {
        if desired.isEnabled {
            if applied == desired { return [] }
            return noiseBlankerEnable(
                gateMicroseconds: desired.gateMicroseconds,
                thresholdPercent: desired.thresholdPercent
            )
        }
        return applied.isEnabled ? [noiseBlankerDisable] : []
    }

    // MARK: - Noise Reduction / Auto Notch (§4.7)

    /// Selects WDSP. Sent once per connection, before the first `nr type=`.
    public static let noiseFilterAlgorithm = "SET nr algo=1"

    /// The four parameter commands and the enable for filter `type`.
    /// The values are the literal strings `64`, `16`, `8e-05`, `0.125`.
    public static func noiseFilterEnable(type: Int) -> [String] {
        [
            "SET nr type=\(type) param=0 pval=64",
            "SET nr type=\(type) param=1 pval=16",
            "SET nr type=\(type) param=2 pval=8e-05",
            "SET nr type=\(type) param=3 pval=0.125",
            "SET nr type=\(type) en=1",
        ]
    }

    /// Commands that move the server from `applied` to `desired`.
    /// `algorithmSelected` says whether `SET nr algo=1` has already been sent
    /// on this connection. Returns an empty array when nothing changed.
    public static func noiseFilters(
        applied: NoiseFilterSettings,
        desired: NoiseFilterSettings,
        algorithmSelected: Bool
    ) -> [String] {
        guard applied != desired else { return [] }
        var commands: [String] = []
        if !algorithmSelected {
            commands.append(noiseFilterAlgorithm)
        }
        let changes: [(type: Int, was: Bool, now: Bool)] = [
            (0, applied.noiseReduction, desired.noiseReduction),
            (1, applied.autoNotch, desired.autoNotch),
        ]
        for change in changes where change.was != change.now {
            if change.now {
                commands.append(contentsOf: noiseFilterEnable(type: change.type))
            } else {
                commands.append("SET nr type=\(change.type) en=0")
            }
        }
        return commands
    }
}

/// How the two optional passwords map onto `p` and `ipl` (spec §3.3, §12
/// item 4).
public enum KiwiAuthMapping: Sendable, Equatable, Hashable {
    /// Use the §3.2 table with the two values independently (the spec's
    /// recommendation for two fields).
    case independent
    /// When only one field is filled, send it as both `p` and `ipl`, like the
    /// desktop's single password field.
    case desktopCompatible
}
