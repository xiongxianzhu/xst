"""Compare GUI process memory on macOS, using disposable fish sessions."""
import argparse
import json
from pathlib import Path
import random
import shutil
import statistics
import subprocess
import tempfile
import time

STARTUP = """
if status is-interactive
    cd "$XST_BENCH"
    fish_prompt
    ps -o ppid= -p $fish_pid > "$XST_BENCH/app-pid"
    while not test -e "$XST_BENCH/go"
        stty size > "$XST_BENCH/size"
        sleep 0.1
    end
    cat "$XST_BENCH/output"
    echo FINISHED
    "$XST_BENCH_PROBE" --sync-terminal 2>"$XST_BENCH/sync-error"
    echo $status > "$XST_BENCH/done"
end
"""


def run_case(binary, ghost, directory, probe, fish, settings, workload="log"):
    config = directory / ".config/xst"
    config.mkdir(parents=True)
    (config / "config.json").write_text(json.dumps(settings))
    (directory / "fish").mkdir()
    # An interactive fish otherwise starts a detached man-page indexer on first launch.
    cache = directory / ".cache"
    (cache / "fish/generated_completions").mkdir(parents=True)
    (directory / "fish/config.fish").write_text(STARTUP)
    with (directory / "output").open("w") as out:
        rng = random.Random(0)
        for i in range(50_000):
            message = "test 中文 output; short terminal log line"
            if workload == "distinct":
                message = f"中文 {rng.getrandbits(144):036x}"
            out.write(f"\033[32m{i:06}\033[0m {message}\n")
    args = [binary]
    if ghost:
        rows, cols = ghost
        args += ["--config-default-files=false", "--shell-integration=none", "--scrollback-limit=0",
                 "--window-save-state=never", "--window-padding-x=12", "--window-padding-y=12",
                 "--font-size=14", "--font-family=Menlo", "--background-opacity=0.94",
                 f"--window-width={cols}", f"--window-height={rows}", "-e", fish, "-il"]
    bundle = Path(binary).resolve().parents[2]
    log = directory / "stderr"
    launch = ["open", "-n", "-a", str(bundle), "--stderr", str(log)]
    for key, value in {"HOME": directory, "XDG_CONFIG_HOME": directory, "XDG_DATA_HOME": directory,
                       "XDG_CACHE_HOME": cache,
                       "CFFIXED_USER_HOME": directory, "XST_BENCH": directory,
                       "XST_BENCH_PROBE": probe.resolve()}.items():
        launch += ["--env", f"{key}={value}"]
    existing = set(subprocess.check_output(["ps", "-A", "-o", "pid="], text=True).split())
    subprocess.run(launch + ["--args", *args[1:]], check=True)
    def wait_file(name):
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if (directory / name).exists() and (directory / name).stat().st_size:
                return
            time.sleep(.025)
        hint = " Verify that fish is listed in /etc/shells." if name == "app-pid" else ""
        raise RuntimeError(f"{binary}: timed out waiting for {name}.{hint}")
    wait_file("app-pid")
    pid = (directory / "app-pid").read_text().strip()
    # Ghostty can insert /usr/bin/login between the fish process and the app.
    while pid not in existing and int(pid) > 1:
        parent, command = subprocess.check_output(["ps", "-p", pid, "-o", "ppid=,comm="], text=True).strip().split(maxsplit=1)
        if Path(command).resolve() == Path(binary).resolve():
            break
        pid = parent
    else:
        raise RuntimeError("The session was not owned by a newly launched terminal")
    try:
        def measure(state="visible"):
            samples = []
            deadline = time.monotonic() + 15
            while len(samples) < 6:
                reading = subprocess.run([probe, pid, state], capture_output=True, text=True)
                if reading.returncode == 2 and time.monotonic() < deadline:
                    time.sleep(.2)
                    continue
                reading.check_returncode()
                samples.append([int(v) / 2**20 for v in reading.stdout.split()])
                time.sleep(.3)
            return dict(zip(("footprint_mib", "rss_mib", "peak_footprint_mib"),
                            (round(statistics.median(v), 2) for v in zip(*samples))))

        wait_file("size")
        time.sleep(2)
        idle = measure()
        (directory / "go").touch()
        wait_file("done")
        if (directory / "done").read_text().strip() != "0":
            error = (directory / "sync-error").read_text().strip()
            raise RuntimeError(f"{binary}: terminal did not acknowledge the final output. {error}")
        grid = [int(v) for v in (directory / "size").read_text().split()]
        time.sleep(2)
        after = measure()
        return dict(grid=grid, idle=idle, after_output=after, hidden=measure("hidden"))
    finally:
        # Only terminate the isolated executable we launched and identified above.
        subprocess.run(["kill", "-TERM", pid], check=False)



def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xst", default="build/xst.app/Contents/MacOS/xst")
    parser.add_argument("--ghostty", default="/Applications/Ghostty.app/Contents/MacOS/ghostty")
    parser.add_argument("--previous", help="Optional older xst executable to measure")
    parser.add_argument("--xst-only", action="store_true", help="Run without Ghostty")
    parser.add_argument("--workload", choices=("log", "distinct"), default="log",
                        help="Use repeated messages or distinct pseudo-random identifiers")
    parser.add_argument("--rounds", type=int, default=3)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    fish = shutil.which("fish")
    if not fish:
        parser.error("fish is required")
    config_file = Path.home() / ".config/xst/config.json"
    if not config_file.is_file():
        parser.error("Run xst once to create its config.json before benchmarking")
    settings = json.loads(config_file.read_text())
    settings.update(font={"family": "Menlo", "size": 14}, shell=fish, appearance="dark", opacity=.94,
                    backgroundImagePath="", menuBarExtra=False, remoteHosts=[], appIcon="cursor-cat",
                    shortcuts={})
    with tempfile.TemporaryDirectory(prefix="xst-bench-") as tmp:
        directory = Path(tmp)
        probe = directory / "measure"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O",
                        Path(__file__).with_name("MemoryProbe.swift"), "-o", probe], check=True)
        ghost_grid = (22, 88)
        for iteration in range(args.rounds):
            def measure(binary, grid=None):
                with tempfile.TemporaryDirectory(dir=directory) as case:
                    return run_case(binary, grid, Path(case), probe, fish, settings, args.workload)

            binaries = [("xst", args.xst)]
            if args.previous:
                binaries.append(("previous", args.previous))
            if iteration % 2:
                binaries.reverse()
            cases = {name: measure(binary) for name, binary in binaries}
            target = cases["xst"]
            if not args.xst_only:
                ghost = measure(args.ghostty, ghost_grid)
                if ghost["grid"] != target["grid"]:
                    ghost_grid = tuple(a + b - c for a, b, c in zip(ghost_grid, target["grid"], ghost["grid"]))
                    ghost = measure(args.ghostty, ghost_grid)
                cases["ghostty"] = ghost
            if any(v["grid"] != target["grid"] for v in cases.values()):
                raise RuntimeError(f"Terminal grids did not match: {cases}")
            print(json.dumps({"round": iteration + 1, "workload": args.workload, **cases}), flush=True)


if __name__ == "__main__":
    main()
