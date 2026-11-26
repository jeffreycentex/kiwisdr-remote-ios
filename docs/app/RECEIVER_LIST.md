# Public receiver list (rx.linkfanel.net/kiwisdr_com.js)

Notes from a real copy fetched 2026-11-26 09:00 GMT (`docs/kiwisdr_com.js`,
887 KB, 835 receivers), for the Phase 2 "Find a receiver" feature.

## Format

- Plain `http://`. Four `//` comment lines (source, kiwisdr.com data
  timestamp, file generation timestamp), then `var kiwisdr_com =`, then a
  JSON-like array, then `;`.
- **Not strict JSON:** the array ends with a trailing comma (`},\n]`).
  Parse by taking the text from the first `[` to the last `]` and removing
  commas that directly precede `]` or `}` (outside strings), then decode.
- Every value is a **string**, including numbers (`"users":"1"`).
- Strings can contain escaped quotes and emoji (`sdr_hw` has emoji and U+2063
  separators); decode as UTF-8.

## Fields that matter

| Field | Example | Use |
|---|---|---|
| `name` | `0-30 MHz SDR New Braunfels TX N5SNT` | Title |
| `url` | `http://newbraunfels.proxy.kiwisdr.com`, `http://rgv.twrmon.net:8075` | Address. 833 http, 2 https. 397 are `*.proxy.kiwisdr.com`; 426 have **no port** |
| `gps` | `(29.67, -98.12)` | Lat, lon. All 835 parsed with `\(\s*-?num\s*,\s*-?num\s*\)`; one was `(0, 0)` (treat as unknown) |
| `grid` | `EL09rq` | Maidenhead; missing on 13 |
| `loc` | `Locator JO53CN` | Free text |
| `users` / `users_max` | `3` / `3` | 69 were full at fetch time; `users_max` mostly 8, 3 or 4 |
| `snr` | `31,19` | Two numbers (likely all-band, HF); show the first, sort by it |
| `antenna` | free text | Subtitle |
| `bands` | `0-30000000` | Hz range, in displayed frequency (transverters included); some start at 10 kHz/1.8 MHz, 22 go to 32 MHz |
| `freq_offset` | `0.000`, `110000.000` | kHz; non-zero means a transverter (4 receivers) |
| `status` / `offline` | `active` / `no` | All 835 were active and online: the list is already filtered |
| `updated` | `Thursday, 26-Nov-2026 08:57:24 GMT` | Staleness |
| `sw_version` | `KiwiSDR_v1.902` | Info |
| `id` | `40bd32c8d849` | Stable key for favorites |

## Implementation notes

- **Use the list URL as-is.** A URL with no port means port 80 (http) /
  443 (https); don't apply the desktop's "no port means 8073" rule, so build
  the `KiwiServer` from the parsed URL with an explicit port rather than via
  `KiwiServer(address:)`. On a `*.proxy.kiwisdr.com` host the proxy sends the
  client on to the right Kiwi and port (HTTP redirect during the upgrade,
  spec §11.4). Proxy hosts also answered directly on 8073 in testing.
- **Busy rollover.** A Kiwi owner can set "Next Kiwi URL redirect": when all
  its channels are busy, new connections get `MSG redirect=<url>` to another
  Kiwi (e.g. `mykiwi.com:8073` → `mykiwi.com:8074`), forming a chain. So a
  receiver listed as full (`users == users_max`) may still accept you via its
  chain. Don't hide full receivers; show them as "Full, may roll over" and
  sort them after ones with free channels. KiwiKit follows the redirect,
  with the spec's cycle protection (loop detection, more than 5 consecutive
  redirects is fatal), which matches the owner-side caution about A → B → A.
- **Redirect plus password:** KiwiKit (like the desktop) refuses to carry a
  password to a different host **or port**, so a rollover from `:8073` to
  `:8074` fails when a password is set. Decide in Phase 2 whether to allow a
  port-only change on the same host for `MSG redirect` (the Kiwi itself asked
  for it), keeping the host check.
- **Verify on a device:** URLSession's handling of an HTTP redirect during a
  WebSocket upgrade is unverified (KiwiKit's redirect delegate may not be
  called). Test with `swift run kiwikit-probe http://newbraunfels.proxy.kiwisdr.com`
  (no port) before relying on it.
- **Etiquette:** volunteer-run mirror, regenerated about hourly. Cache the
  file and its timestamp; refresh at most once an hour, and on demand with a
  pull-to-refresh that respects the same minimum.
- **Distance:** great-circle (haversine) from the user's location (Core
  Location, when-in-use) or a typed place (MapKit search / CLGeocoder) or a
  Maidenhead grid typed directly.
- **Filters:** minimum SNR; must cover a given frequency (`bands`, which
  transverter Kiwis already list in displayed frequencies, e.g. 110–142 MHz
  with offset 110 000 kHz); optionally "free channels only", off by default
  because of busy rollover.
- Sanity check with this copy: from New Braunfels, TX the nearest were the
  user's own N5SNT receiver (3 km), then Kiwis 86 km and 91 km away (Austin).
