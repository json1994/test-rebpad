#!/usr/bin/env python3
"""Clean, zero-dependency (on macOS/Linux) CH9329/CH9329F serial HID driver.

Supports:
- Standard WCH CH9329 / CH9329F serial protocol (V1.3)
- macOS / Linux native POSIX termios (no external packages required)
- Windows via pyserial (when installed)
- Full 8-modifier + 6-key rollover (6KRO) state tracking
- Mouse buttons + absolute positioning (0..4095) + relative movement (auto-chunked) + wheel
- Guaranteed release_all() on clean exit or signal handling
"""
from __future__ import annotations

import glob
import os
import select
import struct
import sys
import time
from dataclasses import dataclass
from typing import Iterable, Optional

if os.name == "posix":
    import termios
else:
    termios = None  # type: ignore

# Modifier bit masks in byte 0 of CMD_SEND_KB_GENERAL_DATA (0x02)
MODIFIER_BITS: dict[str, int] = {
    "lctrl": 0x01,
    "ctrl": 0x01,
    "lshift": 0x02,
    "shift": 0x02,
    "lalt": 0x04,
    "alt": 0x04,
    "lwin": 0x08,
    "lcmd": 0x08,
    "win": 0x08,
    "cmd": 0x08,
    "meta": 0x08,
    "rctrl": 0x10,
    "rshift": 0x20,
    "ralt": 0x40,
    "rwin": 0x80,
    "rcmd": 0x80,
}

# Mouse button bit masks in byte 1 of 0x04 / 0x05
MOUSE_BUTTON_BITS: dict[str, int] = {
    "left": 0x01,
    "right": 0x02,
    "middle": 0x04,
}

# Standard USB HID Keyboard/Keypad Page (0x07) usage IDs
HID_KEYCODES: dict[str, int] = {
    "a": 0x04, "b": 0x05, "c": 0x06, "d": 0x07, "e": 0x08, "f": 0x09,
    "g": 0x0A, "h": 0x0B, "i": 0x0C, "j": 0x0D, "k": 0x0E, "l": 0x0F,
    "m": 0x10, "n": 0x11, "o": 0x12, "p": 0x13, "q": 0x14, "r": 0x15,
    "s": 0x16, "t": 0x17, "u": 0x18, "v": 0x19, "w": 0x1A, "x": 0x1B,
    "y": 0x1C, "z": 0x1D,
    "1": 0x1E, "2": 0x1F, "3": 0x20, "4": 0x21, "5": 0x22,
    "6": 0x23, "7": 0x24, "8": 0x25, "9": 0x26, "0": 0x27,
    "enter": 0x28, "return": 0x28, "esc": 0x29, "escape": 0x29,
    "backspace": 0x2A, "tab": 0x2B, "space": 0x2C, " ": 0x2C,
    "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30, "\\": 0x31,
    ";": 0x33, "'": 0x34, "`": 0x35, ",": 0x36, ".": 0x37, "/": 0x38,
    "capslock": 0x39,
    "f1": 0x3A, "f2": 0x3B, "f3": 0x3C, "f4": 0x3D, "f5": 0x3E, "f6": 0x3F,
    "f7": 0x40, "f8": 0x41, "f9": 0x42, "f10": 0x43, "f11": 0x44, "f12": 0x45,
    "printscreen": 0x46, "scrolllock": 0x47, "pause": 0x48,
    "insert": 0x49, "home": 0x4A, "pageup": 0x4B, "delete": 0x4C, "del": 0x4C,
    "end": 0x4D, "pagedown": 0x4E,
    "right": 0x4F, "left": 0x50, "down": 0x51, "up": 0x52,
    "numlock": 0x53,
    "num/": 0x54, "num*": 0x55, "num-": 0x56, "num+": 0x57, "numenter": 0x58,
    "num1": 0x59, "num2": 0x5A, "num3": 0x5B, "num4": 0x5C, "num5": 0x5D,
    "num6": 0x5E, "num7": 0x5F, "num8": 0x60, "num9": 0x61, "num0": 0x62,
    "num.": 0x63,
}


@dataclass
class ChipInfo:
    version_raw: int
    usb_connected: bool
    num_lock: bool
    caps_lock: bool
    scroll_lock: bool
    host_sleeping: bool
    raw: bytes


@dataclass
class ChipConfig:
    work_mode: int
    uart_mode: int
    addr: int
    baudrate: int
    pack_interval_ms: int
    vid: int
    pid: int
    raw: bytes


class _PosixSerialPort:
    """Zero-dependency POSIX raw 8N1 serial transport."""

    def __init__(self, port: str, baudrate: int):
        assert termios is not None
        baud_map = {
            4800: termios.B4800,
            9600: termios.B9600,
            19200: termios.B19200,
            38400: termios.B38400,
            57600: termios.B57600,
            115200: termios.B115200,
            230400: termios.B230400,
        }
        if baudrate not in baud_map:
            raise ValueError(f"Unsupported POSIX termios baudrate: {baudrate}")
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        attrs = termios.tcgetattr(self.fd)
        attrs[0] = 0
        attrs[1] = 0
        attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        attrs[3] = 0
        bconst = baud_map[baudrate]
        attrs[4] = bconst
        attrs[5] = bconst
        attrs[6][termios.VMIN] = 0
        attrs[6][termios.VTIME] = 0
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        termios.tcflush(self.fd, termios.TCIOFLUSH)

    def flush_input(self) -> None:
        assert termios is not None
        termios.tcflush(self.fd, termios.TCIFLUSH)

    def write(self, data: bytes) -> int:
        return os.write(self.fd, data)

    def read_frame(self, expect_min: int, timeout: float, idle_gap: float = 0.015) -> bytes:
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            rem = max(0.001, deadline - time.monotonic())
            r, _, _ = select.select([self.fd], [], [], rem)
            if r:
                chunk = os.read(self.fd, 256)
                if chunk:
                    buf.extend(chunk)
                    if len(buf) >= expect_min:
                        if expect_min <= 7:
                            break
                        deadline = min(deadline, time.monotonic() + idle_gap)
        return bytes(buf)

    def close(self) -> None:
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None


class _PySerialPort:
    """Fallback transport using pyserial (used on Windows)."""

    def __init__(self, port: str, baudrate: int):
        import serial  # type: ignore

        self._ser = serial.Serial(port, baudrate=baudrate, timeout=0.05)

    def flush_input(self) -> None:
        self._ser.reset_input_buffer()

    def write(self, data: bytes) -> int:
        return int(self._ser.write(data))

    def read_frame(self, expect_min: int, timeout: float, idle_gap: float = 0.015) -> bytes:
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            waiting = self._ser.in_waiting
            chunk = self._ser.read(max(1, waiting))
            if chunk:
                buf.extend(chunk)
                if len(buf) >= expect_min:
                    if expect_min <= 7:
                        break
                    deadline = min(deadline, time.monotonic() + idle_gap)
        return bytes(buf)

    def close(self) -> None:
        self._ser.close()


def find_serial_ports() -> list[str]:
    """Return likely CH343/CH340 serial port paths on the current platform."""
    if sys.platform == "darwin":
        candidates = sorted(
            glob.glob("/dev/cu.usbmodem*")
            + glob.glob("/dev/cu.wchusbserial*")
            + glob.glob("/dev/cu.usbserial*")
        )
        return candidates
    try:
        import serial.tools.list_ports  # type: ignore

        return [p.device for p in serial.tools.list_ports.comports()]
    except ImportError:
        return []


def auto_detect_port(baudrates: Iterable[int] = (115200, 9600)) -> tuple[str, int]:
    """Probe serial ports and return the first (port, baudrate) that replies to CMD_GET_INFO."""
    ports = find_serial_ports()
    if not ports:
        raise RuntimeError("No USB serial ports found. Is the CH9329 serial side plugged in?")
    for port in ports:
        for baud in baudrates:
            try:
                with CH9329(port, baudrate=baud, auto_release=False) as dev:
                    info = dev.get_info(timeout=0.15)
                    if info is not None:
                        return port, baud
            except Exception:
                continue
    raise RuntimeError(f"CH9329 did not respond on ports={ports} at baudrates={list(baudrates)}")


class CH9329:
    """Stateful CH9329 / CH9329F HID controller."""

    def __init__(
        self,
        port: Optional[str] = None,
        baudrate: int = 115200,
        addr: int = 0x00,
        wait_ack: bool = True,
        auto_release: bool = True,
    ):
        if port is None:
            port, baudrate = auto_detect_port((baudrate, 115200, 9600))
        self.port_name = port
        self.baudrate = baudrate
        self.addr = addr
        self.wait_ack = wait_ack
        self.auto_release = auto_release

        if os.name == "posix":
            self._transport = _PosixSerialPort(port, baudrate)
        else:
            self._transport = _PySerialPort(port, baudrate)

        # Stateful HID tracking
        self._modifiers: int = 0
        self._keys: list[int] = []  # up to 6 active regular HID keycodes
        self._mouse_buttons: int = 0
        self._last_abs_x: int = 0
        self._last_abs_y: int = 0

    def __enter__(self) -> "CH9329":
        return self

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        try:
            if self.auto_release:
                self.release_all()
        finally:
            self.close()

    def close(self) -> None:
        self._transport.close()

    def build_frame(self, cmd: int, data: bytes) -> bytes:
        body = bytes([0x57, 0xAB, self.addr, cmd, len(data)]) + data
        return body + bytes([sum(body) & 0xFF])

    def send_cmd(
        self,
        cmd: int,
        data: bytes,
        wait_ack: Optional[bool] = None,
        expect_min: int = 7,
        timeout: float = 0.2,
    ) -> bytes:
        if wait_ack is None:
            wait_ack = self.wait_ack
        frame = self.build_frame(cmd, data)
        if wait_ack:
            self._transport.flush_input()
        self._transport.write(frame)
        if not wait_ack:
            return b""
        return self._transport.read_frame(expect_min=expect_min, timeout=timeout)

    @staticmethod
    def is_ack_ok(resp: bytes, cmd: int) -> bool:
        return (
            len(resp) >= 7
            and resp[0] == 0x57
            and resp[1] == 0xAB
            and resp[3] == (cmd | 0x80)
            and resp[5] == 0x00
        )

    # ---------- Device info & config ----------

    def get_info(self, timeout: float = 0.2) -> Optional[ChipInfo]:
        resp = self.send_cmd(0x01, b"", wait_ack=True, expect_min=14, timeout=timeout)
        if len(resp) < 14 or resp[0] != 0x57 or resp[1] != 0xAB or resp[3] != 0x81:
            return None
        if (sum(resp[:13]) & 0xFF) != resp[13]:
            return None
        p = resp[5:13]
        return ChipInfo(
            version_raw=p[0],
            usb_connected=(p[1] == 0x01),
            num_lock=bool(p[2] & 0x01),
            caps_lock=bool(p[2] & 0x02),
            scroll_lock=bool(p[2] & 0x04),
            host_sleeping=(p[3] == 0x03),
            raw=resp[:14],
        )

    def get_config(self, timeout: float = 0.35) -> Optional[ChipConfig]:
        resp = self.send_cmd(0x08, b"", wait_ack=True, expect_min=56, timeout=timeout)
        if len(resp) < 56 or resp[0] != 0x57 or resp[1] != 0xAB or resp[3] != 0x88:
            return None
        if (sum(resp[:-1]) & 0xFF) != resp[-1]:
            return None
        p = resp[5:-1]
        return ChipConfig(
            work_mode=p[0],
            uart_mode=p[1],
            addr=p[2],
            baudrate=struct.unpack(">I", p[3:7])[0],
            pack_interval_ms=struct.unpack(">H", p[9:11])[0],
            vid=struct.unpack("<H", p[11:13])[0],
            pid=struct.unpack("<H", p[13:15])[0],
            raw=resp,
        )

    def reset_chip(self) -> bool:
        resp = self.send_cmd(0x0F, b"", wait_ack=True)
        return self.is_ack_ok(resp, 0x0F)

    # ---------- Keyboard (0x02) ----------

    def _flush_keyboard(self) -> bool:
        padded = self._keys[:6] + [0] * (6 - len(self._keys[:6]))
        payload = bytes([self._modifiers & 0xFF, 0x00] + padded)
        resp = self.send_cmd(0x02, payload)
        return True if not self.wait_ack else self.is_ack_ok(resp, 0x02)

    def key_down(self, key: str | int) -> bool:
        if isinstance(key, int):
            code = key & 0xFF
            if code not in self._keys and len(self._keys) < 6:
                self._keys.append(code)
            return self._flush_keyboard()

        k = key.lower()
        if k in MODIFIER_BITS:
            self._modifiers |= MODIFIER_BITS[k]
            return self._flush_keyboard()
        if k not in HID_KEYCODES:
            raise ValueError(f"Unknown key name: {key!r}")
        code = HID_KEYCODES[k]
        if code not in self._keys:
            if len(self._keys) >= 6:
                raise RuntimeError("CH9329 supports at most 6 simultaneous regular keys (6KRO)")
            self._keys.append(code)
        return self._flush_keyboard()

    def key_up(self, key: str | int) -> bool:
        if isinstance(key, int):
            code = key & 0xFF
            self._keys = [c for c in self._keys if c != code]
            return self._flush_keyboard()

        k = key.lower()
        if k in MODIFIER_BITS:
            self._modifiers &= ~MODIFIER_BITS[k]
            return self._flush_keyboard()
        if k not in HID_KEYCODES:
            raise ValueError(f"Unknown key name: {key!r}")
        code = HID_KEYCODES[k]
        self._keys = [c for c in self._keys if c != code]
        return self._flush_keyboard()

    def tap_key(self, key: str | int, hold_s: float = 0.03) -> bool:
        ok1 = self.key_down(key)
        if hold_s > 0:
            time.sleep(hold_s)
        ok2 = self.key_up(key)
        return ok1 and ok2

    def release_keys(self) -> bool:
        self._modifiers = 0
        self._keys.clear()
        return self._flush_keyboard()

    # ---------- Mouse (0x04 abs / 0x05 rel) ----------

    @staticmethod
    def _encode_abs_coord(pos: float, size: int) -> int:
        if size <= 1:
            return 0
        # Map pixel center [0, size-1] onto CH9329 HID range [0, 4095]
        scaled = int(round((float(pos) * 4096.0) / float(size)))
        return max(0, min(4095, scaled))

    def move_abs_raw(self, raw_x: int, raw_y: int, wheel: int = 0) -> bool:
        rx = max(0, min(4095, int(raw_x)))
        ry = max(0, min(4095, int(raw_y)))
        w = max(-127, min(127, int(wheel))) & 0xFF
        self._last_abs_x = rx
        self._last_abs_y = ry
        payload = struct.pack("<BBHHB", 0x02, self._mouse_buttons & 0x07, rx, ry, w)
        resp = self.send_cmd(0x04, payload)
        return True if not self.wait_ack else self.is_ack_ok(resp, 0x04)

    def move_abs(self, x: float, y: float, screen_w: int, screen_h: int) -> bool:
        rx = self._encode_abs_coord(x, screen_w)
        ry = self._encode_abs_coord(y, screen_h)
        return self.move_abs_raw(rx, ry)

    def move_rel(self, dx: int, dy: int, wheel: int = 0) -> bool:
        rem_x, rem_y = int(dx), int(dy)
        rem_w = max(-127, min(127, int(wheel)))
        ok = True
        first = True
        while first or rem_x != 0 or rem_y != 0:
            first = False
            step_x = max(-127, min(127, rem_x))
            step_y = max(-127, min(127, rem_y))
            step_w = rem_w
            rem_x -= step_x
            rem_y -= step_y
            rem_w = 0
            payload = bytes([
                0x01,
                self._mouse_buttons & 0x07,
                step_x & 0xFF,
                step_y & 0xFF,
                step_w & 0xFF,
            ])
            resp = self.send_cmd(0x05, payload)
            if self.wait_ack and not self.is_ack_ok(resp, 0x05):
                ok = False
        return ok

    def mouse_down(self, button: str = "left") -> bool:
        b = button.lower()
        if b not in MOUSE_BUTTON_BITS:
            raise ValueError(f"Unknown mouse button: {button!r}")
        self._mouse_buttons |= MOUSE_BUTTON_BITS[b]
        return self.move_rel(0, 0)

    def mouse_up(self, button: str = "left") -> bool:
        b = button.lower()
        if b not in MOUSE_BUTTON_BITS:
            raise ValueError(f"Unknown mouse button: {button!r}")
        self._mouse_buttons &= ~MOUSE_BUTTON_BITS[b]
        return self.move_rel(0, 0)

    def click(self, button: str = "left", hold_s: float = 0.03) -> bool:
        ok1 = self.mouse_down(button)
        if hold_s > 0:
            time.sleep(hold_s)
        ok2 = self.mouse_up(button)
        return ok1 and ok2

    def scroll(self, delta: int) -> bool:
        """Scroll wheel: positive = up, negative = down."""
        return self.move_rel(0, 0, wheel=delta)

    def release_mouse(self) -> bool:
        self._mouse_buttons = 0
        return self.move_rel(0, 0, wheel=0)

    def release_all(self) -> bool:
        ok_k = self.release_keys()
        ok_m = self.release_mouse()
        return ok_k and ok_m
