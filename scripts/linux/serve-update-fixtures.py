#!/usr/bin/env python3
"""Serve the signed package fixtures on loopback in the dedicated Linux guest."""

import functools
import http.server
from pathlib import Path
import ssl
import time


class FixtureHandler(http.server.SimpleHTTPRequestHandler):
    def copyfile(self, source, output):
        if self.path.endswith(".deb") and (Path(self.directory).parent / "slow-downloads").is_file():
            while chunk := source.read(256 * 1024):
                output.write(chunk)
                time.sleep(0.08)
        else:
            super().copyfile(source, output)


def main():
    root = Path(__file__).resolve().parent
    handler = functools.partial(FixtureHandler, directory=root / "public")
    with http.server.ThreadingHTTPServer(("127.0.0.1", 18443), handler) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(root / "server-cert.pem", root / "server-key.pem")
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
