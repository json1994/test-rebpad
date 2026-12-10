#!/usr/bin/env python3
"""Zero-dependency macOS CoreGraphics readback helpers for verifying HID input."""
from __future__ import annotations

import ctypes
import sys

if sys.platform != "darwin":
    raise RuntimeError("macos_probe.py is only supported on macOS")

_cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
_cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")


class _CGPoint(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


_cg.CGMainDisplayID.restype = ctypes.c_uint32
_cg.CGDisplayPixelsWide.argtypes = [ctypes.c_uint32]
_cg.CGDisplayPixelsWide.restype = ctypes.c_size_t
_cg.CGDisplayPixelsHigh.argtypes = [ctypes.c_uint32]
_cg.CGDisplayPixelsHigh.restype = ctypes.c_size_t
_cg.CGEventCreate.argtypes = [ctypes.c_void_p]
_cg.CGEventCreate.restype = ctypes.c_void_p
_cg.CGEventGetLocation.argtypes = [ctypes.c_void_p]
_cg.CGEventGetLocation.restype = _CGPoint
_cg.CGEventSourceButtonState.argtypes = [ctypes.c_int32, ctypes.c_uint32]
_cg.CGEventSourceButtonState.restype = ctypes.c_bool
_cg.CGEventSourceKeyState.argtypes = [ctypes.c_int32, ctypes.c_uint16]
_cg.CGEventSourceKeyState.restype = ctypes.c_bool
_cf.CFRelease.argtypes = [ctypes.c_void_p]

# kCGEventSourceStateCombinedSessionState = 0
_COMBINED_SESSION = 0

# macOS virtual keycodes for state checks (HID verification)
MACOS_VK = {
    "a": 0x00,
    "s": 0x01,
    "d": 0x02,
    "f": 0x03,
    "j": 0x26,
    "k": 0x28,
    "lshift": 0x38,
    "lctrl": 0x3B,
}


def get_main_display_size() -> tuple[int, int]:
    did = _cg.CGMainDisplayID()
    return int(_cg.CGDisplayPixelsWide(did)), int(_cg.CGDisplayPixelsHigh(did))


def get_cursor_pos() -> tuple[float, float]:
    ev = _cg.CGEventCreate(None)
    try:
        pt = _cg.CGEventGetLocation(ev)
        return float(pt.x), float(pt.y)
    finally:
        _cf.CFRelease(ev)


def is_mouse_button_down(button: str = "left") -> bool:
    idx = {"left": 0, "right": 1, "middle": 2}[button.lower()]
    return bool(_cg.CGEventSourceButtonState(_COMBINED_SESSION, idx))


def is_key_down(key: str) -> bool:
    vk = MACOS_VK[key.lower()]
    return bool(_cg.CGEventSourceKeyState(_COMBINED_SESSION, vk))
