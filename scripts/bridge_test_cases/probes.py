"""Swift probes the bridge cases compile on macOS.

scripts/test-e2e.sh runs this file in the background while the suite starts, so the case that
needs a probe finds it in scripts/cached-swiftc.py's cache instead of compiling it then: the
Codex question probe links all of PlayhouseCore and takes over a minute after any Core change.
Usage: python3 scripts/bridge_test_cases/probes.py <output directory>
"""

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
CODEX_QUESTION_PROBE_NAME = "codex-question-ownership-probe"


def codex_question_probe_build():
    """The probe's swiftc command and sources: all of PlayhouseCore, as one module, the way the
    daemon links it."""
    command = ["xcrun", "--sdk", "macosx", "swiftc", "-j1", "-parse-as-library", "-swift-version", "5", "-D", "DEBUG", "-Onone",
               "-package-name", "playhouse"]
    for framework in ("Foundation", "JavaScriptCore"):
        command.extend(["-framework", framework])
    grdb = subprocess.run([str(ROOT / "scripts/build-grdb.sh")], capture_output=True, text=True, timeout=600)
    if grdb.returncode != 0:
        raise RuntimeError(f"build-grdb.sh failed: {grdb.stderr}")
    grdb_module = grdb.stdout.strip().splitlines()[-1]
    command.extend(["-I", grdb_module, "-I", str(ROOT / "Vendor/GRDB.swift/Sources/GRDBSQLite"), "-L", grdb_module, "-lGRDB"])
    sources = sorted((ROOT / "Playhouse/Core").rglob("*.swift"))
    sources.append(ROOT / "Playhouse/Tools/BridgeTestProbes/CodexQuestionOwnership.swift")
    return command, sources


def compile_cached(command, sources, executable, timeout=600):
    """Compiles through scripts/cached-swiftc.py, which reuses the binary while the toolchain, the
    flags and every source are unchanged."""
    return subprocess.run([sys.executable, str(ROOT / "scripts/cached-swiftc.py"), "--output", str(executable), "--",
                           *command, *map(str, sources)], capture_output=True, text=True, timeout=timeout)


if __name__ == "__main__":
    command, sources = codex_question_probe_build()
    compiled = compile_cached(command, sources, Path(sys.argv[1]) / CODEX_QUESTION_PROBE_NAME)
    sys.stderr.write(compiled.stdout + compiled.stderr)
    sys.exit(compiled.returncode)
