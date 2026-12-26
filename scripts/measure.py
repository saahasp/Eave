#!/usr/bin/env python3
"""Measure Eave Release launches and visible-window idle resource use."""

import argparse
import json
from pathlib import Path
import platform
import selectors
import statistics
import subprocess
import time


def sample(helper, pid):
    return json.loads(subprocess.check_output([helper, str(pid)], text=True))


def launch(binary):
    start = time.monotonic()
    process = subprocess.Popen([binary, "--mark-launch"], stdout=subprocess.PIPE)
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            if not selector.select(timeout=10):
                raise RuntimeError("No visible-window marker within 10 seconds")
            if process.stdout.readline() != b"EAVE_WINDOW_READY\n":
                raise RuntimeError("App exited before emitting visible-window marker")
        return process, time.monotonic() - start
    except BaseException:
        stop(process)
        raise


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    process.stdout.close()


def measure_usage(helper, pid, seconds):
    before = sample(helper, pid)
    start = time.monotonic()
    time.sleep(seconds)
    after = sample(helper, pid)
    elapsed = time.monotonic() - start
    return {
        "sample_seconds": round(elapsed, 2),
        "cpu_pct_one_core": round((after["cpu_ns"] - before["cpu_ns"]) / elapsed / 1e7, 4),
        "resident_mib_end": round(after["resident_bytes"] / 2**20, 2),
        "physical_footprint_mib_end": round(after["footprint_bytes"] / 2**20, 2),
        "package_idle_wakeups": after["idle_wakeups"] - before["idle_wakeups"],
        "interrupt_wakeups": after["interrupt_wakeups"] - before["interrupt_wakeups"],
        "kernel_energy_nj_delta": after["energy_nj"] - before["energy_nj"],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--launches", type=int, default=20)
    parser.add_argument("--idle-seconds", type=int, default=600)
    parser.add_argument("--app", type=Path, help="Path to an alternative Eave.app bundle")
    parser.add_argument("--pid", type=int, help="Measure an already running Eave process")
    parser.add_argument("--scenario", choices=["hidden-idle", "active"], help="Required with --pid")
    args = parser.parse_args()
    if args.launches < 2 or args.idle_seconds < 1:
        parser.error("Use at least two launches and one second of idle time")
    if (args.pid is None) != (args.scenario is None):
        parser.error("Use --pid and --scenario together")

    project = Path(__file__).resolve().parents[1]
    bundle = args.app or project / ".build/app/release/Eave.app"
    binary = bundle.resolve() / "Contents/MacOS/Eave"
    helper = project / ".build/process-usage"
    subprocess.run(["xcrun", "clang", str(project / "scripts/process-usage.c"),
                    "-O2", "-o", helper], check=True)
    environment = {
        "macos": platform.mac_ver()[0],
        "power_at_start": subprocess.check_output(
            ["pmset", "-g", "ps"], text=True
        ).splitlines()[0],
    }
    if args.pid is not None:
        usage = measure_usage(helper, args.pid, args.idle_seconds)
        print(json.dumps({**environment, "scenario": args.scenario, **usage}, indent=2))
        return
    launches = []
    for _ in range(args.launches):
        process, elapsed = launch(binary)
        stop(process)
        launches.append(elapsed * 1000)

    process, _ = launch(binary)
    try:
        time.sleep(5)
        usage = measure_usage(helper, process.pid, args.idle_seconds)
    finally:
        stop(process)

    p95 = sorted(launches)[(95 * len(launches) + 99) // 100 - 1]
    print(json.dumps({
        **environment,
        "scenario": "visible-idle",
        "app": str(bundle.resolve()),
        "launches": len(launches),
        "launch_samples_ms": [round(sample_ms, 1) for sample_ms in launches],
        "launch_median_ms": round(statistics.median(launches), 1),
        "launch_p95_ms": round(p95, 1),
        **usage,
    }, indent=2))


if __name__ == "__main__":
    main()
