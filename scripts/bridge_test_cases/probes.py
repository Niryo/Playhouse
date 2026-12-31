import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent


def compile_cached(command, sources, executable, timeout=600):
    """Compiles through scripts/cached-swiftc.py, which reuses the binary while the toolchain, the
    flags and every source are unchanged."""
    return subprocess.run([sys.executable, str(ROOT / "scripts/cached-swiftc.py"), "--output", str(executable), "--",
                           *command, *map(str, sources)], capture_output=True, text=True, timeout=timeout)
