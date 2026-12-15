import json, socket, struct, sys, time, uuid, zlib

host, port, name, protocol = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[5])
ids = json.load(open(sys.argv[4]))
def pid(phase, side, key): return ids[phase][side]["minecraft:" + key]["protocol_id"]
def has(phase, side, key): return "minecraft:" + key in ids[phase][side]

def varint(n):
    out = b""
    n &= 0xFFFFFFFF
    while True:
        b = n & 0x7F; n >>= 7
        out += bytes([b | (0x80 if n else 0)])
        if not n: return out
def string(s): b = s.encode(); return varint(len(b)) + b

sock = socket.create_connection((host, port), timeout=10)
buf = b""; inbound = outbound = pending = -1
def recv_exact(n):
    global buf
    while len(buf) < n:
        chunk = sock.recv(65536)
        if not chunk: raise EOFError("connection closed")
        buf += chunk
    out, buf = buf[:n], buf[n:]; return out
def read_varint_stream():
    n = shift = 0
    while True:
        b = recv_exact(1)[0]; n |= (b & 0x7F) << shift; shift += 7
        if not b & 0x80: return n
def read_varint(data, i):
    n = shift = 0
    while True:
        b = data[i]; i += 1; n |= (b & 0x7F) << shift; shift += 7
        if not b & 0x80: return n, i
def send(packet_id, payload=b""):
    body = varint(packet_id) + payload
    if outbound >= 0:
        body = varint(0) + body if len(body) < outbound else varint(len(body)) + zlib.compress(body)
    sock.sendall(varint(len(body)) + body)
def read_packet():
    data = recv_exact(read_varint_stream())
    if inbound >= 0:
        size, i = read_varint(data, 0)
        data = zlib.decompress(data[i:]) if size else data[i:]
    packet_id, i = read_varint(data, 0)
    return packet_id, data[i:]
def text(raw): return "".join(c if 32 <= ord(c) < 127 else " " for c in raw.decode("utf-8", "replace")).strip()

send(0, varint(protocol) + string(host) + struct.pack(">H", port) + varint(2))
send(pid("login", "serverbound", "hello"), string(name) + uuid.uuid3(uuid.NAMESPACE_DNS, "OfflinePlayer:" + name).bytes)
state = "login"; deadline = None
while True:
    try:
        p, d = read_packet()
    except (EOFError, socket.timeout) as e:
        print(f"RESULT {'PASS' if state == 'play' else 'FAIL'}: {e} in {state}"); sys.exit(0 if state == "play" else 1)
    if state == "login":
        if p == pid("login", "clientbound", "login_disconnect"): print("RESULT FAIL: kicked at login:", text(d)); sys.exit(1)
        # 26.3 compresses from login_compression on. 26.4 announces the threshold in setup_compression
        # and turns compression on with a flag in apply_options or login_finished, inbound before the reply.
        elif has("login", "clientbound", "login_compression") and p == pid("login", "clientbound", "login_compression"):
            inbound, _ = read_varint(d, 0); outbound = inbound
        elif has("login", "clientbound", "setup_compression") and p == pid("login", "clientbound", "setup_compression"):
            pending, _ = read_varint(d, 0)
        elif has("login", "clientbound", "apply_options") and p == pid("login", "clientbound", "apply_options"):
            if d[0] & 2: inbound = pending
            send(pid("login", "serverbound", "options_applied"))
            if d[0] & 2: outbound = pending
        elif p == pid("login", "clientbound", "custom_query"):
            tid, _ = read_varint(d, 0); send(pid("login", "serverbound", "custom_query_answer"), varint(tid) + b"\x00")
        elif p == pid("login", "clientbound", "cookie_request"):
            send(pid("login", "serverbound", "cookie_response"), d + b"\x00")
        elif p == pid("login", "clientbound", "login_finished"):
            compress = has("login", "clientbound", "setup_compression") and d[-1] & 2
            if compress: inbound = pending
            send(pid("login", "serverbound", "login_acknowledged")); state = "configuration"
            if compress: outbound = pending
            send(pid("configuration", "serverbound", "custom_payload"), string("minecraft:brand") + string("vanilla"))
    elif state == "configuration":
        if p == pid("configuration", "clientbound", "disconnect"): print("RESULT FAIL: kicked in configuration:", text(d)); sys.exit(1)
        elif p == pid("configuration", "clientbound", "select_known_packs"): send(pid("configuration", "serverbound", "select_known_packs"), d)
        elif p == pid("configuration", "clientbound", "keep_alive"): send(pid("configuration", "serverbound", "keep_alive"), d)
        elif p == pid("configuration", "clientbound", "ping"): send(pid("configuration", "serverbound", "pong"), d)
        elif p == pid("configuration", "clientbound", "cookie_request"): send(pid("configuration", "serverbound", "cookie_response"), d + b"\x00")
        elif p == pid("configuration", "clientbound", "code_of_conduct"): send(pid("configuration", "serverbound", "accept_code_of_conduct"))
        elif p == pid("configuration", "clientbound", "finish_configuration"):
            send(pid("configuration", "serverbound", "finish_configuration")); state = "play"; deadline = time.time() + 15
    else:
        if p == pid("play", "clientbound", "disconnect"): print("RESULT FAIL: kicked in play:", text(d)); sys.exit(1)
        elif p == pid("play", "clientbound", "keep_alive"): send(pid("play", "serverbound", "keep_alive"), d)
        if time.time() > deadline: print("RESULT PASS: in game for 15s"); sys.exit(0)
