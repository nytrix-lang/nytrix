#!/usr/bin/env python3
"""Exercise Nytrix's public native HTTP/2 request API against a TLS/ALPN peer.

Run with: python3 etc/labs/tests/code/probes/net/h2-integration.py build/release/ny
Requires OpenSSL and python-h2; uses localhost and an ephemeral certificate only.
"""

import shutil
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

from h2.config import H2Configuration
from h2.connection import H2Connection
from h2.events import DataReceived, RequestReceived, StreamEnded, WindowUpdated


def make_cert(folder):
    cert, key = folder / "local.pem", folder / "local-key.pem"
    subprocess.run(
        [
            "openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
            "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", str(key),
            "-out", str(cert), "-subj", "/CN=localhost", "-addext",
            "subjectAltName=DNS:localhost", "-addext",
            "basicConstraints=critical,CA:TRUE", "-days", "1",
        ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    return cert, key


class Peer(threading.Thread):
    def __init__(self, cert, key, case):
        super().__init__(daemon=True)
        self.case = case
        self.error = None
        self.request_headers = None
        self.request_body = bytearray()
        self.sent_body_bytes = 0
        self.pending_body_bytes = 0
        self.stream_ended = False
        self.ready = threading.Event()
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(1)
        self.port = self.listener.getsockname()[1]
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(cert, key)
        self.context.set_alpn_protocols(["h2"])

    def run(self):
        self.ready.set()
        try:
            with self.listener:
                raw, _ = self.listener.accept()
                raw.settimeout(25)
                with self.context.wrap_socket(raw, server_side=True) as sock:
                    if sock.selected_alpn_protocol() != "h2":
                        raise AssertionError("ALPN did not negotiate h2")
                    h2 = H2Connection(H2Configuration(client_side=False, header_encoding="utf-8"))
                    h2.initiate_connection()
                    sock.sendall(h2.data_to_send())
                    pending = b""
                    stream = None
                    replied = False
                    while True:
                        data = sock.recv(65536)
                        if not data:
                            break
                        events = h2.receive_data(data)
                        for event in events:
                            if isinstance(event, RequestReceived):
                                stream = event.stream_id
                                self.request_headers = dict(event.headers)
                            elif isinstance(event, DataReceived):
                                self.request_body.extend(event.data)
                                h2.acknowledge_received_data(event.flow_controlled_length, event.stream_id)
                            elif isinstance(event, StreamEnded):
                                self.stream_ended = True
                                if self.case == "no-reply":
                                    continue
                                replied = True
                                if self.case == "bad-compression":
                                    # Invalid HPACK indexed representation: index 0.
                                    payload = b"\x80"
                                    frame = len(payload).to_bytes(3, "big") + b"\x01\x05" + stream.to_bytes(4, "big") + payload
                                    sock.sendall(h2.data_to_send() + frame)
                                    return
                                if self.case == "reset":
                                    h2.reset_stream(stream, error_code=8)
                                elif self.case == "goaway":
                                    # The client stream is above last_stream_id and
                                    # must be refused without waiting for a body.
                                    h2.close_connection(error_code=2, last_stream_id=0)
                                    sock.sendall(h2.data_to_send())
                                    return
                                elif self.case == "bad-length":
                                    h2.send_headers(stream, [(":status", "200"), ("content-length", "6")])
                                    h2.send_data(stream, b"hello", end_stream=True)
                                elif self.case == "head":
                                    h2.send_headers(stream, [(":status", "200"), ("content-length", "123")], end_stream=True)
                                elif self.case == "trailers":
                                    h2.send_headers(stream, [(":status", "200"), ("content-type", "text/plain")])
                                    h2.send_data(stream, b"hello")
                                    h2.send_headers(stream, [("x-finish", "yes")], end_stream=True)
                                else:
                                    pending = (b"r" * int(os.environ.get("NYTRIX_H2_BODY_BYTES", "90000"))) if self.case in ("large", "limit") else (
                                        f"received:{len(self.request_body)}".encode() if self.case == "post-large" else
                                        b"received:7" if self.case == "post" else b"hello"
                                    )
                                    h2.send_headers(stream, [(":status", "200"), ("content-length", str(len(pending))), ("x-peer", "nytrix-test")])
                                    self.pending_body_bytes = len(pending)
                            elif isinstance(event, WindowUpdated):
                                pass
                        while pending and stream is not None:
                            credit = h2.local_flow_control_window(stream)
                            if credit <= 0:
                                break
                            n = min(len(pending), credit, h2.max_outbound_frame_size)
                            h2.send_data(stream, pending[:n], end_stream=n == len(pending))
                            self.sent_body_bytes += n
                            pending = pending[n:]
                            self.pending_body_bytes = len(pending)
                        outgoing = h2.data_to_send()
                        if outgoing:
                            sock.sendall(outgoing)
                        # Keep draining inbound SETTINGS ACK / WINDOW_UPDATE
                        # until the client closes. Closing TLS immediately
                        # after sendall with unread TCP input can generate RST
                        # and discard the tail of a large response.
        except (OSError, ssl.SSLError) as exc:
            # A client that rejects our certificate or resets a stream may close
            # while the server is still receiving. The caller checks its outcome.
            self.error = exc


def ny_request(binary, cert, case, port, timeout=5):
    import json

    post_bytes = int(os.environ.get("NYTRIX_H2_POST_BYTES", "130000"))
    host = "127.0.0.1" if case == "wrong-host" else "localhost"
    method = "HEAD" if case == "head" else ("POST" if case in ("post", "post-large") else "GET")
    data = '"payload"' if case == "post" else "0"
    if case == "post-large":
        payload_path = cert.parent / "post-large-request.bin"
        payload_path.write_bytes(b"z" * post_bytes)
        data = f"unwrap(file_read({json.dumps(str(payload_path))}))"
    target = "/check?x=1" if case == "get" else "/" + case
    opts = '{"transport":"h2","timeout_sec":' + str(timeout) + ',"roots":[anchor]'
    if case == "limit":
        opts += ',"max_body":10'
    opts += "}"
    snippet = (
        'use core.os.net (requests_request)\n'
        'use core.os.net.x509 (x509_pem_certificates, x509_parse_der)\n'
        'use core.os (file_read)\n'
        f'def ders=x509_pem_certificates(unwrap(file_read({json.dumps(str(cert))})))\n'
        'assert(ders.len==1,"local certificate loaded")\n'
        'def anchor=x509_parse_der(ders.get(0))\n'
        'assert(anchor.get("ok",false),"local anchor parsed")\n'
        f'def r=requests_request("{method}","https://{host}:{port}{target}",{data},0,{opts})\n'
        'print("H2_RESULT ok=",r.get("ok",false)," status=",r.get("status",0),'
        '" protocol=",r.get("protocol","")," body_len=",r.get("body","").len,'
        '" code=",r.get("error_code",0)," stage=",r.get("stage",""))\n'
    )
    if case in ("wrong-host", "reset", "goaway", "bad-length", "bad-compression", "limit", "no-reply"):
        snippet += 'assert(!r.get("ok",false),"expected fail-closed transport outcome")\n'
        if case in ("limit", "no-reply"):
            code = 13 if case == "limit" else 3
            snippet += f'assert(int(r.get("error_code",0))=={code},"expected network error code")\n'
    else:
        expected = (0 if case == "head" else int(os.environ.get("NYTRIX_H2_BODY_BYTES", "90000")) if case == "large"
                    else len(f"received:{post_bytes}") if case == "post-large" else 10 if case == "post" else 5)
        snippet += (
            'assert(r.get("ok",false) && int(r.get("status",0))==200 && '
            f'int(r.get("body","").len)=={expected},"response contract")\n'
        )
        if case == "trailers":
            snippet += 'assert(r.get("trailers",[]).len==1,"response trailers")\n'
    return subprocess.run([str(binary), "-c", snippet], capture_output=True, text=True, timeout=timeout + 18)


def cleanup_case(binary, cert, key):
    """Check socket cleanup after successful and rejected TLS connections."""
    import json

    peers = [Peer(cert, key, "get") for _ in range(4)]
    rejected_peers = [Peer(cert, key, "wrong-host") for _ in range(2)]
    for peer in peers + rejected_peers:
        peer.start()
        peer.ready.wait(2)
    ports = [peer.port for peer in peers]
    rejected_ports = [peer.port for peer in rejected_peers]
    snippet = (
        'use core.os.net (requests_request)\n'
        'use core.os.net.x509 (x509_pem_certificates, x509_parse_der)\n'
        'use core.os (file_read)\n'
        'use core.os.fs as fs\n'
        f'def ders=x509_pem_certificates(unwrap(file_read({json.dumps(str(cert))})))\n'
        'def anchor=x509_parse_der(ders.get(0))\n'
        'assert(anchor.get("ok",false),"cleanup trust anchor")\n'
        'def initial=fs.list_dir("/proc/self/fd").len\n'
        f'for port in {json.dumps(ports)} {{\n'
        '  def r=requests_request("GET","https://localhost:"+to_str(port)+"/check?x=1",0,0,'
        '{"transport":"h2","timeout_sec":8,"roots":[anchor]})\n'
        '  assert(r.get("ok",false) && int(r.get("status",0))==200,"cleanup request")\n'
        '}\n'
        f'for port in {json.dumps(rejected_ports)} {{\n'
        '  def r=requests_request("GET","https://127.0.0.1:"+to_str(port)+"/wrong-host",0,0,'
        '{"transport":"h2","timeout_sec":8,"roots":[anchor]})\n'
        '  assert(!r.get("ok",true),"cleanup rejected TLS hostname")\n'
        '}\n'
        'def final_count=fs.list_dir("/proc/self/fd").len\n'
        'print("H2_FDS before=",initial," after=",final_count)\n'
        'assert(final_count<=initial+1,"requests must release their socket descriptors")\n'
    )
    try:
        result = subprocess.run([str(binary), "-c", snippet], capture_output=True,
                                text=True, timeout=55)
    finally:
        for peer in peers + rejected_peers:
            peer.join(timeout=8)
    if result.returncode or any(not p.stream_ended for p in peers):
        print(f"FAIL cleanup: exit={result.returncode} "
              f"completed={[p.stream_ended for p in peers]} "
              f"peer_errors={[repr(p.error) for p in peers]} "
              f"stdout={result.stdout[-300:]} stderr={result.stderr[-1100:]}")
        return False
    print(f"PASS cleanup: {result.stdout.strip()[-180:]}", flush=True)
    return True


def main():
    if len(sys.argv) != 2 or not shutil.which("openssl"):
        raise SystemExit("usage: h2-integration.py /absolute/path/to/ny (requires openssl)")
    binary = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="nytrix-h2-") as temp:
        cert, key = make_cert(Path(temp))
        cases = (os.environ["NYTRIX_H2_CASE"],) if os.getenv("NYTRIX_H2_CASE") else ("get", "head", "post", "post-large", "trailers", "large", "limit", "reset", "goaway", "bad-length", "bad-compression", "wrong-host", "no-reply", "cleanup")
        passed = 0
        for case in cases:
            if case == "cleanup":
                if not cleanup_case(binary, cert, key):
                    return 1
                passed += 1
                continue
            peer = Peer(cert, key, case)
            peer.start()
            peer.ready.wait(2)
            start = time.monotonic()
            try:
                timeout = (2 if case == "no-reply" else 20 if case == "large" and
                           int(os.environ.get("NYTRIX_H2_BODY_BYTES", "90000")) > 262144 else
                           20 if case == "post-large" and
                           int(os.environ.get("NYTRIX_H2_POST_BYTES", "130000")) > 262144 else
                           15 if case == "post-large" else 5)
                result = ny_request(binary, cert, case, peer.port, timeout=timeout)
            finally:
                peer.join(timeout=8)
            duration = time.monotonic() - start
            if result.returncode != 0:
                print(f"FAIL {case}: elapsed={duration:.3f}s peer_error={peer.error!r} peer_alive={peer.is_alive()} stream_ended={peer.stream_ended} sent={peer.sent_body_bytes} pending={peer.pending_body_bytes} exit={result.returncode} stdout={result.stdout.strip()} stderr={result.stderr[-1100:].strip()}")
                return 1
            if case == "post" and bytes(peer.request_body) != b"payload":
                print(f"FAIL post: received body={bytes(peer.request_body)!r}")
                return 1
            if case == "post-large" and bytes(peer.request_body) != b"z" * int(os.environ.get("NYTRIX_H2_POST_BYTES", "130000")):
                print(f"FAIL post-large: received {len(peer.request_body)} bytes")
                return 1
            if case == "get" and (peer.request_headers or {}).get(":path") != "/check?x=1":
                print(f"FAIL get: target={peer.request_headers!r}")
                return 1
            print(f"PASS {case}: elapsed={duration:.3f}s {result.stdout.strip()[-180:]}", flush=True)
            passed += 1
        print(f"Native HTTP/2 controlled TLS/ALPN: {passed}/{len(cases)} passed")
        return 0


if __name__ == "__main__":
    sys.exit(main())
