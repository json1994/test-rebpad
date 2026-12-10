/**
 * @file src/platform/ch9329_backend.h
 * @brief Cross-platform CH9329/CH9329F hardware USB HID input backend for RePad.
 */
#pragma once

#include <cstdint>
#include <string>

#include "src/platform/common.h"

namespace platf::ch9329 {

  /**
   * @brief Initialize the CH9329 backend if REPAD_CH9329_PORT is configured.
   *
   * Environment variables:
   * - REPAD_CH9329_PORT: serial device path (e.g. /dev/cu.usbmodem... or COM3), or "auto"
   * - REPAD_CH9329_BAUD: baud rate (default: 115200)
   * - REPAD_CH9329_WAIT_ACK: "1" (default) to wait for 7-byte hardware ACK, "0" for fire-and-forget
   */
  bool is_active();

  /**
   * @brief Shut down and release all held keys/buttons on the CH9329 hardware.
   */
  void shutdown();

  /**
   * @brief Release all held keyboard keys and mouse buttons without closing the serial port.
   */
  void release_all();

  void move_mouse(int delta_x, int delta_y);
  void abs_mouse(const touch_port_t &touch_port, float x, float y);
  void button_mouse(int button, bool release);
  void scroll(int high_res_distance);
  void keyboard_update(std::uint16_t modcode, bool release, std::uint8_t flags, bool extended);

}  // namespace platf::ch9329
