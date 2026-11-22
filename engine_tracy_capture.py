"""Capture a Tracy trace of a replay playing on a custom engine build (one that has the Tracy client; Recoil's does, in
on-demand mode: it records only while a viewer is connected).

  python engine_tracy_capture.py <demo.sdfz> --exe <spring-headless.exe> --at-frame 30000 --seconds 60 --out replay.tracy

How: starts replay_check.py's isolated playback, waits until the replay reaches --at-frame, then runs Tracy's `capture`
(built in WSL from rts/lib/tracy/capture) against the Windows host for --seconds of wall time.  The .tracy file can be
opened in the Tracy profiler GUI (0.11.1) for the flame chart / timeline, or summarised with tracy-csvexport.
Needs the WSL Debian set-up from knowledge/ (the capture + csvexport tools under ~/build/tracy-*/).
"""
import argparse, os, re, subprocess, sys, time
from pathlib import Path

import replay_check as rc

ap = argparse.ArgumentParser()
ap.add_argument("demo")
ap.add_argument("--exe", required=True)
ap.add_argument("--at-frame", type=int, default=30000)
ap.add_argument("--seconds", type=int, default=60)
ap.add_argument("--end", type=int, default=54000)
ap.add_argument("--out", default="replay.tracy", help="file name inside WSL's /root/build/")
ap.add_argument("--host", default=None, help="Windows host address as seen from WSL (default: WSL's default gateway)")
a = ap.parse_args()

env = {**os.environ, "METALBOT_ENGINE_EXE": a.exe}
proc = subprocess.Popen([sys.executable, "replay_check.py", a.demo, "--label", "tracy", "--every", "600",
                         "--end", str(a.end), "--speed", "100", "--timeout", "3000", "--out", "tracy_replay.json"],
                        env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
tmp = Path(os.environ.get("TEMP", "."))
start = time.time()
write_dir = None
while proc.poll() is None:
    time.sleep(3)
    dirs = [d for d in tmp.glob("replaychk_*") if d.stat().st_mtime >= start - 1]
    if dirs:
        write_dir = max(dirs, key=lambda d: d.stat().st_mtime)
        try:
            frames = re.findall(r"\[RP\] f=(\d+)", (write_dir / "infolog.txt").read_text(errors="replace"))
        except OSError:
            continue
        if frames and int(frames[-1]) >= a.at_frame:
            break
else:
    sys.exit("replay ended before reaching the capture frame")

host = a.host or subprocess.run(["wsl", "-d", "Debian", "-u", "root", "--", "bash", "-c", "ip route | awk '/default/{print $3}'"],
                                capture_output=True, text=True).stdout.strip()
print(f"replay at frame >= {a.at_frame}; capturing {a.seconds}s from {host}", flush=True)
cap = subprocess.run(["wsl", "-d", "Debian", "-u", "root", "--", "/root/build/tracy-capture/tracy-capture", "-a", host,
                      "-o", f"/root/build/{a.out}", "-s", str(a.seconds), "-f"], capture_output=True, text=True)
print(cap.stdout[-1500:], cap.stderr[-800:])
proc.terminate()                      # our own child only
print("write dir", write_dir)
