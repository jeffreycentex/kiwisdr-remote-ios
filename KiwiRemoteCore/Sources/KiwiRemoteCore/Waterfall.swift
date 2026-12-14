import Foundation

// MARK: - Bands

/// A named frequency band used to choose the default waterfall view
/// ("zoomed out to the band").
public struct WaterfallBand: Sendable, Equatable {
    public let name: String
    public let lowKHz: Double
    public let highKHz: Double

    public init(name: String, lowKHz: Double, highKHz: Double) {
        self.name = name
        self.lowKHz = lowKHz
        self.highKHz = highKHz
    }

    public var centerKHz: Double { (lowKHz + highKHz) / 2 }
    public var widthKHz: Double { highKHz - lowKHz }

    public func contains(_ kHz: Double) -> Bool { kHz >= lowKHz && kHz <= highKHz }

    /// HF amateur (ITU region 2 edges), shortwave broadcast, time-signal and
    /// a few utility bands. Displayed (dial) frequencies in kHz. Overlaps
    /// resolve to the narrowest band containing the frequency.
    public static let all: [WaterfallBand] = [
        WaterfallBand(name: "LW", lowKHz: 148.5, highKHz: 283.5),
        WaterfallBand(name: "MW", lowKHz: 530, highKHz: 1700),
        WaterfallBand(name: "160 m", lowKHz: 1800, highKHz: 2000),
        WaterfallBand(name: "120 m", lowKHz: 2300, highKHz: 2495),
        WaterfallBand(name: "WWV 2.5", lowKHz: 2495, highKHz: 2505),
        WaterfallBand(name: "90 m", lowKHz: 3200, highKHz: 3400),
        WaterfallBand(name: "80 m", lowKHz: 3500, highKHz: 4000),
        WaterfallBand(name: "75 m BC", lowKHz: 3900, highKHz: 4000),
        WaterfallBand(name: "WWV 5", lowKHz: 4995, highKHz: 5005),
        WaterfallBand(name: "60 m BC", lowKHz: 4750, highKHz: 5060),
        WaterfallBand(name: "60 m", lowKHz: 5330, highKHz: 5410),
        WaterfallBand(name: "49 m", lowKHz: 5900, highKHz: 6200),
        WaterfallBand(name: "40 m", lowKHz: 7000, highKHz: 7300),
        WaterfallBand(name: "41 m BC", lowKHz: 7200, highKHz: 7450),
        WaterfallBand(name: "31 m", lowKHz: 9400, highKHz: 9900),
        WaterfallBand(name: "WWV 10", lowKHz: 9995, highKHz: 10005),
        WaterfallBand(name: "30 m", lowKHz: 10100, highKHz: 10150),
        WaterfallBand(name: "25 m", lowKHz: 11600, highKHz: 12100),
        WaterfallBand(name: "22 m", lowKHz: 13570, highKHz: 13870),
        WaterfallBand(name: "20 m", lowKHz: 14000, highKHz: 14350),
        WaterfallBand(name: "WWV 15", lowKHz: 14995, highKHz: 15005),
        WaterfallBand(name: "19 m", lowKHz: 15100, highKHz: 15800),
        WaterfallBand(name: "16 m", lowKHz: 17480, highKHz: 17900),
        WaterfallBand(name: "17 m", lowKHz: 18068, highKHz: 18168),
        WaterfallBand(name: "15 m BC", lowKHz: 18900, highKHz: 19020),
        WaterfallBand(name: "WWV 20", lowKHz: 19995, highKHz: 20005),
        WaterfallBand(name: "15 m", lowKHz: 21000, highKHz: 21450),
        WaterfallBand(name: "13 m", lowKHz: 21450, highKHz: 21850),
        WaterfallBand(name: "12 m", lowKHz: 24890, highKHz: 24990),
        WaterfallBand(name: "WWV 25", lowKHz: 24995, highKHz: 25005),
        WaterfallBand(name: "11 m", lowKHz: 25670, highKHz: 26100),
        WaterfallBand(name: "CB", lowKHz: 26965, highKHz: 27405),
        WaterfallBand(name: "10 m", lowKHz: 28000, highKHz: 29700),
    ]

    /// The narrowest band containing `kHz`, if any. A WWV "band" is only
    /// 10 kHz wide, so it is skipped in favour of the surrounding view:
    /// a band must be at least `minimumWidthKHz` wide to be chosen.
    public static func band(containing kHz: Double, minimumWidthKHz: Double = 50) -> WaterfallBand? {
        all.filter { $0.contains(kHz) && $0.widthKHz >= minimumWidthKHz }
            .min { $0.widthKHz < $1.widthKHz }
    }
}

// MARK: - View

/// What the waterfall shows: a zoom level and a centre (displayed kHz).
public struct WaterfallViewport: Sendable, Equatable {
    public var zoom: Int
    public var centerKHz: Double

    public init(zoom: Int, centerKHz: Double) {
        self.zoom = zoom
        self.centerKHz = centerKHz
    }

    /// Span in kHz at this zoom for a receiver with `fullSpanKHz` at zoom 0.
    public static func span(zoom: Int, fullSpanKHz: Double) -> Double {
        fullSpanKHz / Double(1 << max(0, min(zoom, 30)))
    }

    public func spanKHz(fullSpanKHz: Double) -> Double {
        Self.span(zoom: zoom, fullSpanKHz: fullSpanKHz)
    }

    /// Clamps zoom to 0...maxZoom and the centre so the span stays inside
    /// `range` (displayed kHz, offset + 0 ... offset + fullSpan). The server
    /// clamps the same way; doing it here keeps the request and the result
    /// in agreement.
    public func clamped(fullSpanKHz: Double, offsetKHz: Double, maxZoom: Int) -> WaterfallViewport {
        let z = max(0, min(zoom, maxZoom))
        let span = Self.span(zoom: z, fullSpanKHz: fullSpanKHz)
        let low = offsetKHz + span / 2
        let high = offsetKHz + fullSpanKHz - span / 2
        let c = high < low ? offsetKHz + fullSpanKHz / 2 : min(max(centerKHz, low), high)
        return WaterfallViewport(zoom: z, centerKHz: c)
    }

    /// Default view for a tuned frequency: the band around it, zoomed out
    /// just far enough to show the whole band, and centred on it. With no
    /// known band: a ~230 kHz view (zoom 7 on a 30 MHz Kiwi) centred on the
    /// frequency. The tuned frequency is always inside the view.
    public static func defaultView(
        forKHz kHz: Double,
        fullSpanKHz: Double = 30_000,
        offsetKHz: Double = 0,
        maxZoom: Int = 14
    ) -> WaterfallViewport {
        guard let band = WaterfallBand.band(containing: kHz) else {
            let zoom = zoomFitting(widthKHz: 230, fullSpanKHz: fullSpanKHz, maxZoom: maxZoom)
            return WaterfallViewport(zoom: zoom, centerKHz: kHz)
                .clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
        }
        // A little margin either side of the band edges.
        let zoom = zoomFitting(widthKHz: band.widthKHz * 1.1, fullSpanKHz: fullSpanKHz, maxZoom: maxZoom)
        return WaterfallViewport(zoom: zoom, centerKHz: band.centerKHz)
            .clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
    }

    /// The largest zoom whose span is still at least `widthKHz`.
    public static func zoomFitting(widthKHz: Double, fullSpanKHz: Double, maxZoom: Int) -> Int {
        var zoom = 0
        while zoom < maxZoom, span(zoom: zoom + 1, fullSpanKHz: fullSpanKHz) >= widthKHz {
            zoom += 1
        }
        return zoom
    }

    /// Pinch: a gesture magnification `scale` (1 = unchanged) applied to a
    /// view that started as `self`. Each doubling of scale is one zoom step.
    /// The frequency under the pinch's anchor (fraction 0...1 across the
    /// view) stays put.
    public func pinched(
        scale: Double,
        anchor: Double,
        fullSpanKHz: Double,
        offsetKHz: Double,
        maxZoom: Int
    ) -> WaterfallViewport {
        guard scale.isFinite, scale > 0 else { return self }
        let steps = Int(log2(scale).rounded())
        let newZoom = max(0, min(zoom + steps, maxZoom))
        let oldSpan = spanKHz(fullSpanKHz: fullSpanKHz)
        let newSpan = Self.span(zoom: newZoom, fullSpanKHz: fullSpanKHz)
        let a = min(max(anchor, 0), 1)
        let anchorKHz = centerKHz - oldSpan / 2 + a * oldSpan
        let newCenter = anchorKHz - (a - 0.5) * newSpan
        return WaterfallViewport(zoom: newZoom, centerKHz: newCenter)
            .clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
    }

    /// Pan by a fraction of the view width (positive = view moves up in
    /// frequency, i.e. the user dragged to the left).
    public func panned(byFraction fraction: Double, fullSpanKHz: Double, offsetKHz: Double, maxZoom: Int) -> WaterfallViewport {
        let span = spanKHz(fullSpanKHz: fullSpanKHz)
        return WaterfallViewport(zoom: zoom, centerKHz: centerKHz + fraction * span)
            .clamped(fullSpanKHz: fullSpanKHz, offsetKHz: offsetKHz, maxZoom: maxZoom)
    }
}

// MARK: - Mapping between frames, frequency and screen

/// The frequency axis of one received frame (displayed kHz).
public struct WaterfallAxis: Sendable, Equatable {
    public var startKHz: Double
    public var spanKHz: Double

    public init(startKHz: Double, spanKHz: Double) {
        self.startKHz = startKHz
        self.spanKHz = spanKHz
    }

    public var endKHz: Double { startKHz + spanKHz }

    /// Fraction 0...1 across the axis for `kHz` (unclamped).
    public func fraction(ofKHz kHz: Double) -> Double {
        spanKHz > 0 ? (kHz - startKHz) / spanKHz : 0
    }

    /// kHz at fraction `x` (0 = left edge, 1 = right edge).
    public func kHz(atFraction x: Double) -> Double {
        startKHz + x * spanKHz
    }

    /// Tap to tune: the frequency under fraction `x`, snapped to `stepKHz`.
    public func tuneTarget(atFraction x: Double, stepKHz: Double) -> Double {
        let raw = kHz(atFraction: min(max(x, 0), 1))
        guard stepKHz > 0 else { return raw }
        return (raw / stepKHz).rounded() * stepKHz
    }
}

// MARK: - Colour

/// Maps waterfall values (0...255, dBm = value − 255 + calibration) to
/// colours between a floor and a ceiling in dBm.
public struct WaterfallColorMap: Sendable, Equatable {
    public var floorDBm: Double
    public var ceilingDBm: Double

    public init(floorDBm: Double = -120, ceilingDBm: Double = -60) {
        self.floorDBm = floorDBm
        self.ceilingDBm = ceilingDBm
    }

    /// 0...1 intensity for a raw value.
    public func intensity(value: UInt8, calibrationDB: Int) -> Double {
        let dBm = Double(value) - 255 + Double(calibrationDB)
        let range = ceilingDBm - floorDBm
        guard range > 0 else { return 0 }
        return min(max((dBm - floorDBm) / range, 0), 1)
    }

    /// Floor and ceiling from a frame's own statistics: floor a little
    /// under the median (the noise floor), ceiling a fixed range above it.
    /// Used for "auto" levels so weak and strong receivers both look right.
    public static func automatic(values: [UInt8], calibrationDB: Int, rangeDB: Double = 55) -> WaterfallColorMap {
        guard !values.isEmpty else { return WaterfallColorMap() }
        var sorted = values
        sorted.sort()
        let median = Double(sorted[sorted.count / 2]) - 255 + Double(calibrationDB)
        let floor = median - 5
        return WaterfallColorMap(floorDBm: floor, ceilingDBm: floor + rangeDB)
    }

    /// 256-entry RGBA palette (black → blue → cyan → yellow → red → white),
    /// indexed by intensity × 255.
    public static let palette: [UInt32] = {
        let stops: [(Double, (Double, Double, Double))] = [
            (0.00, (0.00, 0.00, 0.00)),
            (0.20, (0.00, 0.00, 0.55)),
            (0.40, (0.00, 0.60, 0.90)),
            (0.60, (0.95, 0.90, 0.10)),
            (0.80, (0.95, 0.15, 0.05)),
            (1.00, (1.00, 1.00, 1.00)),
        ]
        return (0..<256).map { index in
            let t = Double(index) / 255
            var lower = stops[0]
            var upper = stops[stops.count - 1]
            for i in 0..<(stops.count - 1) where t >= stops[i].0 && t <= stops[i + 1].0 {
                lower = stops[i]
                upper = stops[i + 1]
                break
            }
            let f = upper.0 > lower.0 ? (t - lower.0) / (upper.0 - lower.0) : 0
            func mix(_ a: Double, _ b: Double) -> UInt32 { UInt32(((a + (b - a) * f) * 255).rounded()) }
            let r = mix(lower.1.0, upper.1.0)
            let g = mix(lower.1.1, upper.1.1)
            let b = mix(lower.1.2, upper.1.2)
            // Byte order R, G, B, A in memory (little-endian UInt32).
            return r | (g << 8) | (b << 16) | (0xFF << 24)
        }
    }()

    /// Palette entry for a raw value.
    public func rgba(value: UInt8, calibrationDB: Int) -> UInt32 {
        Self.palette[Int((intensity(value: value, calibrationDB: calibrationDB) * 255).rounded())]
    }
}

// MARK: - Settings

/// Waterfall preferences, stored with the receiver settings.
public struct WaterfallSettings: Codable, Sendable, Equatable {
    /// Show the waterfall on the iPhone Duo's inner display.
    public var enabled: Bool
    /// Show it at the bottom of the single-column layout (ordinary iPhones
    /// and the Duo's cover screen). Off by default.
    public var showOnOuterScreen: Bool
    /// Keep it running over cellular data.
    public var allowCellular: Bool
    /// 1...4 (1 ≈ 1 line/s, 4 ≈ 20 lines/s).
    public var speed: Int
    /// Automatic colour levels from the noise floor.
    public var autoLevels: Bool
    public var floorDBm: Double
    public var ceilingDBm: Double

    public init() {
        enabled = true
        showOnOuterScreen = false
        allowCellular = true
        speed = 2
        autoLevels = true
        floorDBm = -120
        ceilingDBm = -60
    }

    /// Whether the waterfall is switched on for a placement.
    public func isShown(onInnerDisplay: Bool) -> Bool {
        onInnerDisplay ? enabled : showOnOuterScreen
    }

    /// Speed actually requested: capped at 2 on cellular to keep data use
    /// around 2–5 KB/s.
    public func effectiveSpeed(onCellular: Bool) -> Int {
        let s = max(1, min(speed, 4))
        return onCellular ? min(s, 2) : s
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, showOnOuterScreen, allowCellular, speed, autoLevels, floorDBm, ceilingDBm
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WaterfallSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        showOnOuterScreen = (try? c.decodeIfPresent(Bool.self, forKey: .showOnOuterScreen)) ?? d.showOnOuterScreen
        allowCellular = (try? c.decodeIfPresent(Bool.self, forKey: .allowCellular)) ?? d.allowCellular
        let s = (try? c.decodeIfPresent(Int.self, forKey: .speed)) ?? d.speed
        speed = (1...4).contains(s) ? s : d.speed
        autoLevels = (try? c.decodeIfPresent(Bool.self, forKey: .autoLevels)) ?? d.autoLevels
        floorDBm = (try? c.decodeIfPresent(Double.self, forKey: .floorDBm)) ?? d.floorDBm
        ceilingDBm = (try? c.decodeIfPresent(Double.self, forKey: .ceilingDBm)) ?? d.ceilingDBm
        if ceilingDBm <= floorDBm {
            floorDBm = d.floorDBm
            ceilingDBm = d.ceilingDBm
        }
    }
}
