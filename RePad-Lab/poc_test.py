#!/usr/bin/env python3
"""RePad-Lab POC 002 verification suite for CH9329F on macOS."""
from __future__ import annotations

import argparse
import statistics
import time

from ch9329 import CH9329
from macos_probe import (
    get_cursor_pos,
    get_main_display_size,
    is_key_down,
    is_mouse_button_down,
)


def cmd_info(dev: CH9329) -> None:
    info = dev.get_info()
    cfg = dev.get_config()
    print(f"Port: {dev.port_name} @ {dev.baudrate} bps")
    if info:
        print(
            f"ChipInfo: ver=0x{info.version_raw:02X}, usb_connected={info.usb_connected}, "
            f"leds=(num={info.num_lock}, caps={info.caps_lock}, scroll={info.scroll_lock}), "
            f"host_sleeping={info.host_sleeping}"
        )
    else:
        print("ChipInfo: FAILED")
    if cfg:
        print(
            f"ChipConfig: work_mode=0x{cfg.work_mode:02X}, uart_mode=0x{cfg.uart_mode:02X}, "
            f"baud={cfg.baudrate}, pack_interval={cfg.pack_interval_ms}ms, "
            f"VID=0x{cfg.vid:04X}, PID=0x{cfg.pid:04X}"
        )
    else:
        print("ChipConfig: FAILED")


def cmd_latency(dev: CH9329, samples: int = 100) -> None:
    rtts: list[float] = []
    ok = 0
    for _ in range(samples):
        t0 = time.perf_counter()
        res = dev.move_rel(0, 0)
        dt = (time.perf_counter() - t0) * 1000.0
        if res:
            ok += 1
            rtts.append(dt)
    if not rtts:
        print(f"Latency: FAILED ({ok}/{samples})")
        return
    s = sorted(rtts)
    p50 = statistics.median(s)
    p95 = s[min(len(s) - 1, int(len(s) * 0.95))]
    print(
        f"Latency ({ok}/{samples} ACKs @ {dev.baudrate} bps): "
        f"min={s[0]:.2f} ms | p50={p50:.2f} ms | p95={p95:.2f} ms | max={s[-1]:.2f} ms"
    )


def cmd_abs_accuracy(dev: CH9329) -> None:
    w, h = get_main_display_size()
    orig_x, orig_y = get_cursor_pos()
    print(f"Display logical size: {w}x{h} (original cursor: {orig_x:.1f}, {orig_y:.1f})")

    # Test center, 4 edges (inset 10px to avoid macOS hot-corners/dock triggers),
    # 4 quadrants, and exact near-origin edge (x=5, y=5)
    targets = [
        ("center", w // 2, h // 2),
        ("top-left-near", 5, 5),
        ("top-left-safe", 40, 40),
        ("top-right-safe", w - 40, 40),
        ("bottom-left-safe", 40, h - 40),
        ("bottom-right-safe", w - 40, h - 40),
        ("mid-top", w // 2, 20),
        ("mid-bottom", w // 2, h - 20),
        ("mid-left", 20, h // 2),
        ("mid-right", w - 20, h // 2),
    ]

    max_err_x = 0.0
    max_err_y = 0.0
    for name, tx, ty in targets:
        dev.move_abs(tx, ty, w, h)
        time.sleep(0.06)
        ax, ay = get_cursor_pos()
        ex = abs(ax - tx)
        ey = abs(ay - ty)
        max_err_x = max(max_err_x, ex)
        max_err_y = max(max_err_y, ey)
        print(
            f"  {name:18s} target=({tx:4d}, {ty:4d}) -> actual=({ax:7.2f}, {ay:7.2f}) "
            f"err=({ex:5.2f}, {ey:5.2f})"
        )

    # Restore original cursor position
    dev.move_abs(orig_x, orig_y, w, h)
    time.sleep(0.05)
    print(f"Max absolute error: dx={max_err_x:.2f} pt, dy={max_err_y:.2f} pt")


def cmd_rel_move(dev: CH9329) -> None:
    w, h = get_main_display_size()
    orig_x, orig_y = get_cursor_pos()
    # Center cursor first so relative movement never hits screen boundary
    dev.move_abs(w // 2, h // 2, w, h)
    time.sleep(0.06)
    x0, y0 = get_cursor_pos()

    # Test single-packet and multi-packet (>127) relative moves
    for dx, dy in [(20, 0), (0, 20), (-20, 0), (0, -20), (150, 0), (-150, 0)]:
        p0 = get_cursor_pos()
        ok = dev.move_rel(dx, dy)
        time.sleep(0.05)
        p1 = get_cursor_pos()
        print(
            f"  rel({dx:+4d}, {dy:+4d}) ack={ok} | "
            f"actual delta=({p1[0]-p0[0]:+6.2f}, {p1[1]-p0[1]:+6.2f})"
        )

    dev.move_abs(orig_x, orig_y, w, h)
    time.sleep(0.05)


def cmd_modifier_cleanup(dev: CH9329) -> None:
    """Safely test holding modifier key (Shift) + clean release_all() without typing characters."""
    dev.key_down("lshift")
    time.sleep(0.06)
    held_down = is_key_down("lshift")
    dev.release_all()
    time.sleep(0.06)
    held_after = is_key_down("lshift")
    mouse_after = any(is_mouse_button_down(b) for b in ("left", "right", "middle"))
    print(
        f"Modifier hold & cleanup: lshift_while_held={held_down}, "
        f"lshift_after_release={held_after}, mouse_down_after_release={mouse_after}"
    )


def cmd_interactive_keys(dev: CH9329, delay: float = 3.0) -> None:
    print(f"Focus a blank text editor within {delay:.1f}s...")
    time.sleep(delay)

    # 1. Single tap + Shift combo
    for ch in "repad":
        dev.tap_key(ch)
        time.sleep(0.03)
    dev.tap_key("space")
    dev.key_down("lshift")
    dev.tap_key("a")
    dev.key_up("lshift")
    dev.tap_key("enter")

    # 2. Simultaneous 6-key rollover (6KRO) hold & release
    combo = ["a", "s", "d", "f", "j", "k"]
    for k in combo:
        dev.key_down(k)
        time.sleep(0.02)
    held_states = {k: is_key_down(k) for k in combo}
    dev.release_all()
    time.sleep(0.05)
    after_states = {k: is_key_down(k) for k in combo}
    print(f"6KRO held states:  {held_states}")
    print(f"6KRO after release:{after_states}")


def cmd_interactive_mouse(dev: CH9329, delay: float = 3.0) -> None:
    print(f"Place cursor over a safe scrollable/draggable area within {delay:.1f}s...")
    time.sleep(delay)

    print("1) Left click")
    dev.click("left")
    time.sleep(0.3)

    print("2) Press-and-drag (+80, 0) then release")
    dev.mouse_down("left")
    time.sleep(0.05)
    print(f"   left_down={is_mouse_button_down('left')}")
    for _ in range(8):
        dev.move_rel(10, 0)
        time.sleep(0.015)
    dev.mouse_up("left")
    time.sleep(0.05)
    print(f"   left_down_after_release={is_mouse_button_down('left')}")

    print("3) Scroll down 5 notches, then up 5 notches")
    for _ in range(5):
        dev.scroll(-1)
        time.sleep(0.04)
    time.sleep(0.2)
    for _ in range(5):
        dev.scroll(1)
        time.sleep(0.04)
    dev.release_all()
    print("Interactive mouse test finished.")


def main() -> None:
    parser = argparse.ArgumentParser(description="RePad-Lab POC 002 CH9329 verification suite")
    parser.add_argument(
        "command",
        choices=[
            "info",
            "latency",
            "abs-accuracy",
            "rel-move",
            "modifier-cleanup",
            "safe-all",
            "interactive-keys",
            "interactive-mouse",
            "release",
        ],
    )
    parser.add_argument("--port", default=None, help="Serial port path (auto-detected if omitted)")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--samples", type=int, default=100)
    parser.add_argument("--delay", type=float, default=3.0)
    args = parser.parse_args()

    with CH9329(port=args.port, baudrate=args.baud) as dev:
        if args.command == "info":
            cmd_info(dev)
        elif args.command == "latency":
            cmd_latency(dev, samples=args.samples)
        elif args.command == "abs-accuracy":
            cmd_abs_accuracy(dev)
        elif args.command == "rel-move":
            cmd_rel_move(dev)
        elif args.command == "modifier-cleanup":
            cmd_modifier_cleanup(dev)
        elif args.command == "safe-all":
            print("=== [1/5] Chip Info ===")
            cmd_info(dev)
            print("\n=== [2/5] Serial Latency (100 samples) ===")
            cmd_latency(dev, samples=args.samples)
            print("\n=== [3/5] Absolute Coordinate Accuracy (no clicks) ===")
            cmd_abs_accuracy(dev)
            print("\n=== [4/5] Relative Movement Continuity (no clicks) ===")
            cmd_rel_move(dev)
            print("\n=== [5/5] Modifier Hold & Release Cleanup ===")
            cmd_modifier_cleanup(dev)
        elif args.command == "interactive-keys":
            cmd_interactive_keys(dev, delay=args.delay)
        elif args.command == "interactive-mouse":
            cmd_interactive_mouse(dev, delay=args.delay)
        elif args.command == "release":
            dev.release_all()
            print("Released all keyboard and mouse states.")


if __name__ == "__main__":
    main()
