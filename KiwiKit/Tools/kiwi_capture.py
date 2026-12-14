#!/usr/bin/env python3
"""Record a short KiwiSDR audio session for KiwiKit's protocol checks and test fixtures.

Standard library only. Written from docs/protocol/KIWI_PROTOCOL.md; not derived
from kiwiclient. Credentials are never written to the capture.

Examples:
  python3 kiwi_capture.py 10.0.99.161:8073 --seconds 10 --out capture-adpcm.jsonl
  python3 kiwi_capture.py 10.0.99.161:8073 --no-compression --out capture-pcm.jsonl
  KIWI_PASSWORD=secret python3 kiwi_capture.py kiwi.example.net:8073
  python3 kiwi_capture.py 10.0.99.161:8073 --waterfall --with-audio --out capture-wf-lan.jsonl
  python3 kiwi_capture.py kiwi.example.net:8073 --waterfall --out capture-wf-only.jsonl

--waterfall opens a /<ts>/W/F socket (spec section 14) and walks through a fixed
set of phases (compression, zoom, centre, dB range, speed, band edge) so the
open questions in section 14.7 can be settled from one file. --with-audio also
opens the SND socket with the same timestamp and logs its S-meter.

Output: one JSON object per line: {"t": seconds, "dir": "tx"|"rx"|"info", ...}.
"""

import argparse
import base64
import json
import os
import socket
import ssl
import struct
import sys
import threading
import time

UNRESERVED = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
BIG_KEYS = {"load_cfg", "extint_list_json", "cfg", "load_dxcfg", "load_dxcomm_cfg"}
MODES = {"usb": ("usb", 2800), "lsb": ("lsb", 2800), "am": ("am", 9800),
         "amn": ("amn", 5000), "amw": ("amw", 12000), "fmn": ("nnfm", 6000)}


def enc(text):
    return "".join(chr(b) if b in UNRESERVED else "%%%02X" % b for b in text.encode("utf-8"))


def passband(mode, width):
    if mode == "usb":
        return 200, 200 + width
    if mode == "lsb":
        return -(200 + width), -200
    return -(width // 2), width // 2


class WebSocket:
    def __init__(self, host, port, tls, path):
        raw = socket.create_connection((host, port), timeout=10)
        if tls:
            raw = ssl.create_default_context().wrap_socket(raw, server_hostname=host)
        self.sock = raw
        self.sock.settimeout(10)
        self.send_lock = threading.Lock()
        key = base64.b64encode(os.urandom(16)).decode()
        host_header = host.lower() if port == 80 else "%s:%d" % (host.lower(), port)
        request = ("GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\n"
                   "Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\n"
                   "Sec-WebSocket-Version: 13\r\n\r\n" % (path, host_header, key))
        self.sock.sendall(request.encode())
        header = b""
        while b"\r\n\r\n" not in header:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("closed during handshake")
            header += chunk
        head, self.buffer = header.split(b"\r\n\r\n", 1)
        self.status_line = head.split(b"\r\n")[0].decode(errors="replace")
        self.response_headers = head.decode(errors="replace").split("\r\n")[1:]
        if " 101 " not in self.status_line + " ":
            location = [h for h in self.response_headers if h.lower().startswith("location:")]
            detail = " (%s)" % location[0] if location else ""
            raise ConnectionError("handshake failed: " + self.status_line + detail)

    def _read(self, n):
        while len(self.buffer) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("connection closed")
            self.buffer += chunk
        data, self.buffer = self.buffer[:n], self.buffer[n:]
        return data

    def send(self, opcode, payload):
        mask = os.urandom(4)
        length = len(payload)
        if length < 126:
            header = struct.pack("!BB", 0x80 | opcode, 0x80 | length)
        elif length < 65536:
            header = struct.pack("!BBH", 0x80 | opcode, 0xFE, length)
        else:
            header = struct.pack("!BBQ", 0x80 | opcode, 0xFF, length)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        with self.send_lock:
            self.sock.sendall(header + mask + masked)

    def send_text(self, text):
        self.send(0x1, text.encode())

    def receive(self):
        """Return (opcode, payload) for one complete message; answers pings."""
        message, first_opcode = b"", None
        while True:
            b0, b1 = self._read(2)
            fin, opcode, length = b0 & 0x80, b0 & 0x0F, b1 & 0x7F
            if length == 126:
                length = struct.unpack("!H", self._read(2))[0]
            elif length == 127:
                length = struct.unpack("!Q", self._read(8))[0]
            if length > 1 << 20:
                raise ConnectionError("frame over 1 MiB")
            mask = self._read(4) if b1 & 0x80 else None
            payload = self._read(length)
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            if opcode == 0x9:
                self.send(0xA, payload)
                continue
            if opcode == 0x8:
                return opcode, payload
            if opcode != 0x0:
                first_opcode = opcode
            message += payload
            if fin:
                return first_opcode, message

    def close(self):
        try:
            self.send(0x8, struct.pack("!H", 1001))
        except OSError:
            pass
        self.sock.close()


def parse_address(text):
    text = text.strip()
    tls = False
    for prefix in ("https://", "wss://", "http://", "ws://"):
        if text.lower().startswith(prefix):
            tls = prefix in ("https://", "wss://")
            text = text[len(prefix):]
            break
    text = text.split("/", 1)[0]
    if text.startswith("["):
        host, _, rest = text[1:].partition("]")
        port = int(rest[1:]) if rest.startswith(":") else (443 if tls else 8073)
    elif ":" in text:
        host, port = text.rsplit(":", 1)
        port = int(port)
    else:
        host, port = text, 443 if tls else 8073
    return host, port, tls


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("address", help="host[:port], or http(s)://host:port")
    parser.add_argument("--seconds", type=float, default=10)
    parser.add_argument("--freq", type=float, default=10000.0, help="kHz (default 10000, WWV)")
    parser.add_argument("--mode", choices=sorted(MODES), default="am")
    parser.add_argument("--width", type=int, help="passband width in Hz (default per mode)")
    parser.add_argument("--no-compression", action="store_true", help="send SET compression=0")
    parser.add_argument("--full-frames", type=int, default=40,
                        help="SND frames to record with full payload; later ones header only")
    parser.add_argument("--out", default="kiwi-capture.jsonl")
    parser.add_argument("--waterfall", action="store_true",
                        help="capture the W/F stream through the section 14 test phases")
    parser.add_argument("--with-audio", action="store_true",
                        help="with --waterfall: also open SND (same timestamp), tuned to --freq")
    parser.add_argument("--phase-seconds", type=float, default=6.0,
                        help="with --waterfall: seconds per test phase")
    args = parser.parse_args()
    if args.waterfall:
        return waterfall_main(args)

    password = os.environ.get("KIWI_PASSWORD", "")
    exemption = os.environ.get("KIWI_EXEMPTION_PASSWORD", "")
    host, port, tls = parse_address(args.address)
    path = "/%d/SND" % (int(time.time()) % (1 << 32))
    start = time.monotonic()
    out = open(args.out, "w")

    def log(direction, **fields):
        record = {"t": round(time.monotonic() - start, 4), "dir": direction}
        record.update(fields)
        out.write(json.dumps(record) + "\n")

    log("info", url="%s://%s:%d%s" % ("wss" if tls else "ws", host, port, path),
        mode=args.mode, freq_khz=args.freq, compression=not args.no_compression)
    try:
        ws = WebSocket(host, port, tls, path)
    except (OSError, ConnectionError) as error:
        log("info", error="connect failed: %s: %s" % (type(error).__name__, error))
        log("info", done=True, snd_frames=0)
        out.close()
        print("Connect failed (%s: %s); recorded in %s" % (type(error).__name__, error, args.out))
        return 1
    log("info", handshake=ws.status_line, headers=ws.response_headers)

    def send(command, redact=False):
        ws.send_text(command)
        log("tx", text="SET auth t=kiwi [credentials redacted]" if redact else command)

    if password and exemption:
        auth = "SET auth t=kiwi p=%s ipl=%s" % (enc(password), enc(exemption))
    elif exemption:
        auth = "SET auth t=kiwi p=# ipl=%s" % enc(exemption)
    elif password:
        auth = "SET auth t=kiwi p=%s" % enc(password)
    else:
        auth = "SET auth t=kiwi p="
    send(auth, redact=bool(password or exemption))

    wire_mode, default_width = MODES[args.mode]
    low, high = passband(args.mode, args.width or default_width)
    streaming, frames, last_keepalive = False, 0, 0.0
    try:
        while time.monotonic() - start < args.seconds:
            opcode, data = ws.receive()
            if opcode == 0x8:
                code = struct.unpack("!H", data[:2])[0] if len(data) >= 2 else None
                log("rx", kind="close", code=code, reason=data[2:].decode(errors="replace"))
                break
            tag = data[:3]
            if tag == b"MSG":
                body = data[4:].decode("utf-8", errors="replace")
                for pair in body.split(" "):
                    key, _, value = pair.partition("=")
                    if key in BIG_KEYS or len(value) > 500:
                        log("rx", kind="msg", key=key, value_len=len(value), opcode=opcode,
                            byte3=data[3])
                    else:
                        log("rx", kind="msg", key=key, value=value, opcode=opcode, byte3=data[3])
                    if key == "audio_rate":
                        send("SET AR OK in=%s out=44100" % value)
                    elif key == "sample_rate" and not streaming:
                        send("SET squelch=0 max=0")
                        send("SET genattn=0")
                        send("SET gen=0 mix=-1")
                        send("SET ident_user=%s" % enc("kiwikit-capture"))
                        send("SET mod=%s low_cut=%d high_cut=%d freq=%.3f"
                             % (wire_mode, low, high, args.freq))
                        send("SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50")
                        if args.no_compression:
                            send("SET compression=0")
                        send("SET keepalive")
                        last_keepalive = time.monotonic()
                        streaming = True
            elif tag == b"SND":
                frames += 1
                record = {"kind": "snd", "n": frames, "len": len(data), "opcode": opcode,
                          "header_hex": data[:10].hex()}
                if frames <= args.full_frames:
                    record["hex"] = data.hex()
                log("rx", **record)
                if streaming and time.monotonic() - last_keepalive >= 1.0:
                    send("SET keepalive")
                    last_keepalive = time.monotonic()
            else:
                log("rx", kind="other", tag=tag.decode(errors="replace"), len=len(data))
    except (OSError, ConnectionError) as error:
        log("info", error=str(error))
    finally:
        ws.close()
        log("info", done=True, snd_frames=frames)
        out.close()
    print("Wrote %s (%d SND frames)" % (args.out, frames))


# ---------------------------------------------------------------- waterfall

def auth_command(password, exemption):
    if password and exemption:
        return "SET auth t=kiwi p=%s ipl=%s" % (enc(password), enc(exemption))
    if exemption:
        return "SET auth t=kiwi p=# ipl=%s" % enc(exemption)
    if password:
        return "SET auth t=kiwi p=%s" % enc(password)
    return "SET auth t=kiwi p="


class Recorder:
    """Thread-safe JSONL writer shared by the W/F and SND sockets."""

    def __init__(self, path):
        self.out = open(path, "w")
        self.start = time.monotonic()
        self.lock = threading.Lock()

    def now(self):
        return time.monotonic() - self.start

    def log(self, direction, **fields):
        record = {"t": round(self.now(), 4), "dir": direction}
        record.update(fields)
        with self.lock:
            self.out.write(json.dumps(record) + "\n")
            self.out.flush()

    def close(self):
        with self.lock:
            self.out.close()


def msg_pairs(data):
    for pair in data[4:].decode("utf-8", errors="replace").split(" "):
        key, _, value = pair.partition("=")
        if key:
            yield key, value


def log_msg(rec, stream, key, value):
    if key in BIG_KEYS or len(value) > 500:
        rec.log("rx", stream=stream, kind="msg", key=key, value_len=len(value))
    else:
        rec.log("rx", stream=stream, kind="msg", key=key, value=value)


def keepalive_loop(ws, stop, rec, stream):
    while not stop.wait(1.0):
        try:
            ws.send_text("SET keepalive")
        except OSError as error:
            rec.log("info", stream=stream, error="keepalive: %s" % error)
            return


def snd_worker(args, host, port, tls, path, auth, redact, rec, stop, ready):
    """Minimal audio session: tune to --freq and log every frame's S-meter."""
    try:
        ws = WebSocket(host, port, tls, path)
    except (OSError, ConnectionError) as error:
        rec.log("info", stream="snd", error="connect failed: %s: %s" % (type(error).__name__, error))
        ready.set()
        return
    rec.log("info", stream="snd", handshake=ws.status_line)

    def send(command, shown=None):
        ws.send_text(command)
        rec.log("tx", stream="snd", text=shown or command)

    send(auth, "SET auth t=kiwi [credentials redacted]" if redact else None)
    wire_mode, default_width = MODES[args.mode]
    low, high = passband(args.mode, args.width or default_width)
    frames, started = 0, False
    try:
        while not stop.is_set():
            opcode, data = ws.receive()
            if opcode == 0x8:
                rec.log("rx", stream="snd", kind="close", reason=data[2:].decode(errors="replace"))
                break
            if data[:3] == b"MSG":
                for key, value in msg_pairs(data):
                    log_msg(rec, "snd", key, value)
                    if key == "audio_rate":
                        send("SET AR OK in=%s out=44100" % value)
                    elif key == "sample_rate" and not started:
                        send("SET squelch=0 max=0")
                        send("SET genattn=0")
                        send("SET gen=0 mix=-1")
                        send("SET ident_user=%s" % enc("kiwikit-capture"))
                        send("SET mod=%s low_cut=%d high_cut=%d freq=%.3f"
                             % (wire_mode, low, high, args.freq))
                        send("SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50")
                        send("SET keepalive")
                        threading.Thread(target=keepalive_loop, args=(ws, stop, rec, "snd"),
                                         daemon=True).start()
                        started = True
                        ready.set()
            elif data[:3] == b"SND" and len(data) >= 10:
                frames += 1
                raw = struct.unpack(">H", data[8:10])[0]  # header bytes 8-9, big-endian
                rec.log("rx", stream="snd", kind="snd", n=frames, len=len(data),
                        smeter_dbm=round(0.1 * raw - 127, 1))
    except (OSError, ConnectionError) as error:
        rec.log("info", stream="snd", error=str(error))
    finally:
        ready.set()
        ws.close()
        rec.log("info", stream="snd", done=True, frames=frames)


def zoom_command(zoom, cf_khz, full_span_khz, version):
    if version is not None and version >= 1.329:
        return "SET zoom=%d cf=%.6f" % (zoom, cf_khz)
    span = full_span_khz / (1 << zoom)
    start_khz = min(max(cf_khz - span / 2, 0.0), full_span_khz - span)
    counter = round(start_khz / full_span_khz * (1 << 24))
    return "SET zoom=%d start=%.6f" % (zoom, counter)


# Each phase: (name, purpose, commands). "ZOOM z cf" is expanded with the server's
# version and bandwidth when the phase starts.
WF_PHASES = [
    ("default_comp", "U-4: payload size when wf_comp was never sent", []),
    ("z0_raw", "U-4/U-10: zoom 0, uncompressed", ["SET wf_comp=0"]),
    ("z0_comp", "U-4/U-5: same view, compressed", ["SET wf_comp=1"]),
    ("z10_wwv_raw", "U-10/U-11: zoom 10 on 10 MHz, uncompressed",
     ["SET wf_comp=0", "ZOOM 10 10000"]),
    ("z10_wwv_comp", "U-5: same view, compressed", ["SET wf_comp=1"]),
    ("z5_raw", "U-10: zoom 5, centre 7100", ["SET wf_comp=0", "ZOOM 5 7100"]),
    ("z5_db", "U-7: same view, maxdb/mindb shifted 20 dB",
     ["SET maxdb=-30 mindb=-130"]),
    ("z5_speed4", "U-8: wf_speed=4 frame rate", ["SET maxdb=-10 mindb=-110", "SET wf_speed=4"]),
    ("edge_clamp", "U-12: zoom 3 centred at 300 kHz (span would go below 0)",
     ["SET wf_speed=1", "ZOOM 3 300"]),
]


def waterfall_main(args):
    password = os.environ.get("KIWI_PASSWORD", "")
    exemption = os.environ.get("KIWI_EXEMPTION_PASSWORD", "")
    auth = auth_command(password, exemption)
    redact = bool(password or exemption)
    host, port, tls = parse_address(args.address)
    stamp = int(time.time()) % (1 << 32)
    rec = Recorder(args.out)
    stop = threading.Event()
    wf_path = "/%d/W/F" % stamp
    rec.log("info", url="%s://%s:%d%s" % ("wss" if tls else "ws", host, port, wf_path),
            waterfall=True, with_audio=args.with_audio, freq_khz=args.freq,
            phase_seconds=args.phase_seconds, phases=[p[0] for p in WF_PHASES])

    snd_thread = None
    if args.with_audio:
        ready = threading.Event()
        snd_thread = threading.Thread(
            target=snd_worker,
            args=(args, host, port, tls, "/%d/SND" % stamp, auth, redact, rec, stop, ready),
            daemon=True)
        snd_thread.start()
        ready.wait(15)
        time.sleep(2.0)  # let audio settle before the waterfall joins

    try:
        ws = WebSocket(host, port, tls, wf_path)
    except (OSError, ConnectionError) as error:
        rec.log("info", stream="wf", error="connect failed: %s: %s" % (type(error).__name__, error))
        stop.set()
        if snd_thread:
            snd_thread.join(12)
        rec.log("info", done=True, wf_frames=0)
        rec.close()
        print("W/F connect failed (%s: %s); recorded in %s" % (type(error).__name__, error, args.out))
        return 1
    rec.log("info", stream="wf", handshake=ws.status_line, headers=ws.response_headers)

    def send(command, shown=None):
        ws.send_text(command)
        rec.log("tx", stream="wf", text=shown or command)

    send(auth, "SET auth t=kiwi [credentials redacted]" if redact else None)

    state = {"version": None, "maj": None, "min": None, "span": 30000.0, "phase": "setup"}
    summary = {}  # phase -> {"frames", "lens", "words8", "x_bins", "t0", "t1", "peaks"}

    def control():
        for name, purpose, commands in WF_PHASES:
            if stop.is_set():
                return
            state["phase"] = name
            rec.log("info", stream="wf", phase=name, purpose=purpose)
            for command in commands:
                if command.startswith("ZOOM "):
                    _, z, cf = command.split()
                    command = zoom_command(int(z), float(cf), state["span"], state["version"])
                try:
                    send(command)
                except OSError as error:
                    rec.log("info", stream="wf", error="send: %s" % error)
                    stop.set()
                    return
            stop.wait(args.phase_seconds)
        state["phase"] = "done"
        stop.set()

    frames, started = 0, False
    try:
        while not stop.is_set():
            opcode, data = ws.receive()
            if opcode == 0x8:
                code = struct.unpack("!H", data[:2])[0] if len(data) >= 2 else None
                rec.log("rx", stream="wf", kind="close", code=code,
                        reason=data[2:].decode(errors="replace"))
                break
            tag = data[:3]
            if tag == b"MSG":
                for key, value in msg_pairs(data):
                    log_msg(rec, "wf", key, value)
                    if key == "version_maj":
                        state["maj"] = int(value) if value.isdigit() else None
                    elif key == "version_min":
                        state["min"] = int(value) if value.isdigit() else None
                    elif key == "bandwidth":
                        try:
                            state["span"] = float(value) / 1000.0
                        except ValueError:
                            pass
                    elif key == "wf_setup" and not started:
                        if state["maj"] is not None and state["min"] is not None:
                            state["version"] = state["maj"] + state["min"] / 1000.0
                        send(zoom_command(0, 15000.0, state["span"], state["version"]))
                        send("SET maxdb=-10 mindb=-110")
                        send("SET wf_speed=1")
                        send("SET interp=13")
                        send("SET keepalive")
                        threading.Thread(target=keepalive_loop, args=(ws, stop, rec, "wf"),
                                         daemon=True).start()
                        threading.Thread(target=control, daemon=True).start()
                        started = True
            elif tag == b"W/F" and len(data) >= 16:
                frames += 1
                x_bin, word8, seq = struct.unpack("<III", data[4:16])
                payload = data[16:]
                phase = state["phase"]
                rec.log("rx", stream="wf", kind="wf", n=frames, phase=phase, len=len(data),
                        byte3=data[3], x_bin=x_bin, word8=word8, word8_hex="%08x" % word8,
                        seq=seq, payload_len=len(payload), hex=data.hex())
                s = summary.setdefault(phase, {"frames": 0, "lens": set(), "words8": set(),
                                               "x_bins": set(), "t0": rec.now(), "seqs": []})
                s["frames"] += 1
                s["lens"].add(len(payload))
                s["words8"].add("%08x" % word8)
                s["x_bins"].add(x_bin)
                s["t1"] = rec.now()
                s["seqs"].append(seq)
            else:
                rec.log("rx", stream="wf", kind="other", tag=tag.decode(errors="replace"),
                        len=len(data), hex=data[:64].hex())
    except (OSError, ConnectionError) as error:
        rec.log("info", stream="wf", error=str(error))
    finally:
        stop.set()
        ws.close()
        if snd_thread:
            snd_thread.join(12)
        rec.log("info", done=True, wf_frames=frames)
        rec.close()

    print("Wrote %s (%d W/F frames)" % (args.out, frames))
    print("%-13s %6s %8s %-12s %-24s %s" % ("phase", "frames", "rate/s", "payload", "word8", "x_bin"))
    for name in ["setup"] + [p[0] for p in WF_PHASES]:
        s = summary.get(name)
        if not s:
            print("%-13s %6d" % (name, 0))
            continue
        span = s["t1"] - s["t0"]
        rate = (s["frames"] - 1) / span if span > 0 and s["frames"] > 1 else 0.0
        print("%-13s %6d %8.2f %-12s %-24s %s" % (
            name, s["frames"], rate, ",".join(map(str, sorted(s["lens"]))),
            ",".join(sorted(s["words8"]))[:24], ",".join(map(str, sorted(s["x_bins"])))[:40]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
