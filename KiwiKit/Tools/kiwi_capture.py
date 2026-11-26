#!/usr/bin/env python3
"""Record a short KiwiSDR audio session for KiwiKit's protocol checks and test fixtures.

Standard library only. Written from docs/protocol/KIWI_PROTOCOL.md; not derived
from kiwiclient. Credentials are never written to the capture.

Examples:
  python3 kiwi_capture.py 10.0.99.161:8073 --seconds 10 --out capture-adpcm.jsonl
  python3 kiwi_capture.py 10.0.99.161:8073 --no-compression --out capture-pcm.jsonl
  KIWI_PASSWORD=secret python3 kiwi_capture.py kiwi.example.net:8073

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
    args = parser.parse_args()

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


if __name__ == "__main__":
    sys.exit(main())
