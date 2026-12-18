"""Keep the test account's existing lock while the desktop account runs."""
import subprocess
import sys

options = sys.argv[1:-2]
host = sys.argv[-2].split("@")[1]
lock = """cd ~/playhouse-runner && exec 9>state/lock && flock -w 3600 9 &&
          echo ready && cat >/dev/null"""
with subprocess.Popen(["ssh", *options, "playhouse-test@" + host, lock],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE) as guard:
    if guard.stdout.readline() != b"ready\n":
        sys.exit("Could not acquire the shared Linux runner lock")
    with subprocess.Popen(["ssh", *sys.argv[1:]]) as job:
        while job.poll() is None:
            if guard.poll() is not None:
                job.terminate()
                sys.exit("Lost shared Linux runner lock")
            try:
                job.wait(timeout=1)
            except subprocess.TimeoutExpired:
                pass
        sys.exit(job.returncode)
