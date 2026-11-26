# KiwiSDR audio (SND) protocol: clean-room specification

Status: specification for the KiwiKit Swift package. Scope is a receive-only,
audio-only client. This document describes the behaviour of the reference
desktop client (KiwiSDR Remote Client, Python) and the wire protocol it speaks.
It contains no source code from that project. Where the reference client's
behaviour is a policy choice and not a protocol rule, this is said explicitly.

Conventions used below:

- "Client" is the iOS app; "server" or "Kiwi" is the KiwiSDR receiver.
- `C→S` means a message the client sends; `S→C` a message the server sends.
- Literal wire text is shown in `code`. Angle brackets such as `<freq>` are
  placeholders that the client substitutes; they are not sent.
- Integers in byte tables are unsigned unless marked "signed".
- "MUST" marks something the reference client relies on for correct
  operation. "SHOULD" marks reference-client behaviour that is recommended
  but not required by the protocol.

Out of scope: waterfall (`W/F`) streams, extension (`EXT`) streams, IQ and
stereo modes (only detection and skipping is described), "camp" (monitoring
another user's channel), rigctl, the desktop's HTTP API, digital-mode
decoding.

---

## 1. Overview and transport

### 1.1 Transport

The Kiwi speaks RFC 6455 WebSocket (version 13) on its HTTP port.

| Item | Value |
|---|---|
| Default port, plain | 8073 |
| Default port, TLS | 443 |
| Plain scheme | `ws://` (the user may type `http://`, `ws://` or a bare `host[:port]`) |
| TLS scheme | `wss://` (the user may type `https://` or `wss://`; either prefix turns TLS on) |
| IPv6 literals | written `[addr]:port` by the user; brackets removed for the socket |
| TLS certificate | MUST be verified against the system trust store with SNI = host name. An untrusted certificate or failed TLS handshake is a fatal (non-retried) error. |

Address parsing rules the desktop applies to the user's text: strip
surrounding whitespace; strip any one of the prefixes `http://`, `https://`,
`ws://`, `wss://` (case-insensitive; `https`/`wss` set TLS); drop everything
from the first `/` onwards; a single `:` separates host and port; if no port
is given, use 443 with TLS and 8073 without. Valid ports are 1–65535.

### 1.2 URL path

One WebSocket connection carries one stream. For audio the path is:

    /<timestamp>/SND

- `<timestamp>` is the current Unix time in whole seconds, as a decimal
  integer, truncated to 32 bits (value modulo 2^32). It is generated fresh
  for every connection attempt (including reconnects and periodic resets).
  Example: `/1795700000/SND`.
- The full URL is therefore e.g. `ws://kiwi.example.net:8073/1795700000/SND`
  or `wss://kiwi.example.net/1795700000/SND`.
- Other variants exist and MUST NOT be used by this client: a `/wb` prefix
  (wideband) and a `?camp` query suffix (camping on another channel). The
  waterfall stream uses `/W/F` in place of `/SND`.

### 1.3 HTTP upgrade request

The reference client sends exactly these headers (in this order):

| Header | Value |
|---|---|
| Request line | `GET /<timestamp>/SND HTTP/1.1` |
| `Host` | host name in lower case, followed by `:<port>` unless the port is 80. Note: the reference client appends `:443` even for TLS on 443. |
| `Upgrade` | `websocket` |
| `Connection` | `Upgrade` |
| `Sec-WebSocket-Key` | random 16 bytes, base64 |
| `Sec-WebSocket-Version` | `13` |

No `Origin`, `User-Agent`, cookie, sub-protocol or extension headers are
sent; per-message deflate is not requested. Using the platform WebSocket
stack (which may add `User-Agent`, `Origin` or deflate offers) is expected to
be fine but is not verified (see §12).

Expected response: `101` with `Upgrade: websocket`, `Connection: Upgrade` and
a correct `Sec-WebSocket-Accept`. Other statuses:

| Status | Client behaviour |
|---|---|
| 101 | Proceed. |
| 301, 307, 308 | HTTP redirect: read `Location`, close this socket, connect to the new location (rules in §11.4). |
| 404 from a host whose name contains both `proxy` and `kiwisdr.com` | Report "proxied Kiwi is not online"; treated as a retryable error. |
| Anything else (including 302) | Handshake error; retryable (§11). |

### 1.4 Frames and direction

| Direction | Frame type | Content |
|---|---|---|
| C→S | Text frames, masked (as RFC 6455 requires) | ASCII command lines, one command per frame, no terminator. All start with `SET `. |
| S→C | Binary frames (the reference client does not check the opcode; accept text frames too) | Every message starts with a 3-byte ASCII tag: `MSG`, `SND`, `W/F` or `EXT`. |

The client MUST NOT send binary frames.

Defensive limits used by the desktop: reject (and treat as a lost
connection) any incoming frame or reassembled message larger than 1 MiB, or
any message split into 1024 or more fragments.

---

## 2. Connection sequence

### 2.1 Ordered sequence

| Step | Dir | Message | Notes |
|---|---|---|---|
| 1 | — | TCP connect (timeout 10 s), then TLS if `wss`. | The same 10-second timeout then applies to every socket read for the life of the connection (§9.3). |
| 2 | C→S | HTTP upgrade (§1.3) | Follow HTTP redirects (§11.4). |
| 3 | C→S | `SET auth t=kiwi p=<p>` or `SET auth t=kiwi p=<p> ipl=<ipl>` | First message after the upgrade. Sent immediately, without waiting for anything from the server. Encoding in §3. |
| 4 | S→C | A series of `MSG` messages | Typical keys in this phase: `badp`, `too_busy`, `redirect`, `down`, `ip_limit`, `bandwidth`, `version_maj`, `version_min`, `freq_offset`, configuration blobs, `audio_rate`, `sample_rate`. Order is server-defined; handle any order. A real v1.902 Kiwi sends `sample_rate` **before** `audio_rate` (§13), so in practice step 8 happens before step 6. Errors (§5.3) can arrive here and end the attempt. |
| 5 | S→C | `MSG audio_rate=<n>` | Nominal audio rate, integer Hz. |
| 6 | C→S | `SET AR OK in=<n> out=44100` | `<n>` echoes the received `audio_rate` exactly. The `out` value is always the literal 44100 regardless of the device rate. |
| 7 | S→C | `MSG sample_rate=<f>` | Actual audio rate, decimal Hz (e.g. `12001.135`). This message is the trigger for the receiver setup in step 8. |
| 8 | C→S | Setup burst, in this order: | All sent back-to-back, immediately on receiving `sample_rate`. |
| 8a | C→S | `SET squelch=0 max=0` | Squelch off (§4). |
| 8b | C→S | `SET genattn=0` | Test generator attenuation. |
| 8c | C→S | `SET gen=0 mix=-1` | Test generator off. |
| 8d | C→S | `SET ident_user=<name>` | User name shown in the Kiwi user list (§4.3). |
| 8e | C→S | `SET mod=<m> low_cut=<lc> high_cut=<hc> freq=<kHz>` | Mode, passband, frequency (§4.4). |
| 8f | C→S | `SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50` | AGC (§4.5). |
| 8g | C→S | Noise-blanker commands, only if the blanker is enabled (§4.6). | |
| 8h | C→S | Noise-reduction / auto-notch commands, only if either is enabled (§4.7). | |
| 8i | C→S | `SET compression=0`, only if the user turned compression off (§7.5). | |
| 9 | — | The connection is now "connected and streaming" (§2.2). | |
| 10 | C→S | `SET keepalive` | Sent right after the setup burst, then per §9. |
| 11 | S→C | `SND` frames, continuously (§6). | Audio may already have started arriving before step 7; decode it the same way. |

There is no explicit server acknowledgement of `SET auth`. Success is
inferred: if no error key arrives and `sample_rate` does, authentication
succeeded. (The server may send `badp=0`; the reference client ignores it.)

### 2.2 "Connected and streaming"

The desktop declares the connection **connected** at the moment it has
finished sending the setup burst (step 8) in response to `sample_rate`. At
that moment it: records the actual sample rate, computes the receiver's
frequency limits (§4.4), configures its audio outputs for the new input
rate, and reports state *connected*. Before that point, any state change
(tune, DSP) is only stored; afterwards, changes are sent (§4.8).

Only after this point does the desktop reset its "consecutive redirects"
counter (§11.4) and start the session timers (§10).

### 2.3 Timing summary

| Item | Value |
|---|---|
| TCP connect timeout | 10 s |
| Socket read timeout (any phase) | 10 s with no bytes → connection lost (§9.3) |
| Wait for `sample_rate` | No dedicated timeout; bounded only by the 10 s read timeout |
| Setup burst | Sent synchronously, no pacing |

---

## 3. Authentication

### 3.1 Message format

    SET auth t=kiwi p=<P>
    SET auth t=kiwi p=<P> ipl=<IPL>

- `t=kiwi` is the client type for a normal listener (`t=admin` exists and is
  out of scope).
- `p` carries the receiver **access** password.
- `ipl` carries the **time-limit exemption** password (the Kiwi's daily
  per-IP time limit). The field is present only when the exemption password
  is non-empty.

### 3.2 Encoding rules (from the password-encoding fix)

The Kiwi splits the command into fields on spaces *before* URL-decoding each
value. Therefore each password MUST be percent-encoded before being placed in
the command:

1. Convert the password to UTF-8 bytes.
2. Leave these bytes unchanged: `A`–`Z`, `a`–`z`, `0`–`9`, `-`, `.`, `_`, `~`.
3. Replace every other byte (including space, `%`, `#`, `+`, `&`, `/`, `=`,
   `:`, `?`, `@` and every non-ASCII byte) with `%` followed by two
   **upper-case** hex digits. Space becomes `%20` (never `+`).

Then build the command:

| Access password | Exemption password | Wire text |
|---|---|---|
| empty | empty | `SET auth t=kiwi p=` (nothing after `p=`) |
| non-empty `A` | empty | `SET auth t=kiwi p=<enc(A)>` |
| non-empty `A` | non-empty `E` | `SET auth t=kiwi p=<enc(A)> ipl=<enc(E)>` |
| empty | non-empty `E` | `SET auth t=kiwi p=# ipl=<enc(E)>` |

The last row: when only an exemption password is supplied, `p` is set to a
single literal, **unencoded** `#`. This is a sentinel the server treats as
"no password"; it exists so that the `ipl` field is parsed correctly. A user
password that really is `#` is sent encoded as `%23` and is therefore not
confused with the sentinel.

Worked examples (verified by the reference client's tests):

| Password typed | Encoded field value |
|---|---|
| `space inside` | `space%20inside` |
| `literal%20percent` | `literal%2520percent` |
| `#` | `%23` |
| `plus+amp&` | `plus%2Bamp%26` |
| `kiwi-é` | `kiwi-%C3%A9` |
| `test password%23` | `test%20password%2523` |

### 3.3 What the desktop actually sends

The desktop has a single password field. Since the fix, it sends that one
value as **both** the access password and the exemption password. So with a
non-empty password the desktop always sends
`SET auth t=kiwi p=<enc(pw)> ipl=<enc(pw)>`, and with an empty password it
sends `SET auth t=kiwi p=`. The README states the reason: the one field
serves both for receiver access and for the daily IP time-limit exemption,
and the exemption only applies when it matches the password configured by
the receiver owner.

The iOS client needs two optional fields. Recommended mapping: use the table
in §3.2 with the two values independently. To reproduce the desktop exactly
when the user fills only one field, send that value in both `p` and `ipl`
(see §12 for why this is a judgement call).

### 3.4 Server replies

| Outcome | Server sends (`MSG`) | Client action |
|---|---|---|
| Success | Normal startup keys, then `audio_rate`, `sample_rate`. Possibly `badp=0`. | Continue (§2). Ignore `badp=0`. |
| Wrong access password, or all no-password channels busy | `badp=1` | Fatal, do not retry. Message: "Bad password, or all channels that don't require a password are busy." |
| Exemption password missing/wrong and the IP has used up its daily time | `ip_limit=<value>` | Fatal, do not retry. Stop processing immediately (§5.3). Message: "Receiver's daily IP time limit exceeded; enter its time-limit exemption password." |
| Other `badp` codes | `badp=2`…`badp=7` | See §5.3. |

Credentials MUST NOT be written to logs. The desktop logs the auth command
as "credentials redacted" and never stores the password.

---

## 4. Client commands

### 4.1 Command table

Every command the audio client sends. All are text frames.

| Command template | When | Parameters |
|---|---|---|
| `SET auth t=kiwi p=<P>[ ipl=<IPL>]` | Once, first, right after the upgrade | §3 |
| `SET AR OK in=<n> out=44100` | On each `audio_rate` message | `<n>` = integer from `audio_rate` |
| `SET squelch=0 max=0` | On `sample_rate`, before setup | Fixed values (squelch disabled) |
| `SET genattn=0` | On `sample_rate`, after squelch | Fixed |
| `SET gen=0 mix=-1` | Right after `genattn` | Fixed |
| `SET ident_user=<name>` | In the setup burst, first | §4.3 |
| `SET mod=<m> low_cut=<lc> high_cut=<hc> freq=<f>` | In the setup burst; and whenever mode, passband or frequency changes | §4.4 |
| `SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50` | In the setup burst, once | §4.5 |
| `SET nb ...` (several) | Setup burst if enabled; whenever the blanker settings change | §4.6 |
| `SET nr ...` (several) | When Noise Reduction or Auto Notch is switched | §4.7 |
| `SET compression=0` | End of setup burst, only if compression is off | §7.5 |
| `SET keepalive` | After the setup burst, then at most once per second while audio arrives | §9 |

Number formatting: all integers are plain decimal with an optional leading
`-`, no `+`, no thousands separators, no padding. Booleans are `1`/`0`.

Commands the reference client never sends in audio mode and which this
client SHOULD NOT send: `SET options=…`, `SET geo=…`, `SET de_emp=…`,
`SET MON_CAMP=…`, `SET STATS_UPD…`, `SET ext_no_keepalive`, any waterfall
command (`zoom`, `maxdb`, `wf_speed`, `wf_comp`, `interp`), and
`SET compression=1` (see §7.5).

### 4.2 Ordering constraints

- `SET auth` MUST be the first command.
- `SET AR OK` MUST be sent in response to `audio_rate`.
- Nothing receiver-related (`ident_user`, `mod`, `agc`, `nb`, `nr`,
  `compression`) may be sent before `sample_rate` has been received. If an
  error key arrives first (for example `ip_limit`), the attempt MUST stop
  without sending any of them (§5.3).
- In the noise-blanker group, `SET nb algo=1` MUST come first, because it
  clears all blanker enables on the server.
- In the noise-filter group, `SET nr algo=1` MUST precede the first
  `SET nr type=…` command on a connection, and is sent only once per
  connection.
- For each filter, its four `param` commands precede its `en=1` command.

### 4.3 User name

`SET ident_user=<name>`. The desktop uses the user's "user name" field,
whitespace-trimmed; if empty, it uses the default `kiwiremote`. The desktop
sends the name verbatim with no escaping (see §12: names containing spaces
or `%` are likely mis-parsed by the server; the safer choice is to
percent-encode with the §3.2 rules).

### 4.4 Mode, passband and frequency

    SET mod=<m> low_cut=<lc> high_cut=<hc> freq=<f>

Example: `SET mod=usb low_cut=200 high_cut=3000 freq=7074.000`

**Mode names** (lower case on the wire):

| UI mode | Wire `<m>` |
|---|---|
| USB | `usb` |
| LSB | `lsb` |
| AM | `am` |
| AMN | `amn` |
| AMW | `amw` |
| FMN | `nnfm` |

Note FMN maps to `nnfm` (narrow FM), not `nbfm`.

**Passband.** `<lc>` and `<hc>` are signed integers in Hz relative to the
carrier (tuned frequency). The UI holds one value, the *bandwidth* `W` in Hz,
and the edges are derived:

| Mode | low_cut | high_cut |
|---|---|---|
| USB | `200` | `200 + W` |
| LSB | `-(200 + W)` | `-200` |
| AM, AMN, AMW, FMN | `-floor(W/2)` | `+floor(W/2)` |

The 200 Hz SSB inner edge is a fixed desktop choice (keeps low digital-mode
tones, rejects hum/carrier leakage). For odd `W` the symmetric modes use
`W/2` rounded down for both edges.

`W` is clamped to 100…12000 Hz. A value of 0, negative or absent means "the
default for this mode".

**Default bandwidths** (and the resulting edges):

| Mode | Default `W` | low_cut | high_cut |
|---|---|---|---|
| USB | 2800 | 200 | 3000 |
| LSB | 2800 | -3000 | -200 |
| AM | 9800 | -4900 | 4900 |
| AMN | 5000 | -2500 | 2500 |
| AMW | 12000 | -6000 | 6000 |
| FMN | 6000 | -3000 | 3000 |

Mode-change rule: when the user picks a mode in the UI, the desktop sets the
bandwidth to that mode's default. When a mode change arrives without a
bandwidth (e.g. via automation) and the mode is the same as the current one,
the current bandwidth is kept; if the mode is different, the new mode's
default is used.

**Frequency.** The client stores frequency in integer Hz. On the wire,
`<f>` is in **kHz with exactly three decimals** (1 Hz resolution), e.g.
`7074.000`, `14070.500`, `198.000`.

The value sent is the *baseband* frequency: `f_kHz − freq_offset_kHz`, where
`freq_offset_kHz` is from the server's `freq_offset` message (default 0).
(Kiwis with a frequency offset, e.g. behind a transverter, display offset
frequencies but expect baseband in this command.)

**Frequency limits.** Before sending, clamp the frequency to
`[lo, hi]` where:

- `lo = max(1000 Hz, freq_offset_kHz × 1000)`
- `hi = (freq_offset_kHz + bandwidth_kHz) × 1000`, with `bandwidth_kHz` =
  value of the server's `bandwidth` message ÷ 1000 (the message is in Hz);
  default 30000 kHz until that message arrives.

If clamping changes the requested frequency, the desktop tunes the clamped
value, updates its displayed frequency to it, and shows an error such as
"X kHz is outside this receiver's range (lo–hi kHz); tuned Y kHz". Before
any connection the desktop accepts 1 kHz to 32 MHz; after connection it
validates new requests against the receiver's limits and rejects (not
clamps) out-of-range user input.

UI limits on the desktop: frequency 1.000–32000.000 kHz with 3 decimals;
steps 10, 100, 500 Hz, 1, 5, 9, 10, 100 kHz; bandwidth 100–12000 Hz in steps
of 100.

One `SET mod` command carries mode, passband and frequency together. There
is no separate frequency-only command; a frequency change resends `SET mod`
with the current mode and passband.

### 4.5 AGC and gain

The desktop exposes no AGC or RF/manual-gain controls. It sends exactly one
AGC command per connection, in the setup burst:

    SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50

| Field | Value | Meaning |
|---|---|---|
| `agc` | 1 | AGC on |
| `hang` | 0 | Hang off |
| `thresh` | -100 | AGC threshold, dB |
| `slope` | 6 | AGC slope, dB |
| `decay` | 1000 | Decay time, ms |
| `manGain` | 50 | Manual gain, dB (used only when `agc=0`) |

The desktop's output volume is applied locally, after decoding (a 0–2×
linear gain with a soft limiter); it is not a server command.

### 4.6 Noise blanker (Kiwi-side)

Settings exposed: enabled (default off), gate time `G` in microseconds
(100–5000, step 100, default 100), threshold `T` in percent (0–100,
default 50). Out-of-range values are rejected.

When the blanker is **enabled**, or any setting changes while it is enabled,
send all seven commands in this order:

| # | Command | Meaning |
|---|---|---|
| 1 | `SET nb algo=1` | Standard blanker algorithm. Clears all enables. |
| 2 | `SET nb type=0 param=0 pval=<G>` | Blanker gate, µs |
| 3 | `SET nb type=0 param=1 pval=<T>` | Blanker threshold, % |
| 4 | `SET nb type=0 en=1` | Blanker on |
| 5 | `SET nb type=2 param=0 pval=1` | Test "click" generator parameter (fixed) |
| 6 | `SET nb type=2 param=1 pval=1` | Test "click" generator parameter (fixed) |
| 7 | `SET nb type=2 en=0` | Test "click" generator off |

Example (defaults, enabled): `SET nb algo=1`, `SET nb type=0 param=0 pval=100`,
`SET nb type=0 param=1 pval=50`, `SET nb type=0 en=1`,
`SET nb type=2 param=0 pval=1`, `SET nb type=2 param=1 pval=1`,
`SET nb type=2 en=0`.

When the blanker is **disabled** after having been enabled on this
connection, send only `SET nb type=0 en=0`. If it was never enabled on this
connection, send nothing. Changing gate/threshold while disabled sends
nothing (the values are used the next time it is enabled).

The "applied" state is per connection: after any reconnect the client starts
from "nothing applied", so an enabled blanker is re-sent in full in the
setup burst.

### 4.7 Noise Reduction and Auto Notch (Kiwi-side, WDSP)

Two independent switches, both default off. On the wire they are filter
types of the same `nr` facility:

| Control | `type` |
|---|---|
| Noise Reduction | `0` |
| Auto Notch | `1` |

Procedure whenever the pair of switches differs from what was last applied
on this connection (initially both "off"):

1. If no `nr` command has been sent yet on this connection, send
   `SET nr algo=1` (selects WDSP; shared by both filters).
2. For type 0 then type 1, skipping any whose state did not change:
   - If turning **on**, send its four parameters then the enable:
     `SET nr type=<k> param=0 pval=64` (taps),
     `SET nr type=<k> param=1 pval=16` (delay),
     `SET nr type=<k> param=2 pval=8e-05` (gain),
     `SET nr type=<k> param=3 pval=0.125` (leakage),
     `SET nr type=<k> en=1`.
   - If turning **off**, send `SET nr type=<k> en=0`.

The `pval` values are formatted in shortest general form: the gain is the
literal text `8e-05` (not `0.00008`), the leakage is `0.125`, taps and delay
are `64` and `16`. These are the Kiwi web UI's defaults.

If both switches are off at connection time, nothing (not even
`SET nr algo=1`) is sent. The desktop advises leaving both off when feeding
digital decoders.

### 4.8 When live changes are sent

After "connected" (§2.2), changes made by the user are not sent from the UI
thread. The desktop's single connection worker, after processing each
incoming server message, (a) sends one `SET mod` if mode/passband/frequency
changed since the last send (only the latest state is sent; intermediate
values are coalesced), then (b) sends any needed noise-blanker and
noise-filter commands. Since audio frames arrive several times a second,
latency is one frame interval. An iOS client may send immediately instead,
but SHOULD coalesce rapid changes (e.g. while spinning a dial) and MUST only
send after "connected".

Changes made while not connected are stored and applied in the next setup
burst.

### 4.9 Squelch

The desktop does not expose squelch. It sends `SET squelch=0 max=0`
(squelch off) once per connection in response to `sample_rate`. The iOS
client should do the same.

---

## 5. Server text messages (`MSG`)

### 5.1 Framing

A server `MSG` message is:

| Offset | Size | Content |
|---|---|---|
| 0 | 3 | ASCII `MSG` |
| 3 | 1 | One separator byte; skip it without interpreting it |
| 4 | rest | ASCII body |

The body is a list of items separated by single space characters. Each
item is either:

- `name=value` — split at the **first** `=`; the value may itself contain
  `=`, or
- `name` alone — a flag with no value.

Several items can arrive in one message (e.g.
`ip_limit=1440,127.0.0.1 sample_rate=12000`). Process items strictly left to
right; if an item is fatal, stop and do not process the rest of the message
or any later message.

Values are **not** URL-decoded in general. Only these keys' values are
percent-decoded before use: `redirect`, `load_cfg`, `extint_list_json`.
Everything else is used as the raw text. Unknown keys MUST be ignored
(log at debug level).

### 5.2 Keys the audio client must handle

| Key | Value | Meaning / action |
|---|---|---|
| `audio_rate` | integer Hz, e.g. `12000` | Nominal audio rate. Reply `SET AR OK in=<value> out=44100`. |
| `sample_rate` | decimal Hz, e.g. `12001.135` | Actual audio sample rate. Store as the stream's input rate; perform the setup burst (§2 step 8); mark connected. If it arrives again later, treat it as a rate change (§8). |
| `bandwidth` | integer Hz, e.g. `30000000` | Receiver's frequency span. Upper tuning limit = this ÷ 1000 kHz (+ offset). |
| `freq_offset` | decimal kHz | Kiwi's configured frequency offset. Affects limits and the `freq=` value (§4.4). |
| `version_maj`, `version_min` | integers | Server version, informational (version = maj + min/1000, e.g. 1.826). |
| `badp` | integer code | Authentication result; non-zero is an error (§5.3). |
| `too_busy` | integer | All client slots are taken; value = number of slots. Retryable (§5.3). |
| `redirect` | percent-encoded URL | Server asks the client to go elsewhere (§11.4). |
| `down` | any | Server is down / not accepting connections. Fatal. |
| `ip_limit` | text (seen as `<minutes>,<ip>`) | Daily IP time limit exceeded and exemption not granted. Fatal (§3.4). The value is not interpreted. |

### 5.3 Error keys and client action

| Key and value | Meaning (desktop text) | Desktop action |
|---|---|---|
| `badp=0` | OK | Ignore |
| `badp=1` | Bad password OR all channels busy that don't require a password | Fatal: stop, state *failed* |
| `badp=2` | Still determining local interface address; try again in a few moments | Fatal: stop |
| `badp=3` | Admin connection not allowed from this IP | Fatal: stop |
| `badp=4` | No admin password set; can only connect from the Kiwi's local network | Fatal: stop |
| `badp=5` | No multiple connections from the same IP address | Retry after 5 s |
| `badp=6` | Database update in progress; try again after one minute | Retry after 5 s |
| `badp=7` | Another admin connection already open | Retry after 5 s |
| `too_busy=<n>` | All `<n>` client slots taken | State *busy*; retry after 15 s, indefinitely |
| `redirect=<url>` | Go to another server | Reconnect per §11.4 after 1 s |
| `down` | Server is down | Fatal: stop |
| `ip_limit=<…>` | Daily IP time limit exceeded | Fatal: stop immediately, before any setup command is sent; do not retry |

(`badp=2` being fatal on the desktop although its text says "try again" is
a desktop simplification; an iOS client may reasonably retry it.)

### 5.4 Keys to recognise and ignore

| Key | Notes |
|---|---|
| `load_cfg`, `load_dxcfg`, `load_dxcomm_cfg` | Large percent-encoded JSON configuration. Ignore. (`load_cfg` contains the receiver's GPS position; optional to use.) |
| `extint_list_json` | Percent-encoded JSON list of extensions. Ignore. |
| `audio_adpcm_state` | `<index>,<predictor>`; used only for camping. Ignore (see §7.3). |
| `camp`, `audio_camp`, `camp_disconnect`, `monitor` | Camping only. Ignore. |
| `wf_setup`, `wf_cal`, `mkr` | Waterfall only. Ignore. |
| `ext_client_init` | Extension streams only. Ignore. |
| `antsw_AntennaDenySwitching` and other `antsw_*` | Antenna switch extension. Ignore. |
| anything else | Ignore. |

### 5.5 Other tags

| Tag | Action |
|---|---|
| `SND` | Audio frame (§6). |
| `MSG` | As above. |
| `W/F` | Waterfall data; not expected on an SND connection. Ignore. |
| `EXT` | Extension data (`EXT` + 1 skip byte + space-separated, percent-encoded values). Ignore. |
| other | Ignore (log). |

---

## 6. SND binary frame layout

### 6.1 Normal mono frame

The whole WebSocket message:

| Offset | Size | Field | Encoding |
|---|---|---|---|
| 0 | 3 | Tag | ASCII `SND` (0x53 0x4E 0x44) |
| 3 | 1 | Flags | Bit field, see §6.2 |
| 4 | 4 | Sequence number | uint32, **little-endian** |
| 8 | 2 | S-meter raw | uint16, **big-endian** |
| 10 | n | Audio payload | §6.3 |

There is no skip byte after the `SND` tag (unlike `MSG`). The header is 10
bytes; the payload is the remainder of the message.

### 6.2 Flags byte

| Bit mask | Name | Meaning |
|---|---|---|
| 0x02 | ADC overflow | The receiver's ADC clipped. Informational (could drive an "OVL" indicator). |
| 0x08 | Stereo | Payload is 2-channel (IQ / stereo modes), with a GPS header. Never compressed. |
| 0x10 | Compressed | Payload is IMA-ADPCM (§7). If clear, payload is 16-bit PCM. |
| 0x80 | Little-endian | Uncompressed samples are little-endian. The reference client honours this bit only in camp mode; in normal mode it always decodes PCM as big-endian (§12). |
| 0x01, 0x04 | — | Observed set on the **first** frame of every connection on a v1.902 Kiwi (flags 0x15 compressed, 0x05 uncompressed), clear afterwards (§13). Meaning unknown; ignore. |
| others | — | Unused by the client; ignore. |

Decode each frame according to **its own** compressed flag, not according to
what the client last requested: frames already in flight when
`SET compression=0` is sent are still ADPCM.

### 6.3 Payload encodings (mono)

| Flags 0x10 | Payload | Samples per frame |
|---|---|---|
| set | IMA-ADPCM, 4 bits per sample, two samples per byte (§7) | 2 × n |
| clear | Signed 16-bit PCM, two's complement, **big-endian**, one channel | n ÷ 2 |

Output in both cases: signed 16-bit mono samples at the stream's
`sample_rate`. The desktop converts to floating point by dividing by 32768.

Frame size is not fixed by the protocol. The desktop's notes say frames
carry up to ~170 ms of audio (2048 samples, i.e. 1024 payload bytes, when
compressed), and elsewhere describe audio arriving "every ~40 ms". Handle
any size, including zero-length payloads.

### 6.4 S-meter / RSSI

    RSSI_dBm = 0.1 × raw − 127

where `raw` is the big-endian uint16 at offset 8. Example: raw 470 (0x01D6)
→ −80.0 dBm; raw 0 → −127.0 dBm; raw 1140 → −13.0 dBm.

Desktop presentation: the value is published at most every 100 ms (later
frames in that window are skipped for display), shown on a bar clamped to
−127…−13 dBm, with an S-unit label using the HF convention S9 = −73 dBm and
6 dB per S-unit below S9 (`S = max(0, 9 + round((dBm + 73) / 6))`), and
`S9+<n>` with `n = round(dBm + 73)` at or above −73 dBm (shown as plain `S9`
when `n` rounds to 0). Display "—" when not connected.

Note: kiwiclient's comments state that the first audio frame after
connecting is leftover from the previous user of the channel, so its RSSI is
not meaningful. The desktop does not discard it; an iOS client MAY ignore
the first frame's RSSI.

### 6.5 Recognising and skipping stereo / IQ frames

This client only requests mono modes, so stereo frames are not expected.
Defensively: if flag 0x08 is set, the frame is stereo. Its layout after the
10-byte header is:

| Offset (from start of message) | Size | Field |
|---|---|---|
| 10 | 1 | Last GPS solution (uint8) |
| 11 | 1 | Unused |
| 12 | 4 | GPS seconds, uint32 little-endian |
| 16 | 4 | GPS nanoseconds, uint32 little-endian |
| 20 | rest | Interleaved I,Q (or L,R) 16-bit samples, never compressed |

So stereo frames carry a **10-byte GPS header** after the normal 10-byte
header (20 bytes total before samples). The client SHOULD skip (drop)
stereo frames without touching the ADPCM decoder state. Modes that produce
them are `iq`, `drm`, `sas`, `qam`.

### 6.6 Worked examples

**Uncompressed frame**, sequence 5, −80 dBm, four samples
(0, 8000, −8000, 32767):

| Bytes (hex) | Meaning |
|---|---|
| `53 4E 44` | `SND` |
| `00` | Flags: uncompressed, mono |
| `05 00 00 00` | Sequence 5 (little-endian) |
| `01 D6` | raw 470 → 0.1 × 470 − 127 = −80.0 dBm |
| `00 00` | sample 0 |
| `1F 40` | sample +8000 |
| `E0 C0` | sample −8000 |
| `7F FF` | sample +32767 |

Full message (18 bytes):
`53 4E 44 00 05 00 00 00 01 D6 00 00 1F 40 E0 C0 7F FF`.

**Compressed frame**, first frame of a connection (decoder at its initial
state), sequence 0, −80 dBm, payload `77 77 08`:

Full message (13 bytes): `53 4E 44 10 00 00 00 00 01 D6 77 77 08`.

Decoding (low nibble first, standard IMA tables, state starts at
predictor 0, index 0):

| Byte | Nibble | Step used | Output sample | New index |
|---|---|---|---|---|
| 0x77 | low 7 | 7 | 11 | 8 |
| 0x77 | high 7 | 16 | 41 | 16 |
| 0x77 | low 7 | 34 | 104 | 24 |
| 0x77 | high 7 | 73 | 240 | 32 |
| 0x08 | low 8 | 157 | 221 | 31 |
| 0x08 | high 0 | 143 | 238 | 30 |

Output: six samples `11, 41, 104, 240, 221, 238`; decoder state after the
frame is predictor 238, index 30, and carries into the next frame (§7.3).

---

## 7. IMA-ADPCM as used by the Kiwi

### 7.1 Algorithm

Standard IMA/DVI ADPCM decoding with the public 89-entry step-size table
(7 … 32767) and the standard 8-entry index-adjust table
(−1, −1, −1, −1, 2, 4, 6, 8, indexed by the low 3 bits of the code). For each
4-bit code:

1. Take `step` from the table at the *current* index.
2. Update the index by the adjust value for the code; clamp to 0…88.
3. Difference = `step>>3`, plus `step` if bit 2 set, plus `step>>1` if bit 1
   set, plus `step>>2` if bit 0 set; negate if bit 3 set.
4. New predictor = old predictor + difference, clamped to −32768…32767.
5. Output the new predictor as the sample.

(This is the textbook decoder; the implementer should use the public
standard tables.)

### 7.2 Nibble order

Each payload byte holds two samples. The **low nibble** (bits 0–3) is
decoded **first**, then the **high nibble** (bits 4–7). Every byte produces
exactly two samples; there is no header, no per-frame predictor/index
preamble, and no padding nibble.

### 7.3 Decoder state lifetime

- Initial state at the start of every connection: predictor 0, index 0.
- State (predictor and index) **persists across SND frames** for the life of
  the WebSocket connection. It is NOT reset per frame.
- A new connection (reconnect, periodic reset) starts again from 0/0.
- No flag in the SND header resets the decoder. If frames switch from
  compressed to uncompressed (after `SET compression=0`), the desktop leaves
  the decoder state untouched; it is simply not used for PCM frames.
- The `audio_adpcm_state=<index>,<predictor>` message is used by the
  reference client only to preset the decoder when camping on another
  channel; in normal mode it is ignored and so should be here (§12).
- Contrast (do not copy into SND): waterfall frames reset their decoder per
  frame. Audio does not.

Because state carries over, a dropped or skipped *compressed* frame would
desynchronise the decoder until the predictor drifts back; WebSocket over
TCP does not drop frames, so this only matters if the client itself
discards compressed frames (it should not; decode every compressed frame,
even if its audio is then discarded).

### 7.4 Output format

Signed 16-bit integer samples, mono, at `sample_rate`.

### 7.5 Enabling and disabling compression

- Compression (ADPCM) is the server's default; the reference client never
  sends `SET compression=1`. With compression "on" (desktop default) the
  client sends nothing.
- To disable: send `SET compression=0`, as the last command of the setup
  burst. The desktop only offers this as a per-connection option ("ADPCM
  uses about one quarter of the uncompressed bandwidth"); it is not changed
  mid-session.
- Regardless, always decode each frame by its flags byte (§6.2).

---

## 8. Sample rate

| Quantity | Source | Typical value | Use |
|---|---|---|---|
| Nominal rate | `MSG audio_rate=<int>` | 12000 | Only echoed back in `SET AR OK in=<int> out=44100` |
| Actual rate | `MSG sample_rate=<decimal>` | e.g. 12001.135 | The true input rate of the decoded audio; parse as floating point |

- The client MUST treat `sample_rate` (not `audio_rate`) as the input rate.
  It is not an integer, and differs slightly between receivers.
- The client MUST resample from `sample_rate` to the output device rate
  (e.g. 48000 Hz on iOS). The `out=44100` in `SET AR OK` does **not** make the
  server resample; it is a fixed literal.
- The server's clock and the device's clock drift relative to each other.
  The desktop compensates with a streaming resampler whose ratio is trimmed
  by at most ±0.5 % by a slow PI controller on its playback buffer level
  (target ~200 ms buffered). An iOS client needs some equivalent drift
  compensation for long sessions, or it will slowly under- or over-run.
- `sample_rate` is learned per connection. After a reconnect it may differ;
  the desktop reconfigures its outputs if it changed (and starts a new
  recording file part if the rate changed).

---

## 9. Keepalive and timeouts

### 9.1 Keepalive message

    SET keepalive

### 9.2 When it is sent

1. Once, immediately after the setup burst (after `sample_rate`).
2. Thereafter, upon receiving an `SND` frame, if the current wall-clock
   second (integer Unix seconds) differs from the second in which the last
   SND-triggered keepalive was sent. Net effect: about one keepalive per
   second while audio flows.

The desktop has **no independent keepalive timer**: if audio stops arriving,
it stops sending keepalives. An iOS client SHOULD instead send
`SET keepalive` on a 1-second timer while connected (this cannot be worse,
and keeps the session alive during audio stalls). It MUST NOT exceed
roughly one per second.

### 9.3 Client-side timeout

The desktop's socket has a 10-second timeout that applies to every read.
If no bytes at all arrive for 10 s (in any phase), the connection is treated
as lost and the reconnect policy applies (§11). Recommended for iOS: if no
SND frame arrives for 10 s after "connected", or no message at all for 10 s
before it, close and reconnect.

### 9.4 Server-side inactivity timer

The Kiwi disconnects clients that stop sending keepalives, and Kiwis may
also have an operator-configured inactivity timeout and per-session limits.
The sources do not show the exact timeout values or any specific message
for these kicks (§12). As observed by the desktop's code, a server kick
appears as the server closing the WebSocket (§11.2); the client must not
rely on a preceding `MSG`.

---

## 10. Session limits

There are two independent mechanisms. Keep them separate:

- **Server-enforced**: the Kiwi's daily per-IP time limit (configured by
  the operator). Exceeding it yields `MSG ip_limit=…` on connection, which is
  fatal. The exemption password (`ipl=` in `SET auth`, §3) is the way past it.
- **Client-imposed politeness policy** (desktop feature): a 45-minute
  session limit without a password and a 15-second disconnect every
  120 minutes. The server sends nothing for these; the client does it on its
  own timers.

### 10.1 Desktop policy defaults

| Rule | Default | Behaviour |
|---|---|---|
| Limit with a password | none | Session runs until the user disconnects |
| Limit without a password | 45 min | Then close any recording, disconnect, stop |
| Periodic reset | every 120 min | Disconnect, wait 15 s, reconnect; recording continues |
| Local exemption | on | No limit and no reset for receivers on loopback, private (10/8, 172.16/12, 192.168/16, fc00::/7) or link-local addresses |

All values are configurable (minutes; 0 disables). Per-connection overrides
of the limit and the reset interval take precedence over everything,
including the local exemption.

### 10.2 Exact timer rules

- "With a password" means the (single) password field was non-empty when
  connecting.
- Locality is decided once per session, from the IP address actually
  connected to (after connecting), not from the host name typed. IPv4-mapped
  IPv6 addresses are unwrapped first; any IPv6 zone suffix is removed.
- The session starts at the first time the state becomes *connected*
  (§2.2), not at the button press.
- **Limit**: fires when `now − first_connected_time ≥ limit`. This is
  wall-clock time since the first connection of the session; it keeps
  counting through automatic reconnects and through periodic-reset pauses.
  When it fires: the session is marked ended ("session limit"), any recording
  is stopped and closed, the connection is closed, state goes to idle, and
  the status shows "Session limit of 45 min reached; disconnected [and
  recording closed]". No automatic reconnect follows.
- **Periodic reset**: fires when currently connected and
  `now − latest_connected_time ≥ reset interval`, where
  `latest_connected_time` is updated every time the state becomes
  *connected* (so any automatic reconnect restarts the 120-minute count).
  When it fires: status "Periodic session reset: reconnecting in 15 s", the
  connection is closed (cleanly, like a user disconnect), but the session
  and any recording continue. After 15 s, a completely new connection is
  made to the session's original server (new URL timestamp, new auth, new
  ADPCM state, full setup burst with the current tune/DSP state). The reset
  counter is incremented.
- Timers are evaluated every 0.5 s. The limit check takes priority over the
  reset check.
- During a reset pause or a reconnect, a running WAV recording receives
  silence for the gap when audio resumes (up to 30 minutes per gap), so file
  position keeps matching wall-clock time.
- With default settings and no password, the 45-minute limit always fires
  before the first 120-minute reset.

### 10.3 Recommendation for iOS with two password fields

Treat the session as "with a password" if either the access password or the
exemption password is non-empty (the desktop's single field plays both
roles). Run the same timers. Remember that the 45-minute limit is the app's
own courtesy rule; the server's limit is signalled only by `ip_limit`.

---

## 11. Disconnect and errors

### 11.1 Client-initiated disconnect

What the desktop does when the user disconnects (and at session limit or
periodic reset):

1. Stop the worker from sending further commands.
2. Shut down the TCP socket in both directions (this unblocks the read).
3. The worker then attempts to send a WebSocket Close frame with status
   **1001 (Going Away)** without waiting for the server's Close reply, and
   closes the socket. (After step 2 the Close frame usually cannot be sent;
   the desktop ignores that error.)

Error paths (busy, bad password, etc.) close the same way: Close 1001
without waiting for a reply, then close the socket.

Recommended for iOS: send Close 1001, wait briefly (≤ 0.5 s) for the reply,
then cancel the task. Do not send any `SET` command to say goodbye; none
exists.

### 11.2 Server-initiated close

| Event | Desktop interpretation | Action |
|---|---|---|
| Server sends a WebSocket Close frame | "server closed the connection cleanly" | Reconnect after 5 s |
| TCP reset / EOF without Close | "server closed the connection unexpectedly" | Reconnect after 5 s |
| Read timeout 10 s | Connection lost | Reconnect after 5 s |
| Oversized frame/message (§1.4) | Connection lost | Reconnect after 5 s |

The desktop does not inspect the WebSocket close code or reason. Server
kicks for inactivity or its own time limits therefore look like a clean
close and trigger a reconnect; if the server then refuses on reconnect
(e.g. `ip_limit` or `badp=1`), that refusal is fatal and stops the loop.

### 11.3 States and reconnect policy

Connection states shown to the user:

| State | Meaning |
|---|---|
| idle | Not trying to connect |
| connecting | First attempt in progress |
| connected | Audio flowing (§2.2) |
| reconnecting | Link lost; retrying |
| busy | Server full (`too_busy`); retrying |
| failed | Gave up; last error shown |

Each attempt is a completely fresh connection (new socket, new URL
timestamp, new auth, decoder reset, DSP "applied" state reset).

| Cause | Delay before next attempt | Gives up? |
|---|---|---|
| Lost connection, server close, read timeout, socket/OS error, handshake error (non-101 status), `badp=5/6/7`, any unexpected error | 5 s | No, retries indefinitely |
| `too_busy` | 15 s | No, retries indefinitely (state stays *busy*) |
| `redirect` MSG | 1 s | After more than 5 consecutive redirects without reaching *connected*: fail ("too many redirects") |
| `badp=1..4`, `down`, `ip_limit` | — | Yes: *failed* |
| TLS certificate untrusted / TLS handshake failure | — | Yes: *failed* |
| HTTP redirect loop or more than 5 HTTP redirects | — | Yes: *failed* |
| Redirect refused for security (§11.4) | — | Yes: *failed* |
| User disconnect / session limit | — | Stops; state *idle* (not failed) |

The README summarises this as: retry after 5 seconds, or after 15 seconds
when the receiver is busy; a bad password or invalid TLS certificate stops
retries. The desktop counts automatic reconnects per session for display.

### 11.4 Redirects

Two kinds exist.

**HTTP redirects during the upgrade** (status 301/307/308 + `Location`):

- Parse `Location`. Allowed schemes: `http`, `https`, `ws`, `wss`, or none
  (relative/host-less). Any other scheme: fatal.
- If a scheme is present: TLS = scheme is `https` or `wss`; port = the URL's
  port, else 443 (TLS) or 80 (plain). If no scheme: keep TLS and use the
  URL's port, else keep the current port.
- Host = the URL's host, else keep the current host.
- Security checks (both fatal): (a) refuse a redirect from TLS to plaintext;
  (b) if a password is set, refuse a redirect to a different host or port
  (host compared case-insensitively with any trailing `.` removed) — "connect
  to it explicitly". The README: redirects cannot downgrade TLS or forward a
  password to a different hostname or port.
- Loop protection: keep a list of hops visited during this attempt
  (`[https://]host:port`). Revisiting a hop → fatal "appears to be offline
  (redirect loop …)" (this happens with proxy.kiwisdr.com hosts bouncing
  307s while the Kiwi is offline). More than 5 hops → fatal "too many
  redirects".
- Redirects are followed within the same attempt, re-generating nothing but
  the socket (same path/timestamp).

**`MSG redirect=<url>`** after the upgrade:

- Percent-decode the value and parse it as a URL. If it has no host, the
  desktop simply retries the current server after 5 s.
- TLS = scheme is `https`/`wss` if a scheme is given, else unchanged.
- Port = the URL's port; else, if TLS is unchanged, the current port; else
  443 for TLS or 8073 for plain.
- Apply the same two security checks as above (fatal if violated).
- Replace the current server with the new host/port/TLS (keep password and
  user name), wait 1 s, and connect.
- Count consecutive `redirect` messages; the counter resets only after an
  attempt reaches *connected*. More than 5 → fatal.

---

## 12. Open uncertainties

Each item below could not be settled from the sources. Implement
defensively as suggested.

1. **Server close codes and kick messages.** The sources never inspect
   WebSocket close codes or reasons, and contain no `MSG` key for
   inactivity, admin kick or the server's own session time limit. Log any
   close code/reason and any unknown `MSG` keys; treat closes as retryable,
   but cap rapid repeated server closes (e.g. back off after several closes
   within a minute) to avoid hammering a Kiwi that keeps kicking.
2. **Server inactivity timeout value.** Unknown. Send `SET keepalive` on a
   1 s timer while connected (§9.2).
3. **`ip_limit` value format.** Only seen in the reference client's test
   server as `<minutes>,<ip>` (e.g. `1440,127.0.0.1`). Do not parse it; treat
   the key's presence as fatal.
4. **Exactly what `ipl` the server expects when the user has an access
   password but no exemption password**, and whether sending the access
   password as `ipl` (desktop behaviour) is ever harmful. The desktop's
   choice is deliberate per its README. For two separate fields, follow
   §3.2; when only one field is filled, duplicating it into both `p` and
   `ipl` reproduces the desktop.
5. **Which password(s) count as "with a password" for the 45-minute rule**
   when there are two fields: a policy choice (§10.3).
6. **User-name encoding.** The desktop sends `ident_user` verbatim. Given
   that the Kiwi tokenises on spaces before URL-decoding (the stated reason
   for the password fix), names with spaces or `%` are probably mangled.
   Recommend percent-encoding the name with the §3.2 rules; verify against a
   real Kiwi.
7. **Endianness flag (0x80) on non-camp mono PCM.** The desktop always
   decodes uncompressed mono as big-endian and ignores bit 0x80 outside camp
   mode. Recommended: decode big-endian when 0x80 is clear and
   little-endian when it is set (identical to the desktop whenever the
   server leaves 0x80 clear, which is what the desktop assumes).
8. **`audio_adpcm_state`.** The desktop ignores it outside camp mode. If a
   real Kiwi sends it at the start of a normal session, presetting the
   decoder from it before the first compressed frame is plausible but
   unverified; default to ignoring it (decoder starts at 0/0) as the desktop
   does.
9. **The separator byte after `MSG`.** The desktop skips one byte without
   checking it (its test server sends 0x00). Always skip exactly one byte.
10. **Server→client frame opcode.** The desktop's test server uses binary
    frames and the desktop ignores the opcode. Accept both text and binary.
11. **Frame size and rate.** Not fixed by the protocol (desktop comments
    mention ~40 ms and up to ~170 ms / 2048 samples compressed). Size
    buffers dynamically.
12. **Compression default.** The desktop assumes ADPCM is on by default and
    never sends `SET compression=1`. If a server ever streams PCM without
    being asked, decoding by the per-frame flag handles it.
13. **Extra handshake headers from the iOS WebSocket stack** (`User-Agent`,
    `Origin`, `Sec-WebSocket-Extensions: permessage-deflate`) are not
    exercised by the desktop. Expected to be harmless; if a Kiwi rejects the
    upgrade, retry without extensions.
14. **`badp=2`** ("still determining local interface address") is fatal on
    the desktop although the message invites a retry; retrying after a
    delay is reasonable.
15. **Session-limit clock.** The desktop documentation calls the 45-minute
    limit "total connected time", but the timer measures wall-clock time
    since the first *connected* state, including reconnect gaps and reset
    pauses. This spec describes the code's behaviour.
16. **First-frame RSSI.** kiwiclient comments that the first frame is stale
    from the previous channel user; the desktop does not discard it.
    Optional to ignore.

---

## 13. Verified against a real Kiwi (v1.902)

Two 10-second sessions were recorded on 2026-11-26 against a KiwiSDR running
v1.902 (10 MHz AM, 9800 Hz passband, no password) with
`KiwiKit/Tools/kiwi_capture.py`. Sanitized captures are in `captures/`.
Findings:

| Item | Observed |
|---|---|
| Handshake | `101 Switching Protocols` with only `Upgrade`, `Connection`, `Sec-WebSocket-Accept`. |
| Frame type | All server frames binary (opcode 2), each message unfragmented. |
| MSG order | `is_multi_core` (empty value), then `sample_rate=11998.987141`, then ~30 keys, then `audio_rate=12000` about 20 ms later. The setup burst therefore goes out before `SET AR OK`. |
| MSG byte 3 | Always 0x20 (space). |
| Empty values | `is_multi_core` and `cfg_loaded` arrive with no `=value`; treat as empty string. |
| Success marker | `badp=0` arrives on success; ignore it. |
| Local receiver | `is_local=4,1,0` (comma list). Informational; may help decide the local-receiver exemption (§10). |
| Percent-encoding | `last_community_download` uses lower-case hex (`%3a`): decoders must be case-insensitive. |
| Large messages | `load_cfg` ≈ 19.5 KB, `load_dxcfg` ≈ 47 KB, `load_dxcomm_cfg` ≈ 40 KB, each in one frame. Under the 1 MiB limit. |
| SND size | 1034 bytes: 10 header + 1024 payload. 2048 samples per compressed frame (~5.8 frames/s), 512 per uncompressed frame (~23 frames/s). |
| Sequence | uint32 little-endian, starting at 1. |
| Flags | First frame 0x15 (compressed) / 0x05 (uncompressed), then 0x10 / 0x00. Bits 0x01 and 0x04 unknown. |
| S-meter | raw 340 → −93.0 dBm, steady across frames. |
| PCM byte order | Big-endian confirmed (little-endian decoding is noise). |
| ADPCM | Low nibble first and state carried across frames from 0/0 confirmed: the decoded compressed stream matches the uncompressed stream's level and spectrum (AC RMS 1919 vs 1795; first-difference/RMS 1.25 vs 1.23). High-nibble-first or per-frame reset do not. |
| First frame | Its payload starts with ~90 zero bytes then audio (leftover from the channel). It **must** be fed through the ADPCM decoder; starting the decoder at frame 2 corrupts the stream. |
| Keepalive | `SET keepalive` about once per second held the connection for 10 s with no server complaint. |
| Not seen | No `too_busy`, `down`, `ip_limit`, redirect or server close in these sessions. |

**Through the public kiwisdr.com proxy** (`ws://newbraunfels.proxy.kiwisdr.com:8073`, same Kiwi, 15 s each):

| Item | Observed |
|---|---|
| Behaviour | Identical handshake, message order, frame size and payload format to the LAN sessions. The proxy rewrites nothing visible. |
| `is_local` | `4,0,0` through the proxy versus `4,1,0` on the LAN: the **second** field is the "client is on the Kiwi's local network" flag. |
| `audio_init` | `0` through the proxy versus `1` on the LAN. Meaning unknown; informational. |
| Timing | Handshake ~0.25–0.34 s; first audio ~0.9–1.1 s after connect. Frame arrival steady (compressed: mean 171 ms apart, max 186 ms; uncompressed: mean 43 ms, max 69 ms). |
| TLS | `https://` / port 443 to this Kiwi: TCP connection refused. TLS is an optional Kiwi feature and is off here; a refused connection on 443 should be reported as "this receiver may not support TLS", not as a generic network error. |

**Proxy port 80 and busy rollover** (verified 2026-11-26):

| Item | Observed |
|---|---|
| Port 80 on a proxy host | `ws://newbraunfels.proxy.kiwisdr.com:80/<ts>/SND` gets `307 Temporary Redirect` with `Location: http://newbraunfels.proxy.kiwisdr.com:8073/<ts>/SND`: same host and path, port 8073. The public receiver list gives proxy URLs without a port (port 80), so clients meet this redirect in normal use. |
| URLSession | Calls `willPerformHTTPRedirection` for the WebSocket upgrade; KiwiKit's checks run (verified with `kiwikit-probe`). |
| Busy rollover | A Kiwi owner can set "Next Kiwi URL redirect": when all channels are busy, new listeners are redirected (typically to another port on the same address), forming a chain the owner must keep acyclic. |
| KiwiKit deviation | §11.4's password rule refuses a host **or port** change. KiwiKit refuses only a **host** change (and any TLS → plaintext downgrade), so a password still never leaves the host the user typed, while the proxy's 80 → 8073 redirect and same-address rollover work with a password. |

**TLS through a reverse proxy** (`wss://kiwi.x26.de:443`, a third-party public Kiwi, v1.902, 5 s):

| Item | Observed |
|---|---|
| Front end | The `101` came from `Server: openresty` (nginx) terminating TLS on 443 and forwarding to the Kiwi. Its headers differ in case and order (`Connection: upgrade`); compare header values case-insensitively. The certificate validated against the system trust store. |
| Timing | Handshake 1.25 s (TLS plus distance); first audio 2.3 s after connect. |
| Protocol | Same as plain `ws://`: `sample_rate` before `audio_rate`, 1034-byte frames, first-frame flags 0x15, ADPCM low-nibble-first with carried state (decoded audio statistics match the other captures). |
| Differences | No `is_multi_core` key. `load_cfg`, `load_dxcfg`, `load_dxcomm_cfg` and `cfg_loaded` were each sent **twice**, the second time after `audio_rate`. The client must tolerate repeats of any key. |
| `is_local` | `0,1,0`: the second field is 1 even though the client is on the internet, because the Kiwi sees the reverse proxy's local address. So `is_local` reflects what the **server** believes and is not proof the client is local. Use it only as a hint; it must not by itself exempt a session from the client's own limits (§10). |

## Appendix A. Claim → source location (for the reviewer)

Paths are relative to the desktop repository root
(`kiwisdr-remote-client`, branch `main` unless noted). "055a9a8" refers to
commit 055a9a8 (branch `origin/digitalmodes`); line numbers marked
"dm" are in `kiwiremote/radio.py` at `origin/digitalmodes`.

| Claim | Source location |
|---|---|
| URL path `/<ts>/SND`, optional `/wb` and `?camp` | third_party/kiwiclient/kiwi/client.py:163; kiwiremote/radio.py:151-152 |
| Timestamp = Unix seconds & 0xFFFFFFFF, generated per attempt | kiwiremote/radio.py:124, 467 |
| TLS wrap, SNI, system store + certifi, fatal TLS errors | kiwiremote/radio.py:85-107, 167-168, 58-60, 509-512 |
| Address parsing, default ports 8073/443, IPv6 brackets | kiwiremote/state.py:112-136 |
| Socket timeout 10 s (connect and reads) | kiwiremote/radio.py:123, 166 |
| Handshake headers (Host w/o :80, no Origin, key, version 13) | third_party/kiwiclient/kiwi/wsclient.py:266-298, 42-56 |
| Host header appends :443 for TLS (secure flag passed false) | third_party/kiwiclient/kiwi/wsclient.py:270, 51-53 |
| No extensions requested by default | third_party/kiwiclient/kiwi/wsclient.py:247, 283-293 |
| 301/307/308 redirect, 404 proxy check, other non-101 error | third_party/kiwiclient/kiwi/wsclient.py:316-322 |
| Client frames masked, text | kiwiremote/radio.py:188-191; client.py:193 |
| Server message tags MSG/SND/W/F/EXT, 3-byte tag | client.py:214-217, 550-583 |
| 1 MiB / 1024 fragment limits | kiwiremote/radio.py:70-82 |
| Auth is first message; `t=kiwi` | client.py:887-892; kiwiremote/radio.py:117 (admin=False) |
| Auth formats, `#` sentinel when password empty and ipl non-empty | client.py:195-203 |
| Percent-encoding with no safe chars applied before sentinel logic | 055a9a8 kiwiremote/radio.py (dm 202-205) |
| Desktop sends the one password as both p and ipl | 055a9a8 kiwiremote/radio.py (dm 114) |
| Encoding examples (space, percent, #, +&, é) | 055a9a8 tests/test_api.py:144-154 |
| Example `test%20password%2523` | 055a9a8 tests/test_gui_smoke.py:131 |
| README rationale for p+ipl | 055a9a8 README.md:63 |
| `ip_limit` fatal, stops before setup, no retry | 055a9a8 kiwiremote/radio.py (dm 207-212); 055a9a8 tests/test_api.py:165-172 |
| `ip_limit=1440,127.0.0.1 sample_rate=12000` in one MSG | 055a9a8 tests/fake_kiwi.py:165 |
| Auth logged redacted | kiwiremote/radio.py:195-199; README.md:157 |
| `audio_rate` → `SET AR OK in=<n> out=44100` | client.py:503-504, 370-371 |
| `sample_rate` → squelch, gen, setup, keepalive | client.py:505-514, 354-355, 373-375 |
| Setup order: ident_user, mod, agc, DSP, compression=0, ready | kiwiremote/radio.py:203-213 |
| "Connected" set on rx ready; limits, rate, state | kiwiremote/radio.py:212-213, 549-560 |
| Redirect counter reset after rx_ready | kiwiremote/radio.py:530-531 |
| Tune/DSP applied between incoming messages, coalesced | kiwiremote/radio.py:7-10, 474-484 |
| `SET ident_user=<name>` verbatim; default `kiwiremote` | client.py:205-206; kiwiremote/state.py:105, 136; kiwiremote/service.py:186 |
| `SET mod=… low_cut=%d high_cut=%d freq=%.3f`, mode lowercased | client.py:313-338 (335) |
| Baseband = freq − freq_offset; range check | client.py:295-311, 543-544 |
| Mode map incl. FMN→nnfm | kiwiremote/state.py:11-18 |
| Default bandwidths | kiwiremote/state.py:32-40 |
| SSB edge 200 Hz; passband 100–12000; edge formulas | kiwiremote/state.py:44-79 |
| Mode-change bandwidth rules | kiwiremote/state.py:89-97; kiwiremote/gui.py:815-822 |
| Frequency clamp lo/hi, clamp report | kiwiremote/radio.py:215-227, 580-586; client.py:288, 521-522 |
| Default limits 1 kHz–32 MHz before connect; reject out-of-range | kiwiremote/state.py:51-52; kiwiremote/radio.py:389-393; kiwiremote/service.py:224-227 |
| UI: 3 decimals, 1–32000 kHz, steps, bandwidth spin | kiwiremote/gui.py:35, 272-275, 304 |
| AGC command and fixed values | client.py:350-352; kiwiremote/radio.py:208 |
| Output gain local, soft limiter | kiwiremote/sinks.py:333-334, 396; gain 0–2 validated in kiwiremote/service.py on origin/digitalmodes |
| Noise blanker 7-command sequence | client.py:357-365 |
| NB enable/disable/apply-on-change rules | kiwiremote/radio.py:229-238, 241 |
| NB ranges and defaults | kiwiremote/service.py:240-245; kiwiremote/state.py:42; kiwiremote/gui.py:383-387 |
| NR algo=1 once, params 64/16/0.00008/0.125 formatted %g, en | kiwiremote/radio.py:240-256 |
| type 0 = Noise Reduction, type 1 = Auto Notch | kiwiremote/radio.py:248 with 359-361 (tuple order denoise, auto_notch); kiwiremote/gui.py:456 |
| NR/AN default off; advice for decoders | README.md:74-75; kiwiremote/gui.py:673 |
| Squelch only `SET squelch=0 max=0` | client.py:509, 354-355 |
| `SET compression=0` only when off; never `=1` | kiwiremote/radio.py:210-211; client.py:400-406 |
| Compression GUI option, ~quarter bandwidth | kiwiremote/gui.py:234-235, 773 |
| MSG skip 1 byte; space-split; split at first `=` | client.py:551-552, 585-592 |
| Only redirect/load_cfg/extint_list_json unquoted | client.py:437-443, 478-479 |
| Keys bandwidth, version, freq_offset, audio_adpcm_state, camp keys | client.py:515-548 |
| badp codes 1–7 texts and error categories | client.py:480-494 |
| badp 1–4 fatal, 5–7 retry | kiwiremote/radio.py:509-519 (codes 5–7 raise the connection-error category, caught by the retry branch at 513-519) |
| too_busy, redirect, down handling | client.py:476-479, 495-496; kiwiremote/radio.py:485-512 |
| SND header: flags u8, seq u32 LE, smeter u16 BE, data at +7 of body | client.py:594-597 |
| RSSI = 0.1·raw − 127 | client.py:598 |
| Flag bit values | client.py:220-223 |
| Decode by per-frame compressed flag | kiwiremote/radio.py:258-263 |
| Uncompressed PCM big-endian unless camping+LE flag | client.py:667, 726-728 |
| Stereo: 10-byte GPS header (u8,u8,u32 LE,u32 LE), never compressed; stereo modes | client.py:316, 704-706 |
| ADPCM: low nibble first | client.py:87-95; tests/fake_kiwi.py:62 |
| ADPCM step/index update order, clamping | client.py:70-85 |
| Decoder created once per stream, never reset for SND; initial 0/0 | client.py:61-64, 233; kiwiremote/radio.py:468 (new stream per attempt) |
| Preset from audio_adpcm_state only in camp | client.py:545-548, 603-614 |
| W/F decoder reset per frame (contrast) | client.py:738-741 |
| Frame size notes (~40 ms; up to 170 ms / 2048 samples) | kiwiremote/radio.py:9; kiwiremote/sinks.py:345-346 |
| PCM → float ÷ 32768 | kiwiremote/sinks.py:334 |
| S-meter publish every 0.1 s | kiwiremote/radio.py:49, 588-594 |
| S-meter display range and S-units | kiwiremote/gui.py:48-54, 244-246, 1024-1029 |
| First RSSI stale comment; desktop disables S-meter-only mode so the frame is not discarded | client.py:616-624; kiwiremote/radio.py:120 |
| Sample rate used as input rate for sinks | kiwiremote/radio.py:550, 604-606 |
| Drift compensation ±0.5 %, 200 ms target | kiwiremote/sinks.py:244-272 |
| New file part on rate change | README.md:155; kiwiremote/radio.py:573-574 |
| Keepalive text; after setup; ≤1/s on SND frames; no timer | client.py:211-212, 514, 559-563 |
| Session policy defaults and semantics | kiwiremote/service.py:6-18, 46-51, 149-163 |
| Limit from first CONNECTED, wall-clock; reset from latest CONNECTED | kiwiremote/service.py:134-147, 385-427 |
| Tick every 0.5 s; limit before reset | kiwiremote/service.py:42, 378-407 |
| Reset reconnects to session's original spec | kiwiremote/service.py:402, 425-426 |
| Local exemption rules | kiwiremote/service.py:62-72; docs/API.md:143-146 |
| README / API policy text | README.md:159-164; docs/API.md:134-147 |
| Silence gap fill ≤ 30 min | kiwiremote/radio.py:47, 562-578; README.md:156 |
| Disconnect: shutdown socket, join, close 1001 no wait | kiwiremote/radio.py:429-444, 533-537; client.py:894-908 |
| Server close clean/unexpected → reconnect | client.py:910-925; kiwiremote/radio.py:513-519 |
| States list | kiwiremote/radio.py:38-44 |
| Delays 5 s / 15 s / 1 s; MAX redirects 5 | kiwiremote/radio.py:46-50, 485-508 |
| README retry summary | README.md:151-152 |
| HTTP redirect handling, loop detection, scheme/port rules | kiwiremote/radio.py:149-184 |
| Redirect security checks | kiwiremote/radio.py:63-67 |
| MSG redirect port/TLS rules, counter, delay | kiwiremote/radio.py:490-508 |
