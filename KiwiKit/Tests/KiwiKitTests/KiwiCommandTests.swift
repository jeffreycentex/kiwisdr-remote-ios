import XCTest
@testable import KiwiKit

final class KiwiCommandTests: XCTestCase {

    // MARK: - Percent-encoding (§3.2 worked examples)

    func testPercentEncodingVectors() {
        XCTAssertEqual(KiwiEncoding.percentEncode("space inside"), "space%20inside")
        XCTAssertEqual(KiwiEncoding.percentEncode("literal%20percent"), "literal%2520percent")
        XCTAssertEqual(KiwiEncoding.percentEncode("#"), "%23")
        XCTAssertEqual(KiwiEncoding.percentEncode("plus+amp&"), "plus%2Bamp%26")
        XCTAssertEqual(KiwiEncoding.percentEncode("kiwi-\u{E9}"), "kiwi-%C3%A9")
        XCTAssertEqual(KiwiEncoding.percentEncode("test password%23"), "test%20password%2523")
    }

    func testPercentEncodingKeepsUnreservedOnly() {
        XCTAssertEqual(KiwiEncoding.percentEncode("AZaz09-._~"), "AZaz09-._~")
        XCTAssertEqual(KiwiEncoding.percentEncode("/=:?@"), "%2F%3D%3A%3F%40")
        XCTAssertEqual(KiwiEncoding.percentEncode(""), "")
    }

    func testPercentDecodingIsCaseInsensitiveAndLenient() {
        XCTAssertEqual(KiwiEncoding.percentDecode("a%3ab%3Ac"), "a:b:c")
        XCTAssertEqual(KiwiEncoding.percentDecode("kiwi-%c3%a9"), "kiwi-\u{E9}")
        XCTAssertEqual(KiwiEncoding.percentDecode("100%"), "100%")
        XCTAssertEqual(KiwiEncoding.percentDecode("%zz"), "%zz")
        XCTAssertEqual(KiwiEncoding.percentDecode("a+b"), "a+b")
        XCTAssertEqual(KiwiEncoding.percentDecode("plain"), "plain")
    }

    // MARK: - Auth (§3.2 table)

    func testAuthBothEmpty() {
        XCTAssertEqual(KiwiCommand.auth(password: nil, exemptionPassword: nil), "SET auth t=kiwi p=")
        XCTAssertEqual(KiwiCommand.auth(password: "", exemptionPassword: ""), "SET auth t=kiwi p=")
    }

    func testAuthAccessOnly() {
        XCTAssertEqual(
            KiwiCommand.auth(password: "space inside", exemptionPassword: nil),
            "SET auth t=kiwi p=space%20inside"
        )
    }

    func testAuthBoth() {
        XCTAssertEqual(
            KiwiCommand.auth(password: "plus+amp&", exemptionPassword: "kiwi-\u{E9}"),
            "SET auth t=kiwi p=plus%2Bamp%26 ipl=kiwi-%C3%A9"
        )
    }

    func testAuthExemptionOnlyUsesUnencodedHashSentinel() {
        XCTAssertEqual(
            KiwiCommand.auth(password: nil, exemptionPassword: "test password%23"),
            "SET auth t=kiwi p=# ipl=test%20password%2523"
        )
    }

    func testRealHashPasswordIsEncoded() {
        XCTAssertEqual(KiwiCommand.auth(password: "#", exemptionPassword: nil), "SET auth t=kiwi p=%23")
    }

    func testAuthMappings() {
        let accessOnly = KiwiServer(host: "h", password: "pw")
        XCTAssertEqual(KiwiCommand.auth(for: accessOnly, mapping: .independent), "SET auth t=kiwi p=pw")
        XCTAssertEqual(KiwiCommand.auth(for: accessOnly, mapping: .desktopCompatible), "SET auth t=kiwi p=pw ipl=pw")

        let exemptionOnly = KiwiServer(host: "h", exemptionPassword: "ex")
        XCTAssertEqual(KiwiCommand.auth(for: exemptionOnly, mapping: .independent), "SET auth t=kiwi p=# ipl=ex")
        XCTAssertEqual(KiwiCommand.auth(for: exemptionOnly, mapping: .desktopCompatible), "SET auth t=kiwi p=ex ipl=ex")

        let both = KiwiServer(host: "h", password: "a", exemptionPassword: "b")
        XCTAssertEqual(KiwiCommand.auth(for: both, mapping: .desktopCompatible), "SET auth t=kiwi p=a ipl=b")

        let none = KiwiServer(host: "h")
        XCTAssertEqual(KiwiCommand.auth(for: none, mapping: .desktopCompatible), "SET auth t=kiwi p=")
    }

    // MARK: - Fixed commands

    func testFixedCommands() {
        XCTAssertEqual(KiwiCommand.audioRateOK(audioRate: 12_000), "SET AR OK in=12000 out=44100")
        XCTAssertEqual(KiwiCommand.audioRateOK(audioRate: 20_250), "SET AR OK in=20250 out=44100")
        XCTAssertEqual(KiwiCommand.squelchOff, "SET squelch=0 max=0")
        XCTAssertEqual(KiwiCommand.generatorAttenuation, "SET genattn=0")
        XCTAssertEqual(KiwiCommand.generatorOff, "SET gen=0 mix=-1")
        XCTAssertEqual(KiwiCommand.agc, "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50")
        XCTAssertEqual(KiwiCommand.compressionOff, "SET compression=0")
        XCTAssertEqual(KiwiCommand.keepalive, "SET keepalive")
    }

    func testIdentUser() {
        XCTAssertEqual(KiwiCommand.identUser("kiwiremote"), "SET ident_user=kiwiremote")
        XCTAssertEqual(KiwiCommand.identUser("  "), "SET ident_user=kiwiremote")
        XCTAssertEqual(KiwiCommand.identUser(" W1AW portable "), "SET ident_user=W1AW%20portable")
        XCTAssertEqual(KiwiCommand.identUser("50%"), "SET ident_user=50%25")
    }

    // MARK: - mod / frequency (§4.4)

    func testModSpecExample() {
        XCTAssertEqual(
            KiwiCommand.mod(mode: .usb, passband: KiwiMode.usb.defaultPassband, frequencyHz: 7_074_000),
            "SET mod=usb low_cut=200 high_cut=3000 freq=7074.000"
        )
    }

    func testModEveryModeUsesWireNameAndSignedEdges() {
        XCTAssertEqual(
            KiwiCommand.mod(mode: .lsb, passband: KiwiMode.lsb.defaultPassband, frequencyHz: 3_573_000),
            "SET mod=lsb low_cut=-3000 high_cut=-200 freq=3573.000"
        )
        XCTAssertEqual(
            KiwiCommand.mod(mode: .fmn, passband: KiwiMode.fmn.defaultPassband, frequencyHz: 29_600_000),
            "SET mod=nnfm low_cut=-3000 high_cut=3000 freq=29600.000"
        )
        XCTAssertEqual(
            KiwiCommand.mod(mode: .am, passband: KiwiMode.am.defaultPassband, frequencyHz: 198_000),
            "SET mod=am low_cut=-4900 high_cut=4900 freq=198.000"
        )
    }

    func testFrequencyFormatting() {
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 7_074_000), "7074.000")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 14_070_500), "14070.500")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 198_000), "198.000")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 1_001), "1.001")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 10_010), "10.010")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: 0), "0.000")
        XCTAssertEqual(KiwiCommand.formatKHz(hz: -1_500), "-1.500")
    }

    func testModSubtractsFrequencyOffset() {
        let limits = FrequencyLimits(offsetKHz: 116_000, bandwidthKHz: 30_000)
        XCTAssertEqual(
            KiwiCommand.mod(mode: .usb, passband: KiwiMode.usb.defaultPassband, frequencyHz: 116_007_074, limits: limits),
            "SET mod=usb low_cut=200 high_cut=3000 freq=7.074"
        )
    }

    func testModClampsToLimits() {
        let pb = KiwiMode.am.defaultPassband
        XCTAssertEqual(
            KiwiCommand.mod(mode: .am, passband: pb, frequencyHz: 50_000_000),
            "SET mod=am low_cut=-4900 high_cut=4900 freq=30000.000"
        )
        XCTAssertEqual(
            KiwiCommand.mod(mode: .am, passband: pb, frequencyHz: 500),
            "SET mod=am low_cut=-4900 high_cut=4900 freq=1.000"
        )
        // With an offset, the lower limit is the offset itself → baseband 0.
        let offset = FrequencyLimits(offsetKHz: 116_000, bandwidthKHz: 30_000)
        XCTAssertEqual(
            KiwiCommand.mod(mode: .am, passband: pb, frequencyHz: 7_074_000, limits: offset),
            "SET mod=am low_cut=-4900 high_cut=4900 freq=0.000"
        )
    }

    func testFrequencyLimits() {
        let defaults = FrequencyLimits()
        XCTAssertEqual(defaults.lowestHz, 1000)
        XCTAssertEqual(defaults.highestHz, 30_000_000)
        XCTAssertTrue(defaults.contains(30_000_000))
        XCTAssertFalse(defaults.contains(30_000_001))
        XCTAssertFalse(defaults.contains(999))

        let offset = FrequencyLimits(offsetKHz: 116_000, bandwidthKHz: 30_000)
        XCTAssertEqual(offset.lowestHz, 116_000_000)
        XCTAssertEqual(offset.highestHz, 146_000_000)
        XCTAssertEqual(offset.offsetHz, 116_000_000)

        let fractional = FrequencyLimits(offsetKHz: 0.5, bandwidthKHz: 1)
        XCTAssertEqual(fractional.offsetHz, 500)
        XCTAssertEqual(fractional.lowestHz, 1000)
        XCTAssertEqual(fractional.highestHz, 1500)
    }

    // MARK: - Noise blanker (§4.6)

    func testNoiseBlankerEnableSequenceDefaults() {
        XCTAssertEqual(KiwiCommand.noiseBlankerEnable(gateMicroseconds: 100, thresholdPercent: 50), [
            "SET nb algo=1",
            "SET nb type=0 param=0 pval=100",
            "SET nb type=0 param=1 pval=50",
            "SET nb type=0 en=1",
            "SET nb type=2 param=0 pval=1",
            "SET nb type=2 param=1 pval=1",
            "SET nb type=2 en=0",
        ])
    }

    func testNoiseBlankerTransitions() {
        let on = NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 300, thresholdPercent: 70)
        let full = KiwiCommand.noiseBlanker(applied: .off, desired: on)
        XCTAssertEqual(full.count, 7)
        XCTAssertEqual(full[1], "SET nb type=0 param=0 pval=300")
        XCTAssertEqual(full[2], "SET nb type=0 param=1 pval=70")

        // Same settings again: nothing.
        XCTAssertEqual(KiwiCommand.noiseBlanker(applied: on, desired: on), [])

        // Change while enabled: full sequence again.
        var changed = on
        changed.thresholdPercent = 80
        XCTAssertEqual(KiwiCommand.noiseBlanker(applied: on, desired: changed).count, 7)

        // Disable after enabled: only en=0.
        var off = on
        off.isEnabled = false
        XCTAssertEqual(KiwiCommand.noiseBlanker(applied: on, desired: off), ["SET nb type=0 en=0"])

        // Never enabled: nothing; values changed while disabled: nothing.
        XCTAssertEqual(KiwiCommand.noiseBlanker(applied: .off, desired: .off), [])
        XCTAssertEqual(KiwiCommand.noiseBlanker(applied: off, desired: NoiseBlankerSettings(gateMicroseconds: 900)), [])
    }

    func testNoiseBlankerValidation() {
        XCTAssertTrue(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 100, thresholdPercent: 0).isValid)
        XCTAssertTrue(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 5000, thresholdPercent: 100).isValid)
        XCTAssertFalse(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 99, thresholdPercent: 50).isValid)
        XCTAssertFalse(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 5001, thresholdPercent: 50).isValid)
        XCTAssertFalse(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 100, thresholdPercent: 101).isValid)
        XCTAssertFalse(NoiseBlankerSettings(isEnabled: true, gateMicroseconds: 100, thresholdPercent: -1).isValid)
    }

    // MARK: - NR / Auto Notch (§4.7)

    func testNoiseReductionOnFirstTime() {
        let commands = KiwiCommand.noiseFilters(
            applied: .off,
            desired: NoiseFilterSettings(noiseReduction: true),
            algorithmSelected: false
        )
        XCTAssertEqual(commands, [
            "SET nr algo=1",
            "SET nr type=0 param=0 pval=64",
            "SET nr type=0 param=1 pval=16",
            "SET nr type=0 param=2 pval=8e-05",
            "SET nr type=0 param=3 pval=0.125",
            "SET nr type=0 en=1",
        ])
    }

    func testAutoNotchAfterAlgorithmSelected() {
        let commands = KiwiCommand.noiseFilters(
            applied: NoiseFilterSettings(noiseReduction: true),
            desired: NoiseFilterSettings(noiseReduction: true, autoNotch: true),
            algorithmSelected: true
        )
        XCTAssertEqual(commands, [
            "SET nr type=1 param=0 pval=64",
            "SET nr type=1 param=1 pval=16",
            "SET nr type=1 param=2 pval=8e-05",
            "SET nr type=1 param=3 pval=0.125",
            "SET nr type=1 en=1",
        ])
    }

    func testBothFiltersOnTypeZeroFirst() {
        let commands = KiwiCommand.noiseFilters(
            applied: .off,
            desired: NoiseFilterSettings(noiseReduction: true, autoNotch: true),
            algorithmSelected: false
        )
        XCTAssertEqual(commands.count, 11)
        XCTAssertEqual(commands.first, "SET nr algo=1")
        XCTAssertEqual(commands[5], "SET nr type=0 en=1")
        XCTAssertEqual(commands[6], "SET nr type=1 param=0 pval=64")
        XCTAssertEqual(commands.last, "SET nr type=1 en=1")
    }

    func testNoiseFiltersOffAndUnchanged() {
        XCTAssertEqual(
            KiwiCommand.noiseFilters(
                applied: NoiseFilterSettings(noiseReduction: true, autoNotch: true),
                desired: NoiseFilterSettings(noiseReduction: false, autoNotch: true),
                algorithmSelected: true
            ),
            ["SET nr type=0 en=0"]
        )
        XCTAssertEqual(KiwiCommand.noiseFilters(applied: .off, desired: .off, algorithmSelected: false), [])
    }
}
