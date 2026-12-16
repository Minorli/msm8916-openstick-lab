#!/usr/bin/env python3
"""Minimal local HTTP/HTTPS CONNECT proxy bound to 127.0.0.1 for USB SSH reverse-tunnel APT upgrades."""
import select
import socket
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _relay(self, client_sock, upstream_sock):
        sockets = [client_sock, upstream_sock]
        try:
            while True:
                r, _, _ = select.select(sockets, [], [], 60)
                if not r:
                    break
                for s in r:
                    data = s.recv(65536)
                    if not data:
                        return
                    target = upstream_sock if s is client_sock else client_sock
                    target.sendall(data)
        except OSError:
            pass

    def do_CONNECT(self):
        host, _, port_str = self.path.partition(":")
        port = int(port_str or "443")
        try:
            upstream = socket.create_connection((host, port), timeout=30)
        except OSError as exc:
            self.send_error(502, f"Upstream connect failed: {exc}")
            return
        self.send_response(200, "Connection Established")
        self.end_headers()
        try:
            self._relay(self.connection, upstream)
        finally:
            upstream.close()

    def _handle_http(self):
        parts = urlsplit(self.path)
        host = parts.hostname
        port = parts.port or 80
        path = parts.path or "/"
        if parts.query:
            path += "?" + parts.query
        try:
            upstream = socket.create_connection((host, port), timeout=30)
        except OSError as exc:
            self.send_error(502, f"Upstream connect failed: {exc}")
            return
        try:
            req_lines = [f"{self.command} {path} HTTP/1.1"]
            for k, v in self.headers.items():
                if k.lower() in ("proxy-connection", "connection"):
                    continue
                req_lines.append(f"{k}: {v}")
            req_lines.append("Connection: close")
            raw_req = ("\r\n".join(req_lines) + "\r\n\r\n").encode("latin1")
            upstream.sendall(raw_req)
            content_len = int(self.headers.get("Content-Length", "0") or "0")
            if content_len > 0:
                upstream.sendall(self.rfile.read(content_len))
            while True:
                chunk = upstream.recv(65536)
                if not chunk:
                    break
                self.wfile.write(chunk)
            self.wfile.flush()
        except OSError:
            pass
        finally:
            upstream.close()

    do_GET = _handle_http
    do_HEAD = _handle_http
    do_POST = _handle_http


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18080
    ThreadingHTTPServer.allow_reuse_address = True
    server = ThreadingHTTPServer(("127.0.0.1", port), ProxyHandler)
    print(f"Proxy listening on 127.0.0.1:{port}", flush=True)
    server.serve_forever()
