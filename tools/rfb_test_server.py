#!/usr/bin/env python3
"""Minimal RFB 3.889 server with Apple Remote Desktop auth (type 30), for testing Roost locally.

Serves a synthetic 640x400 screen. The first update is ZRLE, later ones are Raw/CopyRect.
Logs pointer and key events to stdout. Test credentials come from tools/test-credentials.json.
"""
import json, os, secrets, socket, struct, subprocess, sys, threading, zlib, hashlib

HERE = os.path.dirname(os.path.abspath(__file__))
CREDS = json.load(open(os.path.join(HERE, "test-credentials.json")))
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 5999
W, H = 640, 400

PRIME = int(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD"
    "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F"
    "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
    "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510"
    "15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7"
    "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C"
    "BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A92108011A723C12A787E6D7"
    "88719A10BDBA5B2699C327186AF4E23C1A946834B6150BDA2583E9CA2AD44CE8DBBBC2DB04DE8EF92E8EFC141FBECAA6"
    "287C59474E6BC05D99B2964FA090C3A2233BA186515BE7ED1F612970CEE2D7AFB81BDD762170481CD0069127D5B05AA9"
    "93B4EA988D8FDDC186FFB7DC90A6C08F4DF435C934063199FFFFFFFFFFFFFFFF", 16)
KEYLEN = 512

def pixel(x, y, W=W, H=H):
    if 40 <= x < 200 and 40 <= y < 120:
        return (0x20, 0x40, 0xE0)
    if y >= H - 40:
        return (0x30, 0x30, 0x30)
    return (x * 255 // W, y * 255 // H, 0x80)

def screen_bgrx():
    out = bytearray()
    for y in range(H):
        for x in range(W):
            b, g, r = pixel(x, y, W, H)
            out += bytes((b, g, r, 0))
    return out

def zrle_payload(W=W, H=H):
    data = bytearray()
    for ty in range(0, H, 64):
        for tx in range(0, W, 64):
            tw, th = min(64, W - tx), min(64, H - ty)
            colors = {pixel(x, y, W, H) for y in range(ty, ty + th) for x in range(tx, tx + tw)}
            if len(colors) == 1:
                data += b"\x01" + bytes(colors.pop())
            elif len(colors) == 2:
                pal = sorted(colors)
                data += b"\x02" + bytes(pal[0]) + bytes(pal[1])
                for y in range(ty, ty + th):
                    byte, n = 0, 0
                    for x in range(tx, tx + tw):
                        byte = (byte << 1) | pal.index(pixel(x, y, W, H))
                        n += 1
                        if n == 8:
                            data.append(byte); byte, n = 0, 0
                    if n:
                        data.append(byte << (8 - n))
            else:
                data += b"\x80"
                run_pix, run = None, 0
                def flush():
                    if run_pix is None:
                        return
                    data.extend(run_pix)
                    rest = run - 1
                    while rest >= 255:
                        data.append(255); rest -= 255
                    data.append(rest)
                for y in range(ty, ty + th):
                    for x in range(tx, tx + tw):
                        p = bytes(pixel(x, y, W, H))
                        if p == run_pix:
                            run += 1
                        else:
                            flush(); run_pix, run = p, 1
                flush()
    return data

BENCH = os.environ.get("ROOST_BENCH") == "1"
BOX_X, BOX_Y, CELL, GAP, COLS, ROWS = 40, 40, 48, 8, 8, 4
BOX_W, BOX_H = GAP + COLS * (CELL + GAP), GAP + ROWS * (CELL + GAP)
MAGENTA, WHITE, BLACK = bytes((0xFF, 0x00, 0xFF, 0)), bytes((0xFF, 0xFF, 0xFF, 0)), bytes((0, 0, 0, 0))

def gray_bits(value, count):
    g = value ^ (value >> 1)
    return [bool(g & (1 << (count - 1 - i))) for i in range(count)]

def pattern_bgrx(counter, clicks):
    bits = gray_bits(counter % 65536, 16) + gray_bits(clicks % 256, 8) + [False] * 8
    gap_row = MAGENTA * BOX_W
    out = bytearray()
    for row in range(ROWS):
        out += gap_row * GAP
        line = bytearray(MAGENTA * GAP)
        for col in range(COLS):
            line += (WHITE if bits[row * COLS + col] else BLACK) * CELL + MAGENTA * GAP
        out += bytes(line) * CELL
    out += gap_row * GAP
    return bytes(out)

def full_bgrx(counter, clicks, W=W, H=H):
    base = bytearray(screen_bgrx())
    box = pattern_bgrx(counter, clicks)
    for y in range(BOX_H):
        start = ((BOX_Y + y) * W + BOX_X) * 4
        base[start:start + BOX_W * 4] = box[y * BOX_W * 4:(y + 1) * BOX_W * 4]
    return bytes(base)

def recv(conn, n):
    b = b""
    while len(b) < n:
        chunk = conn.recv(n - len(b))
        if not chunk:
            raise ConnectionError("closed")
        b += chunk
    return b

def aes_ecb_decrypt(data, key):
    return subprocess.run(
        ["openssl", "enc", "-d", "-aes-128-ecb", "-nopad", "-K", key.hex()],
        input=data, capture_output=True, check=True).stdout

def handle(conn):
    W, H = globals()['W'], globals()['H']
    conn.sendall(b"RFB 003.889\n")
    recv(conn, 12)
    conn.sendall(bytes([1, 30]))
    assert recv(conn, 1)[0] == 30
    priv = secrets.randbits(512)
    pub = pow(5, priv, PRIME)
    conn.sendall(struct.pack(">HH", 5, KEYLEN) + PRIME.to_bytes(KEYLEN, "big") + pub.to_bytes(KEYLEN, "big"))
    cipher = recv(conn, 128)
    client_pub = int.from_bytes(recv(conn, KEYLEN), "big")
    shared = pow(client_pub, priv, PRIME).to_bytes(KEYLEN, "big")
    plain = aes_ecb_decrypt(cipher, hashlib.md5(shared).digest())
    user = plain[:64].split(b"\0")[0].decode()
    password = plain[64:].split(b"\0")[0].decode()
    if user != CREDS["username"] or password != CREDS["password"]:
        reason = b"Authentication failed"
        conn.sendall(struct.pack(">II", 1, len(reason)) + reason)
        print("AUTH FAIL", flush=True)
        return
    conn.sendall(struct.pack(">I", 0))
    print("AUTH OK", user, flush=True)
    recv(conn, 1)
    name = b"Roost Test Server"
    pf = struct.pack(">BBBBHHHBBB3x", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
    conn.sendall(struct.pack(">HH", W, H) + pf + struct.pack(">I", len(name)) + name)

    if BENCH:
        return bench_loop(conn, W, H)
    compressor = zlib.compressobj()
    updates = 0
    resizable = False
    announced = False
    while True:
        t = recv(conn, 1)[0]
        if t == 0:
            recv(conn, 19)
        elif t == 2:
            _, n = struct.unpack(">BH", recv(conn, 3))
            encs = struct.unpack(">%di" % n, recv(conn, 4 * n))
            print("ENCODINGS", list(encs), flush=True)
            resizable = -308 in encs
        elif t == 3:
            incremental = recv(conn, 9)[0]
            if resizable and not announced:
                announced = True
                conn.sendall(struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 0, 0, W, H, -308)
                             + struct.pack(">B3x", 1) + struct.pack(">IHHHHI", 7, 0, 0, W, H, 0))
                print("ANNOUNCED RESIZE", flush=True)
                continue
            if not incremental or updates == 0:
                print("FULL REQUEST", flush=True)
                z = compressor.compress(bytes(zrle_payload(W, H))) + compressor.flush(zlib.Z_SYNC_FLUSH)
                cur_w, cur_h = 4, 4
                cursor_px = bytes([0, 0, 0, 0]) * (cur_w * cur_h)
                cursor_mask = bytes([0xF0]) * cur_h
                msg = struct.pack(">BxH", 0, 2)
                msg += struct.pack(">HHHHi", 0, 0, W, H, 16) + struct.pack(">I", len(z)) + z
                msg += struct.pack(">HHHHi", 1, 1, cur_w, cur_h, -239) + cursor_px + cursor_mask
                conn.sendall(msg)
                updates += 1
            elif updates == 1:
                raw = bytearray()
                for _ in range(10 * 10):
                    raw += bytes((0x00, 0xFF, 0x00, 0))
                msg = struct.pack(">BxH", 0, 2)
                msg += struct.pack(">HHHHi", 300, 200, 10, 10, 0) + raw
                msg += struct.pack(">HHHHi", 400, 40, 160, 80, 1) + struct.pack(">HH", 40, 40)
                conn.sendall(msg)
                updates += 1
            elif updates == 2:
                conn.sendall(struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 0, 0, W, H, -223))
                print("SENT DESKTOPSIZE", flush=True)
                updates += 1
            else:
                print("INCREMENTAL AFTER RESIZE", flush=True)
        elif t == 251:
            _, nw, nh, n, _ = struct.unpack(">BHHBB", recv(conn, 7))
            recv(conn, 16 * n)
            print("SETDESKTOPSIZE", nw, nh, flush=True)
            W, H = nw, nh
            conn.sendall(struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 1, 0, W, H, -308)
                         + struct.pack(">B3x", 1) + struct.pack(">IHHHHI", 7, 0, 0, W, H, 0))
            updates = 0
        elif t == 4:
            down, key = struct.unpack(">B2xI", recv(conn, 7))
            print("KEY", "down" if down else "up", hex(key), flush=True)
        elif t == 5:
            buttons, x, y = struct.unpack(">BHH", recv(conn, 5))
            print("POINTER", buttons, x, y, flush=True)
        elif t == 6:
            recv(conn, 3)
            n = struct.unpack(">I", recv(conn, 4))[0]
            print("CLIPBOARD", recv(conn, n).decode(errors="replace"), flush=True)
        else:
            print("UNKNOWN", t, flush=True)
            return

def bench_loop(conn, W, H):
    import time
    start = time.monotonic()
    clicks, buttons, sent_full, last_frame = 0, 0, False, -1
    while True:
        t = recv(conn, 1)[0]
        if t == 0:
            recv(conn, 19)
        elif t == 2:
            _, n = struct.unpack(">BH", recv(conn, 3))
            recv(conn, 4 * n)
        elif t == 3:
            recv(conn, 9)
            frame = int((time.monotonic() - start) * 60)
            if frame <= last_frame:
                time.sleep((last_frame + 1) / 60 - (time.monotonic() - start))
                frame = last_frame + 1
            last_frame = frame
            if not sent_full:
                sent_full = True
                msg = struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 0, 0, W, H, 0) + full_bgrx(frame, clicks, W, H)
            else:
                msg = (struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", BOX_X, BOX_Y, BOX_W, BOX_H, 0)
                       + pattern_bgrx(frame, clicks))
            conn.sendall(msg)
        elif t == 4:
            recv(conn, 7)
        elif t == 5:
            b, x, y = struct.unpack(">BHH", recv(conn, 5))
            if b & 1 and not buttons & 1:
                clicks += 1
            buttons = b
        elif t == 6:
            recv(conn, 3)
            recv(conn, struct.unpack(">I", recv(conn, 4))[0])
        else:
            return

def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen()
    print("LISTENING", PORT, flush=True)
    while True:
        conn, _ = srv.accept()
        def run(c=conn):
            try:
                handle(c)
            except (ConnectionError, OSError):
                pass
            finally:
                c.close()
        threading.Thread(target=run, daemon=True).start()

if __name__ == "__main__":
    main()
