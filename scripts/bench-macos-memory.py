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

# Use the SDK's struct layout. RSS includes shared resident pages; footprint
# is the memory the kernel attributes to this process.
PROBE = """
#import <Cocoa/Cocoa.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
// Wait for the terminal parser to reach the end of the byte stream.
static int sync_terminal(void) {
    struct termios saved, raw;
    if (tcgetattr(STDIN_FILENO, &saved)) return 1;
    raw = saved;
    cfmakeraw(&raw);
    raw.c_cc[VMIN] = 0;
    raw.c_cc[VTIME] = 50;
    if (tcsetattr(STDIN_FILENO, TCSANOW, &raw)) return 1;
    char reply[64] = {0};
    size_t used = 0;
    if (write(STDOUT_FILENO, "\\033[6n", 4) == 4) {
        while (used < sizeof(reply)-1) {
            ssize_t n = read(STDIN_FILENO, reply + used, sizeof(reply)-1-used);
            if (n <= 0) break;
            used += (size_t)n;
            if (memchr(reply, 'R', used)) break;
        }
    }
    tcsetattr(STDIN_FILENO, TCSANOW, &saved);
    unsigned row = 0, col = 0;
    int end = 0;
    if (sscanf(reply, "\\033[%u;%uR%n", &row, &col, &end) == 2 && row && col && end == (int)used)
        return 0;
    fprintf(stderr, "No valid cursor-position reply (%zu bytes received).\\n", used);
    return 1;
}
int main(int argc, char **argv) {
    struct rusage_info_v4 r;
    if (argc == 2 && !strcmp(argv[1], "--sync-terminal")) return sync_terminal();
    if (argc != 3) return 1;
    BOOL hidden=strcmp(argv[2],"hidden")==0;
    pid_t pid=atoi(argv[1]);
    NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if(hidden && !app.hidden) {
        [app hide];
        for(int i=0;i<12 && !app.hidden;i++) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    }
    if (!hidden && !app.active) {
        [app activateWithOptions:NSApplicationActivateIgnoringOtherApps];
        for(int i=0;i<12 && !app.active;i++) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    }
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID));
    int visible=0;
    NSInteger windowNumber=0;
    NSPoint center=NSZeroPoint;
    for (NSDictionary *w in windows) {
        NSDictionary *b=w[(id)kCGWindowBounds];
        if ([w[(id)kCGWindowOwnerPID] intValue]==pid && [w[(id)kCGWindowLayer] intValue]==0 &&
            [b[@"Width"] intValue]>100 && [b[@"Height"] intValue]>100) {
            visible++;
            windowNumber=[w[(id)kCGWindowNumber] integerValue];
            center=NSMakePoint([b[@"X"] doubleValue]+[b[@"Width"] doubleValue]/2,
                               [b[@"Y"] doubleValue]+[b[@"Height"] doubleValue]/2);
        }
    }
    if(hidden ? (!app.hidden || visible!=0) : (!app.active || visible!=1)) return 2;
    if (!hidden) {
        // The WindowServer lists the frontmost windows first in global display coordinates.
        for (NSDictionary *w in windows) {
            if ([w[(id)kCGWindowNumber] integerValue] == windowNumber) break;
            if ([w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowAlpha] doubleValue] == 0) continue;
            CGRect bounds;
            if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &bounds)
                && CGRectContainsPoint(bounds, center)) return 2;
        }
    }
    if(proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&r)) return 1;
    printf("%llu %llu %llu\\n", r.ri_phys_footprint, r.ri_resident_size, r.ri_lifetime_max_phys_footprint);
}
"""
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
        subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Wno-deprecated-declarations", "-x", "objective-c", "-", "-framework", "Cocoa", "-o", probe], input=PROBE, text=True, check=True)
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
