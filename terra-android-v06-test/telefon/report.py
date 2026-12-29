"""Summarize retained runit logs from Terra Android v0.6 (local only)."""
import collections
import datetime
import json
from pathlib import Path
import re
import statistics
import sys

def timestamp(line):
    m = re.match(r"(\d{4}-\d{2}-\d{2}_\d{2}:\d{2}:\d{2}(?:\.\d+)?)", line)
    if not m:
        return None
    try:
        return datetime.datetime.fromisoformat(m[1].replace("_", "T")).replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None

def main(directory):
    paths = sorted(p for p in directory.iterdir() if p.is_file() and re.fullmatch(r"@[0-9a-f]{24}\.[su]", p.name))
    if (directory / "current").is_file():
        paths.append(directory / "current")
    states, hashes = [], []
    accepted = rejected = dev = starts = timeouts = 0
    start_at = end_at = None
    active_release = None
    for path in paths:
        with path.open(encoding="utf-8", errors="replace") as f:
            for raw in f:
                line = re.sub(r"\x1b\[[0-9;]*m", "", raw)
                t = timestamp(line)
                if t is None:
                    continue
                state = None
                if "[Terra Android] {" in line:
                    try:
                        state = json.loads(line.split("[Terra Android] ", 1)[1])
                    except (ValueError, IndexError):
                        pass
                if state is not None:
                    active_release = state.get("release")
                if state and active_release == "0.6":
                    if start_at is None:
                        start_at = t
                    states.append((t, state))
                    timeouts += state.get("reason") == "SENSOR_TIMEOUT"
                if start_at is None or active_release != "0.6":
                    continue
                end_at = t
                m = re.search(r"Total: (\d+(?:\.\d+)?) ([kMGT]?H)/s", line)
                if m:
                    v = float(m[1]) * {"H": 1e-6, "kH": 1e-3, "MH": 1, "GH": 1e3, "TH": 1e6}[m[2]]
                    hashes.append(v)
                accepted += bool(re.search(r"\bAccepted share \d+/", line))
                rejected += bool(re.search(r"\bRejected share\b", line))
                dev += "Accepted dev-fee share" in line
                starts += bool(re.search(r"\[Terra Android\] worker=.*; started \d+ threads", line))
    if start_at is None or end_at is None:
        print("Brak zapisanych raportow v0.6.")
        return 0
    duration = max(0, end_at - start_at)
    print(f"Terra Android v0.6 | zachowane logi: {duration / 3600:.2f} h")
    print(f"Udzialy zaakceptowane: {accepted}; odrzucone (zdarzenia): {rejected}; dev-fee: {dev}")
    print(f"Starty minera: {starts}; timeouty czujnika: {timeouts}")
    if hashes:
        print(f"Hashrate (srednia z {len(hashes)} odczytow): {statistics.mean(hashes):.3f} MH/s; max: {max(hashes):.3f} MH/s")
    for field, name in (("temperature_cpu_c", "CPU"), ("temperature_bat_c", "BAT"), ("temperature_realbat_c", "REALBAT")):
        values = [s[field] for _, s in states if isinstance(s.get(field), (int, float))]
        if values:
            print(f"{name}: srednia z zapisow {statistics.mean(values):.1f} C; min/max {min(values):.1f}/{max(values):.1f} C")
    times = collections.Counter()
    for i, (t, state) in enumerate(states):
        end = states[i+1][0] if i+1 < len(states) else end_at
        # Never infer activity over a long gap (e.g. phone off).
        dt = max(0, min(40, end - t))
        times[state.get("active_threads", 0)] += dt
    total = sum(times.values())
    if total:
        print("Przyblizony czas wedlug zapisanych stanow:")
        for threads, seconds in sorted(times.items()):
            print(f"  {threads} watkow: {seconds/60:.1f} min ({seconds/total*100:.1f}%)")
    if states:
        print(f"Ostatni limit watkow: {states[-1][1].get('effective_max_threads', 'brak danych')}")
    print("Raport dotyczy tylko logow nadal zachowanych przez logger; nie jest pomiarem poola.")
    return 0

if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1])))
