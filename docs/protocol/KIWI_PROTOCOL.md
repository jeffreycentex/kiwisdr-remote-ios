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

Out of scope (the waterfall, `W/F`, is described separately in §14): extension (`EXT`) streams, IQ and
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

## 14. Waterfall (W/F) stream

Scope and provenance. Everything in this section comes from the vendored
kiwiclient library (v1.11, pinned commit 4eb733e) in the desktop repository.
**The desktop app itself never opens a waterfall socket**: its only stream
type is `SND` on both `main` and `origin/digitalmodes`, and the only
waterfall-related item in its own code is an unused `wf_cal` option
placeholder. The vendored copy also omits the upstream programs that drive
a waterfall (kiwirecorder, kiwiwfrecorder, microkiwi_waterfall), so the
library's waterfall *setup* routine is a no-op here; the reference setup
values below come from a disabled "REMOVE-ME" block inside it. Nothing in
this section has been checked against a real Kiwi (unlike §13). Items
marked **[U-n]** are open uncertainties, listed in §14.7. A Swift
implementation should treat this section as a starting point and verify it
with a capture before relying on any **[U]** item.

### 14.1 Socket, URL and authentication

| Item | Rule |
|---|---|
| Transport | Same as §1: one WebSocket per stream, same scheme/host/port rules, same handshake headers (§1.3), same redirect handling (§11.4), same 1 MiB / 1024-fragment limits. |
| Path | `/<timestamp>/W/F` (the stream name `W/F`, slash included, replaces `SND`). Example: `ws://kiwi.example.net:8073/1795700000/W/F`. Same optional `/wb` prefix and `?camp` suffix as audio; do not use them. |
| Timestamp | Built exactly as in §1.2. In kiwiclient both streams take the timestamp from one shared options value, so when one program opens audio and waterfall together **they carry the same timestamp**. Whether the server *requires* this (e.g. to pair the two sockets into one user) is not shown in the source **[U-1]**. Recommendation: use the identical timestamp for the SND and W/F sockets of one session, and generate a fresh one for both on a full reconnect. |
| One user, both sockets | The library supports both types on the same code path and a stream's type alone selects its URL; the README describes receiving "audio samples, IQ samples, S-meter and waterfall data". Opening W/F **alone** (without SND) is possible in the library (the type is per-object), but whether the server accepts a W/F-only user is not shown **[U-2]**. |
| Auth | **Yes, the W/F socket authenticates on its own.** Immediately after the upgrade it sends the same auth line as audio (§3), with the same encoding rules: `SET auth t=kiwi p=<p>` or `SET auth t=kiwi p=<p> ipl=<ipl>`. If `SET options=1` is used (kiwiclient's "no local" option) it is sent before auth, on each socket. The desktop never sends `options`; neither should iOS. |
| Errors | The same MSG error keys (§5.3: `badp`, `too_busy`, `redirect`, `down`) are parsed on W/F exactly as on SND. |

### 14.2 Connection sequence

| Step | Dir | Message | Notes |
|---|---|---|---|
| 1 | — | TCP (+TLS) connect, upgrade to `/<ts>/W/F` | As §2 steps 1–2. |
| 2 | C→S | `SET auth t=kiwi p=<p>[ ipl=<ipl>]` | First message, sent without waiting. |
| 3 | S→C | `MSG` items | Order server-defined. Keys that matter for W/F: `bandwidth`, `version_maj`, `version_min`, `wf_cal`, `freq_offset`, error keys, and finally `wf_setup`. Others are ignored as in §5.4. |
| 4 | S→C | `MSG wf_setup` | Flag with no value (kiwiclient only tests the name). **This is the trigger** for the waterfall setup burst, the W/F counterpart of `sample_rate` on SND. |
| 5 | C→S | Setup burst, in this order (reference values): | Sent back-to-back on receipt of `wf_setup`. |
| 5a | C→S | `SET zoom=0 cf=<kHz>` (or the old `start=` form, §14.3) | Zoom and centre. Reference block uses zoom 0, cf 0. |
| 5b | C→S | `SET maxdb=-10 mindb=-110` | |
| 5c | C→S | `SET wf_speed=1` | Reference comment: "1 Hz". |
| 5d | C→S | `SET interp=13` | "drop sampling + CIC compensation (Kiwi UI default)". |
| 5e | C→S | `SET wf_comp=0` or `SET wf_comp=1` | Not in the reference block; see §14.3. Recommended: always send it explicitly as part of the burst **[U-4]**. |
| 6 | C→S | `SET keepalive` | Sent right after the burst (library does this on `wf_setup`). |
| 7 | S→C | `W/F` frames (§14.4), then continuously | |

Rules:

- The audio-only commands are **not** sent on W/F: the library suppresses
  `SET mod=…` on a W/F stream; squelch, generator, AGC, noise blanker,
  `compression` and `AR OK` are sent only in reaction to SND-only keys.
- `version_maj`/`version_min` must have been received before the zoom/centre
  command is built, because they select the command form (§14.3). If they
  are still unknown at `wf_setup`, the library falls back to the old form.
  (If `sample_rate` or `audio_rate` ever arrived on a W/F socket the
  library's generic handler would react with SND commands; whether the
  server ever sends them on W/F is unknown **[U-3]**. Do not react to them
  on the W/F socket.)
- `bandwidth=<Hz>` sets the full span used for all zoom maths (§14.5);
  default before it arrives is 30 000 kHz.
- `wf_cal=<int>` is stored as the waterfall calibration value (dB), unless
  the user overrides it (§14.4).
- `mkr` is a waterfall-only key the library dispatches to a handler that the
  vendored copy does not contain; its format is unknown. Ignore it.
- **Streaming**: the library has no explicit "waterfall connected" state.
  Recommended definition: connected when the setup burst has been sent in
  reply to `wf_setup`; streaming once the first `W/F` frame arrives.

### 14.3 Commands

All are text frames starting with `SET `, one per frame, as in §1.4.
Placeholders: `%d` = decimal integer; `%f` = decimal with exactly six
fractional digits (e.g. `10000.000000`).

| Command | Template | Units / range | Notes |
|---|---|---|---|
| Zoom + centre (server ≥ v1.329) | `SET zoom=<z> cf=<kHz>` | `z` integer 0–14; `cf` kHz, six decimals | Version = maj + min/1000; the new form is used when that is ≥ 1.329. Example: `SET zoom=10 cf=10000.000000`. Live-changeable (re-send to pan/zoom). `cf` is passed through unchanged; whether it is baseband or includes `freq_offset` is not shown **[U-6]**. |
| Zoom + start (older servers) | `SET zoom=<z> start=<counter>` | `counter` integer, written with six decimals | Used when the server version is < 1.329 or unknown. `counter` = round(start_kHz ÷ full_span_kHz × 2^14 × 1024), where start_kHz = cf − span(z)/2 and must lie in 0…full_span. So the unit of `start` is **one bin at the maximum zoom** (full_span ÷ 16 777 216; 1.788 Hz for 30 MHz), not kHz and not a bin at the current zoom. Example below. |
| Display range | `SET maxdb=<int> mindb=<int>` | integer dB; reference −10 / −110 | Live-changeable in principle (it is a plain SET). What the server does with it (scales the 8-bit values, or only stores it for the UI) is not shown **[U-7]**. |
| Speed | `SET wf_speed=<n>` | 1–4 | The library maps a requested 0 to 1 and rejects anything outside 1–4. Only "1 = 1 Hz" is documented; 2–4 are faster, exact rates unknown **[U-8]**. |
| Compression | `SET wf_comp=<0|1>` | 0 = off, 1 = on | The library's decoding mode follows the last value it **sent** (there is no flag check, see §14.4). Its initial assumption is "compressed". |
| Bin reduction | `SET interp=<n>` | 0–4 or 10–14 | Requested −1 becomes 13. 13 = "drop sampling + CIC compensation", the Kiwi UI default. Meanings of the other values are not in the source **[U-9]**; use 13. |
| Keepalive | `SET keepalive` | — | As §9.1, see §14.6. |
| Auth | §3 | — | First message only. |

Worked example for the old `start=` form: full span 30 000 kHz, zoom 10,
desired centre 10 000 kHz. Span = 30 000 ÷ 2^10 = 29.296875 kHz; start =
10 000 − 14.6484375 = 9 985.3515625 kHz; counter = round(9 985.3515625 ÷
30 000 × 16 777 216) = 5 584 213; command `SET zoom=10 start=5584213.000000`.
The start actually obtained is 5 584 213 × 30 000 ÷ 16 777 216 =
9 985.350966 kHz (quantised to 1.788 Hz).

Live changes: the library has no special rule for W/F. Any of the above
except auth can be sent at any time after the setup burst. Coalesce rapid
pan/zoom gestures (send at most a few per second) as the desktop does for
tuning (§4.8).

### 14.4 W/F frame layout

Offsets are from the start of the WebSocket message. All multi-byte header
fields are **unsigned 32-bit little-endian**.

| Offset | Size | Field | Notes |
|---|---|---|---|
| 0 | 3 | ASCII `W/F` (0x57 0x2F 0x46) | Tag. |
| 3 | 1 | Skip byte | Skipped unread, like the byte after `MSG`. |
| 4 | 4 | x_bin (start bin) | u32 LE. Meaning not used by the library; most likely the frame's start position in the same max-zoom-bin unit as the `start=` counter **[U-10]**. |
| 8 | 4 | flags / x-zoom | u32 LE. A packed word of flags and the zoom level the frame was made at; the bit layout is not in the source **[U-10]**. |
| 12 | 4 | Sequence | u32 LE. |
| 16 | rest | Payload | Length is whatever remains. |

Payload, uncompressed (`wf_comp=0`): one **unsigned 8-bit** value per bin,
in increasing frequency order. Expected 1024 bytes (the library's bin count
is fixed at 1024).

Payload, compressed (`wf_comp=1`): IMA-ADPCM, the **same** algorithm,
tables and nibble order as audio (§7.1, §7.2: low nibble first, two
output values per byte), with these differences:

1. **The decoder is reset to predictor 0, index 0 at the start of every
   W/F frame** (contrast §7.3, where audio state carries over).
2. After decoding, the library **drops the last 10 decoded values** (its
   comment: "remove decompression tail"). The remaining values are the bins.
   Expected: 517 payload bytes → 1034 values → 1024 bins. Whether the 10
   padding values are really at the end (and not at the start) is not
   verified **[U-5]**.
3. The decoded values are signed 16-bit numbers but represent the same
   0–255 scale as the uncompressed bytes.

Choosing the decoding mode: the library does not look at any per-frame
flag; it decodes as compressed if it last sent `wf_comp=1` (or never sent
`wf_comp` at all), and as raw bytes after `wf_comp=0`. A more robust client
can also check the payload length: about 1024 bytes → uncompressed, about
517 → compressed **[U-4]**.

Value to dB: **not in the vendored source** **[U-11]**. The library hands
the 0–255 values to the application unconverted, and separately stores
`wf_cal` (from `MSG wf_cal=<int>`, unless overridden). Working hypothesis
to verify with a capture: dBm ≈ value − 255, optionally corrected by
`wf_cal`. For display only, mapping the value linearly to colour between
`mindb + 255` and `maxdb + 255` under that hypothesis is a safe start.

Worked example (uncompressed): message bytes
`57 2F 46 00 | 00 00 00 00 | 00 00 00 00 | 05 00 00 00 | 9B 9A …` (1040 bytes
total) → tag `W/F`, skip byte 0x00, x_bin 0, flags/zoom word 0, sequence 5,
bin 0 = 155, bin 1 = 154, … 1024 bins. Under the [U-11] hypothesis bin 0 is
about −100 dBm.

Worked example (compressed, first payload byte 0x07, decoder fresh at
0/0): low nibble 7 → step 7, index → 8, difference 0 + 7 + 3 + 1 = 11,
output 11; high nibble 0 → step 16 (table[8]), index → 7, difference 2,
output 13. So 0x07 yields bins 11, 13. Continue through the payload, then
drop the final 10 values.

### 14.5 Bins and frequency

| Quantity | Rule |
|---|---|
| Bins per frame | 1024 |
| Full span (zoom 0) | `bandwidth` ÷ 1000 kHz; 30 000 kHz until `bandwidth` arrives (captures show `bandwidth=30000000`) |
| Zoom range | 0–14 |
| Span at zoom z | full_span ÷ 2^z |
| Hz per bin | span ÷ 1024 |
| Frame start (requested) | cf − span/2 |
| Frequency of bin i (requested) | start + i × span ÷ 1024 (left edge of bin i; add half a bin for its centre) |
| Finest unit (`start=` / probably x_bin) | full_span ÷ 2^24 = 1.788 Hz for 30 MHz |

For a 30 MHz Kiwi:

| Zoom | Span (kHz) | Hz per bin |
|---|---|---|
| 0 | 30 000 | 29 296.9 |
| 1 | 15 000 | 14 648.4 |
| 2 | 7 500 | 7 324.2 |
| 3 | 3 750 | 3 662.1 |
| 4 | 1 875 | 1 831.1 |
| 5 | 937.5 | 915.5 |
| 6 | 468.75 | 457.8 |
| 7 | 234.375 | 228.9 |
| 8 | 117.1875 | 114.4 |
| 9 | 58.59375 | 57.2 |
| 10 | 29.296875 | 28.6 |
| 11 | 14.6484375 | 14.3 |
| 12 | 7.32421875 | 7.15 |
| 13 | 3.662109375 | 3.58 |
| 14 | 1.8310546875 | 1.79 |

Realigning after a change: the library itself does not detect when frames
start reflecting a new zoom/centre (it does not read the first two header
words). Recommended **[U-10]**: derive each frame's actual start frequency
and zoom from its own header (start = x_bin × full_span ÷ 2^24 kHz; zoom
from the flags/zoom word) and clear or shift the display whenever they
differ from the previous frame. Until that is verified, fall back to
clearing the display on sending a zoom/centre command and discarding frames
for about one frame period. The server may also clamp a requested centre so
the span stays inside 0…full_span, which is another reason to trust the
header over the request **[U-12]**. If the user's displayed frequencies
include the Kiwi's `freq_offset`, add it to these baseband values.

### 14.6 Rate, bandwidth, keepalive, closing, channels

| Item | Rule |
|---|---|
| Frame rate | Set by `wf_speed`; 1 ≈ 1 frame/s. Others unknown **[U-8]**. |
| Data rate | Per frame ≈ 1040 bytes uncompressed, ≈ 533 compressed (16-byte header + payload), plus WebSocket framing. At `wf_speed=1`: ≈ 1.0 KB/s or ≈ 0.5 KB/s. Scale by the actual frame rate for higher speeds. |
| Keepalive | `SET keepalive` on the W/F socket too: once after the setup burst, then while frames flow. The library intends "≤ 1 per second" but on W/F compares fractional seconds, so in practice it sends one keepalive **after every W/F frame** (on SND it correctly uses whole seconds). Recommended: a 1-second timer per socket, independent of frame arrival, as §9.2 recommends for audio. Each socket needs its own keepalives. |
| Read timeout | As §9.3 (10 s with no bytes → lost). At speed 1 a frame arrives about every second, so 10 s is still a sensible threshold. |
| Closing | Each socket is closed independently (same close procedure as §11.1). Nothing in the protocol layer closes the other socket. At the application level kiwiclient stops all streams together: when any worker's stream ends, a shared "run" flag is cleared and every other stream stops too. Whether the **server** drops W/F when the paired SND closes (or vice versa) is unknown **[U-13]**. Recommendation: treat the waterfall as subordinate to audio — close W/F whenever SND closes, and reconnect W/F only after SND is connected again (kiwiclient delays dependent streams by 3 s "to let snd/wf get established first"). A W/F failure should not tear down audio. |
| Channels | Not in the source **[U-14]**. Captures show `rx_chans=8` on SND; no waterfall-channel count was captured. |

### 14.7 Open uncertainties (waterfall)

1. **[U-1] Timestamp pairing.** kiwiclient gives both sockets the same
   timestamp because they share one options value; the source does not
   say whether the server needs it. Use the same value.
2. **[U-2] W/F without SND.** Not shown whether a Kiwi accepts a
   waterfall-only user, or whether it counts against `too_busy` separately.
3. **[U-3] SND keys on W/F.** Whether the server sends `audio_rate`/
   `sample_rate` on a W/F socket. Ignore them there.
4. **[U-4] Default compression and how to detect it.** The library assumes
   compressed until it sends `wf_comp=0` and never checks a flag. Send
   `wf_comp` explicitly; sanity-check by payload length (≈1024 vs ≈517).
5. **[U-5] Position of the 10 ADPCM padding values.** The library drops
   them from the **end**. If a capture shows the spectrum shifted by 10 bins
   relative to an uncompressed frame of the same settings, drop them from
   the start instead. Verify by comparing `wf_comp=0` and `wf_comp=1`
   frames.
6. **[U-6] `cf` baseband or offset.** For audio `freq=` is baseband
   (`freq_offset` removed, §4.4); the old `start=` maths only accepts
   0…full_span, implying baseband. Send baseband `cf` (subtract
   `freq_offset`).
7. **[U-7] Effect of `maxdb`/`mindb`.** Whether the server scales the
   payload by them. If changing them changes the payload values, the dB
   formula must account for it.
8. **[U-8] `wf_speed` 2–4 rates** and whether 0 (off) is accepted by the
   server (the library never sends 0).
9. **[U-9] `interp` values** other than 13.
10. **[U-10] Header words.** Meaning of x_bin and the bit layout of the
    flags/zoom word (likely zoom in the low bits and flags, possibly
    including a compression flag, in the high bits) are not in the source.
    Verify with a capture by changing zoom and centre.
11. **[U-11] Value → dBm.** Not in the vendored source; hypothesis
    value − 255 (+ `wf_cal` correction). Verify against the SND S-meter on a
    steady carrier.
12. **[U-12] Server clamping** of cf/zoom at band edges.
13. **[U-13] Cross-socket close behaviour** on the server side.
14. **[U-14] Channel accounting**: whether W/F uses one of the `rx_chans`
    receiver channels, a separate (possibly smaller) set of waterfall
    channels, or the SND user's channel.
15. **Frame size.** The library assumes 1024 bins; do not hard-code the
    payload length — size buffers from the received message.

### 14.8 Verified against real Kiwis (2026-11-26)

Two captures, v1.902, `bandwidth=30000000`, `freq_offset=0`: the LAN Kiwi
with SND and W/F on the same timestamp, and the kiwisdr.com proxy with
**W/F only**. Same results on both unless noted. These findings take
precedence over §14.1–14.7 where they differ.

| Item | Finding |
|---|---|
| U-2 W/F alone | **Accepted.** The proxy run opened only W/F and streamed normally. |
| Channel keys (U-14) | W/F receives `rx_chan=<n>` (the channel it was given: 4 in both runs), `wf_chans=3`, `wf_chans_real=3`, `wf_share=1`, `rx_chans=8`. The Kiwi was in the **"Full 8 channel" FPGA mode**: three waterfall cores are **shared across all 8 channels** (`wf_share=1`), so every channel gets a waterfall, with a speed penalty when many channels use high zoom, and maximum zoom limited to 11. In modes without sharing (`wf_share=0`), `wf_chans` is the number of channels that get a waterfall at all; a client must treat "no W/F frames" as a normal outcome there and keep audio running. |
| Other W/F-only keys | `wf_fft_size=1024`, `wf_fps=23`, `wf_fps_max=23`, `zoom_max=14`, `zoom_cap=11`, `kiwi_up=1`, `center_freq=15000000`, `extint_list_json`. **Usable maximum zoom = min(`zoom_max`, `zoom_cap`)**: `zoom_cap=11` is the Full 8 channel limit (15 kHz span). W/F does **not** get `audio_rate`/`sample_rate` (U-3 settled: never). The proxy W/F also got `load_cfg`/`load_dxcfg`/`load_dxcomm_cfg` (LAN W/F with SND did not). |
| Server echoes | After each zoom/centre command the server sends `MSG zoom=<z> start=<counter>`; after `wf_speed` it sends `MSG wf_fps=<n>`. Also `request_dx_update` after setup, and periodic `antsw_AntennaDenySwitching=0` (ignore). The echo is the authoritative view; use it with the frame header. |
| Byte 3 | 0x20 (space), as with `MSG`. |
| x_bin (U-10) | **The start of the frame in max-zoom bins** (full_span ÷ 2^24 units, same as `start=`). zoom 10 / cf 10000 → 5 584 213; zoom 5 / cf 7100 → 3 708 463 (6 631.25 kHz); zoom 0 → 0. Frame start kHz = x_bin × full_span_kHz ÷ 2^24. |
| word at 8 (U-10, U-4) | **Low bits = zoom; bit 16 (0x00010000) = payload is compressed.** Seen: `00000000`, `0000000a`, `0001000a`, `00000005`, `00000003`. Decode by this flag, not by what was last sent. |
| Compression (U-4) | `wf_comp=1` produced compressed frames at zoom 10 (517-byte payload, flag set) but **not at zoom 0** (still 1024 raw bytes, flag clear). So the server does not compress zoom 0. The server's default when `wf_comp` is never sent could not be determined (that phase was at zoom 0). Send `wf_comp` explicitly and decode by the flag. |
| ADPCM padding (U-5) | **The 10 extra values are at the start, not the end.** Decoded frames begin with a settling ramp (11, 41, 53, …); dropping the first 10 values gives the best match to the uncompressed frames of the same view (mean abs. difference 1.97 vs 3.15 for dropping the last 10, LAN; 2.15 vs 3.09, proxy). Decode 517 bytes → 1034 values, keep values 10…1033. Decoder reset per frame confirmed (identical ramp in every frame). |
| maxdb/mindb (U-7) | **No effect on the payload** (median 169.5 → 170.0 LAN, 169.2 → 169.2 proxy after shifting both by 20 dB). It is display-only; apply the colour range on the client. |
| Value → dBm (U-11) | **dBm per bin = value − 255 + wf_cal** (`wf_cal=-13` here). Check: integrating the bins over the 9.8 kHz AM passband around WWV 10 MHz with that formula gives −87.5 dBm; the SND S-meter median over the same seconds was −88.2 dBm (range −91.4 … −84.6). |
| Speed (U-8) | `wf_speed=1` → 1.0 frame/s; `wf_speed=4` → `MSG wf_fps=23`, measured 21.5 frames/s (LAN) and 19.3 (proxy). Speeds 2 and 3 not measured. |
| `start=` rounding | The server **rounds the counter down**: `cf=7100` at zoom 5 gives 3 708 463.79, echoed as `start=3708463`. Use floor, not round, when building the old `start=` form (this corrects §14.3). |
| Clamping (U-12) | zoom 3 with cf 300 kHz (start would be negative) → server clamps: echo `start=0`, frame x_bin 0. Trust the echo/header. |
| Change latency | Frames with the new header arrived 0.1–0.4 s (LAN) and about 1.2 s (proxy) after the command; frames in between still carry the old header. Realign by header, as §14.5 recommends. |
| Timestamps (U-1) | Same timestamp for SND and W/F worked; W/F with no SND also worked. Pairing is not required. |
| Data rate | Uncompressed at zoom 0 at speed 1: about 1.05 KB/s. At speed 4: about 22 KB/s uncompressed, about 11 KB/s compressed. |

Still open: U-6 (cf with a non-zero `freq_offset`, not testable here),
U-9 (other `interp` values), U-13 (server close behaviour across sockets),
the 4th-W/F-user behaviour, speeds 2–3, and the default compression at
zoom > 0.

---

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

### §14 (waterfall)

Paths as above; "client.py" is third_party/kiwiclient/kiwi/client.py at the
pinned kiwiclient commit (third_party/kiwiclient/REVISION). The vendored
kiwiclient is identical on `main` and `origin/digitalmodes`.

| Claim | Source location |
|---|---|
| Desktop never uses W/F; stream type SND only; `wf_cal` placeholder only (both branches) | kiwiremote/radio.py:122, 135 (main and origin/digitalmodes); no other W/F code in `git grep` of either branch outside third_party |
| Vendored set omits kiwirecorder etc.; pinned v1.11 | fetch_kiwiclient.py:17-19; third_party/kiwiclient/README.md:62-63, 79 |
| Path `/<ts>/W/F` from stream type; same `/wb`, `?camp` | client.py:161-163, 292-293 |
| Timestamp from shared options value | client.py:163; kiwiremote/radio.py:124 |
| README: audio, IQ, S-meter and waterfall streams | third_party/kiwiclient/README.md:7, 109 |
| Auth (and optional `SET options=1` first) sent on W/F too | client.py:887-892, 195-203 |
| Error keys parsed on any stream | client.py:475-498 |
| `wf_setup` triggers setup + keepalive | client.py:523-527 |
| Setup routine is a no-op; reference W/F values zoom 0/cf 0, maxdb −10/mindb −110, wf_speed 1 "1 Hz", interp 13 | client.py:852-864 |
| `SET mod` suppressed on W/F | client.py:334-335 |
| SND-only replies come from `audio_rate`/`sample_rate` handlers | client.py:503-514 |
| `bandwidth` sets full span (kHz); default 30 000 | client.py:288, 521-522 |
| `wf_cal` stored unless overridden | client.py:528-530 |
| `mkr` dispatched to a handler absent from the vendored file | client.py:501-502 (no definition in kiwi/) |
| Version = maj + min/1000; set when both known | client.py:428-432, 531-536 |
| `zoom=%d cf=%f` when ≥ 1.329, else `zoom=%d start=%f` with counter | client.py:377-382 |
| Span = full ÷ 2^zoom; MAX_ZOOM 14; 1024 bins | client.py:288-290, 384-387 |
| Counter formula and quantised start | client.py:389-395 |
| `SET maxdb=%d mindb=%d` | client.py:397-398 |
| `SET wf_comp=%d`, sets decode mode; initial assumption compressed | client.py:411-414, 244 |
| `SET wf_speed=%d`, 0→1, range 1–4 | client.py:416-420 |
| `SET interp=%d`, −1→13, ranges 0–4 / 10–14, comment | client.py:422-426 |
| W/F tag, skip 1 byte, keepalive per frame (fractional-second compare) vs SND whole seconds | client.py:559-571 |
| Header three u32 LE (x_bin, flags/x-zoom, seq), payload from +12 of body | client.py:732-734 |
| Compressed: decoder reset per frame, drop last 10; uncompressed: u8 per bin | client.py:738-744 |
| Same IMA decoder (tables, low nibble first) | client.py:36-95, 233 |
| Values handed to application unconverted | client.py:744, 840-844 |
| Close per socket; shared stream-closed queue | client.py:226, 894-908 |
| All streams stop together; 3 s delay for dependent streams | third_party/kiwiclient/kiwi/worker.py:31-32, 44, 124 |
| `bandwidth=30000000`, `rx_chans=8`, no waterfall-channel key in SND sessions | kiwisdr-remote-ios docs/protocol/captures/capture-adpcm-v1.902.jsonl |
