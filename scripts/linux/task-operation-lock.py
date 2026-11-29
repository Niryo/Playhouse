"""Hold the same POSIX record lock used by the producer until stdin closes."""
import fcntl
from pathlib import Path
import sys


lock_path = Path(sys.argv[1])
lock_path.parent.mkdir(parents=True, exist_ok=True)
with lock_path.open("a+b") as lock:
    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    print("locked", flush=True)
    sys.stdin.buffer.read()
