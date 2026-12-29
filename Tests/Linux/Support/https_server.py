"""Local HTTPS server for the Linux transport tests.

Usage: https_server.py DIRECTORY. The directory holds NAME.crt and NAME.key
files, and a "mode" file with the certificate name and optional behaviour words.
Prints the main port and the port of a second server, the redirect target.
Everything received after a completed handshake is recorded in "log".
"""
import gzip
import json
import os
import socket
import ssl
import sys
import threading
import time

directory = sys.argv[1]
log_lock = threading.Lock()


def mode():
    with open(os.path.join(directory, "mode")) as file:
        return file.read().split()


def record(**entry):
    with log_lock, open(os.path.join(directory, "log"), "a") as file:
        file.write(json.dumps(entry) + "\n")


def read_request(stream):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = stream.recv(65536)
        if not chunk:
            return data
        data += chunk
    head, _, body = data.partition(b"\r\n\r\n")
    length = 0
    for line in head.split(b"\r\n")[1:]:
        name, _, value = line.partition(b":")
        if name.lower() == b"content-length":
            length = int(value)
    while len(body) < length:
        chunk = stream.recv(65536)
        if not chunk:
            break
        body += chunk
    return head + b"\r\n\r\n" + body


# One context per certificate and version, so session tickets stay usable and
# a client that resumes sessions would really resume them.
contexts = {}

# VM states, which the start, shutdown, reboot, and stop requests change.
states = {"100": "running", "101": "stopped"}


def context(words):
    key = (words[0], "tls12" in words)
    with log_lock:
        if key not in contexts:
            created = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            created.load_cert_chain(*(os.path.join(directory, words[0] + end) for end in (".crt", ".key")))
            if key[1]:
                created.maximum_version = ssl.TLSVersion.TLSv1_2
            contexts[key] = created
        return contexts[key]


def handle(raw, name, other_port):
    words = mode()
    raw.settimeout(20)
    try:
        stream = context(words).wrap_socket(raw, server_side=True)
    except (OSError, ssl.SSLError):
        record(server=name, event="refused")
        return
    try:
        data = read_request(stream)
        record(server=name, event="connection", resumed=stream.session_reused, received=data.decode("latin-1"))
        if not data:
            return
        if "interim" in words:
            while True:
                stream.sendall(b"HTTP/1.1 100 Continue\r\n\r\n" * 100)
        if "huge" in words or "gzip" in words:
            payload = b"x" * (17 << 20)
            encoding = ""
            if "gzip" in words:
                payload = gzip.compress(payload)
                encoding = "Content-Encoding: gzip\r\n"
            stream.sendall(f"HTTP/1.1 200 OK\r\n{encoding}Content-Length: {len(payload)}\r\nConnection: close\r\n\r\n".encode() + payload)
            return
        if "hang" in words:
            time.sleep(15)
            return
        extra = ""
        status = "200 OK"
        if "redirect" in words and name == "main":
            status = "307 Temporary Redirect"
            extra = f"Location: https://localhost:{other_port}/stolen\r\n"
        if b"access/ticket" in data:
            body = {"data": {"ticket": "PVE:synthetic-ticket", "CSRFPreventionToken": "synthetic-csrf"}}
        elif b"/tasks/" in data.split(b"\r\n")[0]:
            busy = "slowtask" in words
            body = {"data": {"status": "running"} if busy else {"status": "stopped", "exitstatus": "OK"}}
        elif data.startswith(b"POST ") and b"/status/" in data.split(b"\r\n")[0]:
            parts = data.split(b" ")[1].decode().split("/")
            vmid, action = parts[-3], parts[-1]
            if "denied" in words:
                status = "403 Forbidden"
            else:
                states[vmid] = "stopped" if action in ("stop", "shutdown") else "running"
            body = {"data": f"UPID:pve:1:1:1:qm{action}:{vmid}:user@pve:"}
        else:
            body = {"data": [
                {"type": "qemu", "vmid": 100, "name": "web <b>&amp; test</b>", "node": "pve", "status": states["100"]},
                {"type": "qemu", "vmid": 101, "name": "database", "node": "pve", "status": states["101"]},
                {"type": "lxc", "vmid": 102, "name": "container", "node": "pve", "status": "running"},
                {"type": "node", "node": "pve", "status": "online", "cpu": 0.42, "maxcpu": 8, "mem": 13 << 30,
                 "maxmem": 32 << 30, "disk": 21 << 30, "maxdisk": 94 << 30, "uptime": 1040000},
                {"type": "node", "node": "pve-offline", "status": "offline"},
                {"type": "node", "node": "pve-private", "status": "online"},
                {"type": "storage", "storage": "local", "node": "pve", "status": "available", "shared": 0,
                 "disk": 21 << 30, "maxdisk": 94 << 30},
                {"type": "storage", "storage": "local-lvm", "node": "pve", "status": "available", "shared": 0,
                 "disk": 180 << 30, "maxdisk": 350 << 30},
                {"type": "storage", "storage": "backup-nas", "node": "pve", "status": "available", "shared": 1,
                 "disk": 3800 << 30, "maxdisk": 4000 << 30},
                {"type": "storage", "storage": "backup-nas", "node": "pve-private", "status": "available", "shared": 1,
                 "disk": 3800 << 30, "maxdisk": 4000 << 30},
                {"type": "storage", "storage": "old-usb", "node": "pve", "status": "unknown", "shared": 0},
            ]}
        payload = json.dumps(body).encode()
        stream.sendall((
            f"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nSet-Cookie: tracker=1\r\n{extra}"
            f"Content-Length: {len(payload)}\r\nConnection: close\r\n\r\n"
        ).encode() + payload)
        stream.unwrap()
    except (OSError, ssl.SSLError):
        pass
    finally:
        stream.close()


def listen():
    """The same free port on IPv4 and IPv6."""
    while True:
        four = socket.socket(socket.AF_INET)
        four.bind(("127.0.0.1", 0))
        six = socket.socket(socket.AF_INET6)
        six.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        try:
            six.bind(("::1", four.getsockname()[1]))
        except OSError:
            four.close()
            six.close()
            continue
        four.listen(16)
        six.listen(16)
        return four.getsockname()[1], (four, six)


def serve(listener, name, other_port):
    while True:
        raw, _ = listener.accept()
        threading.Thread(target=handle, args=(raw, name, other_port), daemon=True).start()


main_port, main_listeners = listen()
other_port, other_listeners = listen()
for listener in main_listeners:
    threading.Thread(target=serve, args=(listener, "main", other_port), daemon=True).start()
for listener in other_listeners:
    threading.Thread(target=serve, args=(listener, "other", main_port), daemon=True).start()
print(main_port, other_port, flush=True)
sys.stdin.read()  # Stops when the test closes its end.
