#!/usr/bin/env python3
"""Test servers for ql/fntest (127.0.0.1 only):

    6801  TCP echo: sends back what it gets (one connection after the other)
    6802  HTTP: GET /hello.txt -> "Hello, QL - from FujiNet-PC" (every request is logged)
                GET /big.txt   -> 200 numbered lines (9800 bytes: many NET READs, for FN_GET)

    python3 -I tools/test_servers.py        runs until killed
"""
import http.server
import socket
import sys
import threading

HOST = "127.0.0.1"


def echo():
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((HOST, 6801))
    srv.listen(4)
    while True:
        conn, peer = srv.accept()
        print("echo: connection from %s:%d" % peer, flush=True)
        with conn:
            while True:
                data = conn.recv(1024)
                if not data:
                    break
                print("echo: %r" % data, flush=True)
                conn.sendall(data)


BIG = "".join("line %03d of big.txt - FujiNet on the Sinclair QL\n" % i for i in range(1, 201)).encode()


class Hello(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/hello.txt":
            body = b"Hello, QL - from FujiNet-PC\r\n"
        elif self.path == "/big.txt":
            body = BIG
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        print("http: " + fmt % args, flush=True)


def main():
    threading.Thread(target=echo, daemon=True).start()
    print("test servers: echo %s:6801, http %s:6802" % (HOST, HOST), flush=True)
    http.server.ThreadingHTTPServer((HOST, 6802), Hello).serve_forever()


if __name__ == "__main__":
    sys.exit(main())
