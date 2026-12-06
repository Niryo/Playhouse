#!/usr/bin/env python3
"""Talks to a bridge daemon's socket without the CLI's retries, for the installed cases.

  bridge-socket.py request <socket> <command>   prints the response's value, or null
  bridge-socket.py hold <socket>                holds a connection open until standard input closes
"""

import json
import socket
import struct
import sys
import uuid


def connect(path):
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.settimeout(10)
    connection.connect(path)
    return connection


def request(path, command):
    try:
        connection = connect(path)
    except OSError:
        return None
    with connection:
        payload = json.dumps({"version": 1, "id": str(uuid.uuid4()), "command": command, "arguments": {}}).encode()
        connection.sendall(struct.pack(">I", len(payload)) + payload)
        buffer = b""
        while True:
            while len(buffer) >= 4:
                size = struct.unpack(">I", buffer[:4])[0]
                if len(buffer) < 4 + size:
                    break
                message = json.loads(buffer[4:4 + size])
                buffer = buffer[4 + size:]
                if message.get("kind") == "response":
                    return message.get("value")
            try:
                chunk = connection.recv(65536)
            except OSError:
                return None
            if not chunk:
                return None
            buffer += chunk


def main():
    if sys.argv[1] == "request":
        print(json.dumps(request(sys.argv[2], sys.argv[3])))
    elif sys.argv[1] == "hold":
        with connect(sys.argv[2]):
            print("connected", flush=True)
            sys.stdin.read()
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
