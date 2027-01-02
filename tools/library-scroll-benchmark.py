#!/usr/bin/env python3
"""Scrolls the real Library grid over a large made-up library and compares builds.

  build  --arm before --source <checkout> (--device UDID --team ID | --simulator UDID)
  run    --arms before,after --runs 3     (--device UDID | --simulator UDID)
  report <results folder>

Each arm is its own app (com.thatcube.Plozz.FocusHost.<arm>), so both can stay installed and take
turns. An arm can also try another way of preparing the focus lift in the same app, such as
after+off, after+near and after+visible. `build` neither installs nor signs with a new profile; `run --install` puts the arms on the
device first and needs the owner's say-so. Put the benchmark's own files in the older source before
building it; docs/performance-debugging.md lists them.

Frames come from two places. On a device, Instruments' Hitches template says which frames reached
the screen late. Everywhere, the app notes its own display-link callbacks and the main thread's
processor time per frame, which shows how close each step came to dropping one.
"""

import argparse
import json
import plistlib
import os
import re
import signal
import statistics
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

BUNDLE = "com.thatcube.Plozz.FocusHost."
TEST = "PlozzHomeRemoteTests/LibraryScrollBenchmarkTests/testScrollAtEverySpeed"
RECORDING = "library-scroll-benchmark.json"
# Focus moves each stretch must make.
EXPECTED = {
    "slow-new": 8, "slow-seen": 8, "normal-new": 20, "normal-seen": 20, "quick-new": 40, "quick-seen": 40,
    "reversals": 32, "sideways-slow": 20, "sideways-quick": 40,
}
# Rows a hold must cover at least. tvOS stops moving focus row by row about 1.5 s into one and
# scrolls the grid on its own, so holds go by distance.
HOLDS = {"hold-new": 20, "hold-seen": 15, "long-hold": 100}
# Search holds far fewer titles, so it is scrolled less far and never held.
SEARCH_EXPECTED = EXPECTED | {"normal-new": 14, "normal-seen": 14, "quick-new": 14, "quick-seen": 14, "sideways-slow": 19}
PHASES = [
    "open", "jump", "idle", "slow-new", "slow-seen", "normal-new", "normal-seen", "quick-new", "quick-seen", "hold-new",
    "hold-seen", "reversals", "sideways-slow", "sideways-quick", "long-hold",
]
LABELS = {
    "open": "Opening the library", "jump": "Jumping to a letter",
    "idle": "Still", "slow-new": "Slow, new titles", "slow-seen": "Slow, back over them",
    "normal-new": "Normal, new titles", "normal-seen": "Normal, back over them",
    "quick-new": "Quick presses, new titles", "quick-seen": "Quick presses, back over them",
    "hold-new": "Held down, new titles", "hold-seen": "Held up, back over them",
    "reversals": "Quick up and down", "sideways-slow": "Sideways, slow", "sideways-quick": "Sideways, quick",
    "long-hold": "Held down 20 s",
}


# MARK: Running

def call(*args, timeout=600, check=True, **options):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=timeout, **options)
    if check and done.returncode:
        sys.exit(f"{' '.join(map(str, args[:6]))}... failed:\n{(done.stdout + done.stderr)[-3000:]}")
    return done.stdout


def products(source, simulator):
    return Path(source).resolve() / ".build/library-scroll-benchmark" / ("simulator" if simulator else "device")


def build(options):
    source = Path(options.source).resolve()
    call("tools/generate-project.sh", cwd=source, timeout=900)
    derived = products(source, options.simulator)
    where = f"platform=tvOS Simulator,id={options.simulator}" if options.simulator else "generic/platform=tvOS"
    signing = [] if options.simulator else [f"DEVELOPMENT_TEAM={options.team}", "CODE_SIGN_STYLE=Automatic"]
    log = derived.with_suffix(".log")
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("w") as output:
        code = subprocess.call([
            "tools/with-apple-build-lease.sh", "plozz/library-scroll-benchmark", "--", "xcodebuild", "build-for-testing",
            "-project", "Plozz.xcodeproj", "-scheme", "PlozzHomeFixtureTests", "-configuration", "Debug",
            "-destination", where, "-derivedDataPath", str(derived), "ONLY_ACTIVE_ARCH=YES",
            # Debug keeps the test hooks; the optimizer makes it as fast as the app people use.
            "SWIFT_OPTIMIZATION_LEVEL=-O", f"PLOZZ_BENCHMARK_SUFFIX=.{options.arm}", *signing,
        ], cwd=source, stdout=output, stderr=subprocess.STDOUT)
    if code:
        sys.exit(f"build failed, see {log}")
    print(f"built {derived}")


class Target:
    """The Apple TV or simulator everything runs on."""

    def __init__(self, options):
        self.simulator, self.device = options.simulator, options.device
        self.id = self.simulator or self.device

    def install(self, app):
        if self.simulator:
            call("xcrun", "simctl", "install", self.id, app)
        else:
            call("xcrun", "devicectl", "device", "install", "app", "--device", self.id, app, timeout=1800)

    def launch(self, bundle, arguments, environment, scratch):
        if self.simulator:
            child = {**os.environ, **{f"SIMCTL_CHILD_{k}": v for k, v in environment.items()}}
            text = call("xcrun", "simctl", "launch", "--terminate-running-process", self.id, bundle, *arguments, env=child)
            return int(text.split(":")[-1])
        answer = scratch / "launch.json"
        call("xcrun", "devicectl", "device", "process", "launch", "--device", self.id, "--terminate-existing",
             "--environment-variables", json.dumps(environment), "--json-output", answer, bundle, *arguments, timeout=180)
        return json.loads(answer.read_text())["result"]["process"]["processIdentifier"]

    def fetch(self, bundle, to):
        if self.simulator:
            home = call("xcrun", "simctl", "get_app_container", self.id, bundle, "data").strip()
            to.write_bytes((Path(home) / "Library/Caches" / RECORDING).read_bytes())
        else:
            call("xcrun", "devicectl", "device", "copy", "from", "--device", self.id, "--domain-type", "appDataContainer",
                 "--domain-identifier", bundle, "--source", f"Library/Caches/{RECORDING}", "--destination", to, timeout=300)

    @property
    def destination(self):
        return f"platform=tvOS Simulator,id={self.id}" if self.simulator else f"platform=tvOS,id={self.id}"


def start_trace(target, pid, folder, profile):
    """Instruments, attached and recording."""
    log = folder / "trace.log"
    instruments = ["Hitches", "os_signpost"] + (["Time Profiler"] if profile else [])
    with log.open("w") as output:
        recorder = subprocess.Popen(
            ["xcrun", "xctrace", "record", *sum((["--instrument", i] for i in instruments), []), "--device", target.id,
             "--attach", str(pid), "--time-limit", "10m", "--output", str(folder / "run.trace")],
            stdout=output, stderr=subprocess.STDOUT)
    for _ in range(180):
        if "Ctrl-C" in log.read_text():
            return recorder
        if recorder.poll() is not None:
            break
        time.sleep(1)
    recorder.kill()
    sys.exit(f"Instruments did not start, see {log}")


def stop_trace(recorder, folder):
    recorder.send_signal(signal.SIGINT)
    # Saving goes over the network and can take many minutes. Killing it loses the recording.
    recorder.wait(timeout=3600)
    tables = {"hitches": "hitches", "frames": "hitches-frame-lifetimes", "signposts": "os-signpost"}
    for name, schema in tables.items():
        xml = call("xcrun", "xctrace", "export", "--input", folder / "run.trace", "--xpath",
                   f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]', timeout=1800)
        (folder / f"{name}.xml").write_text(xml)


def quiet(plan):
    """Stop XCTest from capturing the screen during the run, which costs frames of its own."""
    def edit(node):
        if isinstance(node, dict):
            if "TestBundlePath" in node:
                node.update(SystemAttachmentLifetime="keepNever", PreferredScreenCaptureFormat="screenshots")
            for value in node.values():
                edit(value)
        elif isinstance(node, list):
            for value in node:
                edit(value)
    content = plistlib.loads(plan.read_bytes())
    edit(content)
    plan.write_bytes(plistlib.dumps(content))


def run(options):
    target = Target(options)
    arms = options.arms.split(",")
    sources = dict(pair.split("=", 1) for pair in options.source)
    apps = list(dict.fromkeys(arm.partition("+")[0] for arm in arms))
    missing = [app for app in apps if app not in sources]
    if missing:
        sys.exit(f"--source {missing[0]}=<checkout> is needed")
    built = {app: products(sources[app], options.simulator) / "Build/Products" for app in apps}
    kind = "Debug-appletvsimulator" if options.simulator else "Debug-appletvos"
    if options.install or options.simulator:
        for app in apps:
            target.install(built[app] / kind / "PlozzFocusHost.app")
    # One test runner drives every arm.
    plan = next(built[apps[0]].glob("PlozzHomeFixtureTests_*.xctestrun"), None)
    if plan is None:
        sys.exit("Build the first arm before running.")
    quiet(plan)
    out = Path(options.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    for number in range(options.runs):
        # before, after, after, before: neither arm always gets the cooler or the busier TV.
        order = [(arm, int(size)) for size in options.titles.split(",") for arm in arms]
        for arm, size in order if number % 2 == 0 else reversed(order):
            folder = out / f"{arm}-{size}-{number + 1}"
            if (folder / "recording.json").exists():
                print(f"{folder.name}: already done")
                continue
            folder.mkdir(parents=True, exist_ok=True)
            print(f"{folder.name}: running", flush=True)
            app, _, lift = arm.partition("+")
            bundle = BUNDLE + app
            environment = {"PLOZZ_BENCHMARK_TITLES": str(size), "PLOZZ_BENCHMARK_SCREEN": options.screen}
            if lift:
                environment["PLOZZ_FOCUS_LIFT"] = lift
            pid = target.launch(
                bundle, ["--library-scroll-benchmark"] + (["--stall"] if options.stall else []), environment, folder)
            recorder = None if options.simulator or options.light else start_trace(target, pid, folder, options.profile)
            result = folder / "test.xcresult"
            subprocess.run(["rm", "-rf", str(result)], check=True)
            with (folder / "test.log").open("w") as log:
                code = subprocess.call(
                    ["xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination", target.destination,
                     "-destination-timeout", "240", f"-only-testing:{TEST}", "-collect-test-diagnostics", "never",
                     "-resultBundlePath", str(result)],
                    stdout=log, stderr=subprocess.STDOUT, env={
                        **os.environ, "TEST_RUNNER_PLOZZ_BENCHMARK_APP": bundle,
                        "TEST_RUNNER_PLOZZ_BENCHMARK_SCREEN": options.screen})
            if recorder:
                stop_trace(recorder, folder)
            if code:
                sys.exit(f"{folder.name}: the test failed, see {folder / 'test.log'}")
            subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
                            "--output-path", str(folder / "pictures")], capture_output=True)
            (folder / "screen").write_text(options.screen)
            target.fetch(bundle, folder / "recording.json")
    report(argparse.Namespace(folder=str(out)))


# MARK: Reading

def rows(path):
    root = ET.parse(path).getroot()
    shared = {e.attrib["id"]: e for e in root.iter() if "id" in e.attrib}
    for row in root.iter("row"):
        yield [shared.get(cell.attrib.get("ref"), cell) for cell in row]


def read_trace(folder):
    """Late frames as (uptime, milliseconds late), or None without a trace."""
    if not (folder / "hitches.xml").exists():
        return None
    offsets = []
    for row in rows(folder / "signposts.xml"):
        text = " ".join(" ".join([*e.attrib.values(), e.text or ""]) for cell in row for e in cell.iter())
        # Instruments groups thousands: 69,590.7334.
        if found := re.search(r"uptime=([\d.,]+)", text):
            offsets.append(int(row[0].text) / 1e9 - float(found[1].replace(",", "")))
    if not offsets:
        sys.exit(f"{folder.name}: the trace has none of the app's clock marks")
    offset = statistics.median(offsets)
    if max(abs(o - offset) for o in offsets) > 0.05:
        sys.exit(f"{folder.name}: the trace's clock and the app's disagree")
    if next(rows(folder / "frames.xml"), None) is None:
        sys.exit(f"{folder.name}: Instruments recorded no frames, so no dropped frames would mean nothing")
    return [(int(r[0].text) / 1e9 - offset, int(r[1].text) / 1e6) for r in rows(folder / "hitches.xml")]


def share(values, part):
    return sorted(values)[min(len(values) - 1, int(len(values) * part))] if values else 0


def read_run(folder):
    data = json.loads((folder / "recording.json").read_text())
    late = read_trace(folder)
    screen = (folder / "screen").read_text() if (folder / "screen").exists() else "library"
    expected = EXPECTED if screen == "library" else SEARCH_EXPECTED
    frame = 1 / data["refreshRate"]
    ticks, processor = data["ticks"], data["processor"]
    result, problems = {}, []
    if ticks and (opened := data["phases"][0])["name"] == "open" and opened.get("end"):
        # The first posters arrive just after the grid does.
        opened["end"] += 1
    data["phases"] = [p for p in data["phases"] if p.get("end")]
    first = next(p for p in data["phases"] if p["name"] == "slow-new")
    row = abs(first["offsetAtEnd"] - first["offsetAtBegin"]) / expected["slow-new"]
    if not row:
        sys.exit(f"{folder.name}: the grid did not scroll")
    for phase in data["phases"]:
        name, begin, end = phase["name"], phase["begin"], phase["end"]
        moves = [m for m in data["moves"] if begin <= m <= end]
        if name in expected and len(moves) < expected[name]:
            problems.append(f"{name}: focus moved {len(moves)} times, not {expected[name]}")
        passed = len(moves)
        if name in HOLDS:
            passed = abs(phase["offsetAtEnd"] - phase["offsetAtBegin"]) / row
            if passed < HOLDS[name]:
                problems.append(f"{name}: held, but only {passed:.0f} rows went by")
        # From the first move until the last has settled.
        start, stop = (begin, end) if not moves or name in ("open", "jump") else (moves[0] - 0.05, min(end, moves[-1] + 0.6))
        at = [i for i in range(1, len(ticks)) if start <= ticks[i] <= stop]
        gaps = [ticks[i] - ticks[i - 1] for i in at]
        # Work is charged to the callback after it.
        work = [(processor[i] - processor[i - 1]) * 1000 for i in at]
        hitches = [ms for t, ms in late if start <= t <= stop] if late is not None else None
        result[name] = {
            "moves": len(moves), "seconds": stop - start,
            "passed": passed, "rate": passed / (moves[-1] - moves[0]) if len(moves) > 1 and name not in ("open", "jump") else 0,
            "dropped": len(hitches) if hitches is not None else None,
            "late_ms": sum(hitches) if hitches is not None else None,
            "late_ratio": sum(hitches) / (stop - start) if hitches is not None else None,
            "worst_ms": max(hitches, default=0) if hitches is not None else None,
            "app_missed": sum(max(0, round(g / frame) - 1) for g in gaps),
            "app_worst_ms": max((g - frame for g in gaps), default=0) * 1000,
            "main_per_move": sum(work) / passed if passed else 0,
            "main_p95": share(work, 0.95),
            "over_budget": sum(w > frame * 1000 for w in work),
            "busiest_ms": max(work, default=0), "footprint_mb": phase["footprintAtEnd"] / 1048576,
        }
    unused = set() if screen == "library" else {"jump", *HOLDS}
    absent = [name for name in PHASES if name not in result and name not in unused]
    if absent:
        problems.append("missing: " + ", ".join(absent))
    return {"name": folder.name, "device": f"{data['device']}, tvOS {data['system']}", "titles": data["titles"], "screen": screen,
            "stalls": data["stalls"], "phases": result, "problems": problems}


def report(options):
    out = Path(options.folder).resolve()
    arms = {}
    for folder in sorted(out.iterdir()):
        if (folder / "recording.json").exists():
            arms.setdefault(folder.name.rsplit("-", 1)[0], []).append(read_run(folder))
    if not arms:
        sys.exit("No finished runs.")
    order = sorted(arms, key=lambda a: (int(a.rsplit("-", 1)[1]), not a.startswith("before"), a))
    heads = [f"{a.rsplit('-', 1)[0]}, {int(a.rsplit('-', 1)[1]):,}" for a in order]
    any_run = arms[order[0]][0]
    traced = all(r["phases"]["idle"]["dropped"] is not None for runs in arms.values() for r in runs)
    text = [
        f"# {any_run['screen'].capitalize()} scrolling", "",
        f"{any_run['device']}. Each title has its own artwork file. "
        + "; ".join(f"{head} titles: {len(arms[arm])} runs" for head, arm in zip(heads, order))
        + ". Figures are medians, with the lowest and highest run.",
        "",
    ]
    if any_run["stalls"]:
        text += ["**Check of the measurement itself: the main thread was blocked for 50 ms twice a second.**", ""]
    if not traced:
        text += ["No Instruments recording, so frames are the app's own callbacks, not what reached the screen. "
                 + ("Simulator frames say nothing about an Apple TV." if any_run["device"].startswith(("arm64", "x86")) else ""), ""]

    def table(title, key, digits=0, unit=""):
        text.extend([f"## {title}", "", "| | " + " | ".join(heads) + " |", "|---|" + "---:|" * len(order)])
        for phase in (p for p in PHASES if any(p in r["phases"] for runs in arms.values() for r in runs)):
            cells = []
            for arm in order:
                values = [r["phases"][phase][key] for r in arms[arm] if phase in r["phases"]]
                if not values:
                    cells.append("–")
                    continue
                middle, low, high = statistics.median(values), min(values), max(values)
                spread = f" ({low:.{digits}f}–{high:.{digits}f})" if len(values) > 1 else ""
                cells.append(f"{middle:.{digits}f}{unit}{spread}")
            text.append(f"| {LABELS[phase]} | " + " | ".join(cells) + " |")
        if key in ("dropped", "late_ms", "app_missed", "over_budget"):
            totals = [[sum(p[key] for n, p in r["phases"].items() if n not in ("idle", "open", "jump")) for r in arms[a]] for a in order]
            text.append("| **All scrolling** | " + " | ".join(
                f"**{statistics.median(t):.{digits}f}{unit}** ({min(t):.{digits}f}–{max(t):.{digits}f})" for t in totals) + " |")
        text.append("")

    if traced:
        table("Dropped frames", "dropped")
        table("Time lost to them", "late_ms", 0, " ms")
        table("Lost time per second of scrolling", "late_ratio", 1, " ms")
        table("Worst single delay", "worst_ms", 0, " ms")
    table("Frames the app itself missed", "app_missed")
    table("Longest the app fell behind", "app_worst_ms", 0, " ms")
    table("Main-thread work per press, or per row while held", "main_per_move", 1, " ms")
    table("Most main-thread work in one frame", "busiest_ms", 1, " ms")
    table("Main-thread work in the busiest 5% of frames", "main_p95", 1, " ms")
    table("Frames whose main-thread work alone was over budget", "over_budget")
    table("Rows or posters passed per second", "rate", 1)
    table("Memory at the end of each part", "footprint_mb", 0, " MB")
    problems = [f"- {r['name']}: {p}" for runs in arms.values() for r in runs for p in r["problems"]]
    text += ["## Runs that did not do all their work", "", *(problems or ["None."]), ""]
    (out / "report.md").write_text("\n".join(text))
    (out / "report.json").write_text(json.dumps(arms, indent=1))
    print("\n".join(text))
    print(out / "report.md")
    if problems:
        sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    def place(command):
        where = command.add_mutually_exclusive_group(required=True)
        where.add_argument("--device", help="Apple TV UDID")
        where.add_argument("--simulator", help="tvOS simulator UDID")

    one = commands.add_parser("build")
    one.add_argument("--arm", required=True)
    one.add_argument("--source", required=True)
    one.add_argument("--team", default="")
    place(one)
    one.set_defaults(action=build)
    two = commands.add_parser("run")
    two.add_argument("--arms", default="before,after")
    two.add_argument("--source", action="append", default=[], metavar="ARM=CHECKOUT")
    two.add_argument("--runs", type=int, default=3)
    two.add_argument("--titles", default="5000,150000", help="library sizes to test")
    two.add_argument("--screen", choices=["library", "search", "filters"], default="library",
                     help="filters is Search with its filters and Ask AI, in newer versions; use about 200 titles for both")
    two.add_argument("--install", action="store_true", help="install the arms on the device first")
    two.add_argument("--stall", action="store_true", help="block the main thread on purpose, to check the measurement")
    two.add_argument("--profile", action="store_true", help="also record a CPU profile; do not compare these runs")
    two.add_argument("--light", action="store_true",
                     help="no Instruments: about 1 MB a run instead of hundreds; frames are the app's own count")
    two.add_argument("--out", required=True)
    place(two)
    two.set_defaults(action=run)
    three = commands.add_parser("report")
    three.add_argument("folder")
    three.set_defaults(action=report)
    options = parser.parse_args()
    options.action(options)


if __name__ == "__main__":
    main()
