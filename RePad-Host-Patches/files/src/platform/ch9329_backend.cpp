/**
 * @file src/platform/ch9329_backend.cpp
 * @brief Cross-platform CH9329/CH9329F hardware USB HID input backend for RePad.
 */
#include "ch9329_backend.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#ifdef _WIN32
  #ifndef WIN32_LEAN_AND_MEAN
    #define WIN32_LEAN_AND_MEAN
  #endif
  #ifndef NOMINMAX
    #define NOMINMAX
  #endif
  #include <Windows.h>
#else
  #include <cerrno>
  #include <fcntl.h>
  #include <glob.h>
  #include <poll.h>
  #include <termios.h>
  #include <unistd.h>
#endif

#ifdef __APPLE__
  #include <ApplicationServices/ApplicationServices.h>
#endif

#include "src/logging.h"

using namespace std::literals;

namespace platf::ch9329 {

  namespace {

    constexpr std::uint8_t FRAME_HEAD_0 = 0x57;
    constexpr std::uint8_t FRAME_HEAD_1 = 0xAB;
    constexpr std::uint8_t DEFAULT_ADDR = 0x00;

    constexpr std::uint8_t CMD_GET_INFO = 0x01;
    constexpr std::uint8_t CMD_KB_GENERAL = 0x02;
    constexpr std::uint8_t CMD_MS_ABS = 0x04;
    constexpr std::uint8_t CMD_MS_REL = 0x05;

    constexpr int WHEEL_DELTA_VAL = 120;

    std::string get_env_str(const char *name) {
      const char *v = std::getenv(name);
      return v ? std::string {v} : std::string {};
    }

    int get_env_int(const char *name, int fallback) {
      const auto s = get_env_str(name);
      if (s.empty()) {
        return fallback;
      }
      try {
        return std::stoi(s);
      } catch (...) {
        return fallback;
      }
    }

    struct HidKey {
      std::uint8_t modifier_bit = 0;  // non-zero if modifier key
      std::uint8_t usage_id = 0;  // USB HID Page 0x07 usage ID
    };

    HidKey vk_to_hid(std::uint16_t vk, bool extended) {
      // Mask to standard 8-bit Windows VK when not a custom Sunshine extended code
      const auto k = static_cast<std::uint16_t>(vk & 0xFF);

      // Modifiers (byte 0 bitmask of CH9329 keyboard report)
      switch (k) {
        case 0x11:  // VK_CONTROL
        case 0xA2:  // VK_LCONTROL
          return {0x01, 0};
        case 0x10:  // VK_SHIFT
        case 0xA0:  // VK_LSHIFT
          return {0x02, 0};
        case 0x12:  // VK_MENU (Alt)
        case 0xA4:  // VK_LMENU
          return {0x04, 0};
        case 0x5B:  // VK_LWIN
          return {0x08, 0};
        case 0xA3:  // VK_RCONTROL
          return {0x10, 0};
        case 0xA1:  // VK_RSHIFT
          return {0x20, 0};
        case 0xA5:  // VK_RMENU
          return {0x40, 0};
        case 0x5C:  // VK_RWIN
          return {0x80, 0};
        default:
          break;
      }

      // Letters A-Z (VK 0x41..0x5A -> HID 0x04..0x1D)
      if (k >= 0x41 && k <= 0x5A) {
        return {0, static_cast<std::uint8_t>(0x04 + (k - 0x41))};
      }

      // Digits 1-9 (VK 0x31..0x39 -> HID 0x1E..0x26), 0 (VK 0x30 -> HID 0x27)
      if (k >= 0x31 && k <= 0x39) {
        return {0, static_cast<std::uint8_t>(0x1E + (k - 0x31))};
      }
      if (k == 0x30) {
        return {0, 0x27};
      }

      // Function keys F1-F12 (VK 0x70..0x7B -> HID 0x3A..0x45)
      if (k >= 0x70 && k <= 0x7B) {
        return {0, static_cast<std::uint8_t>(0x3A + (k - 0x70))};
      }

      // Numpad 1-9 (VK 0x61..0x69 -> HID 0x59..0x61), 0 (VK 0x60 -> HID 0x62)
      if (k >= 0x61 && k <= 0x69) {
        return {0, static_cast<std::uint8_t>(0x59 + (k - 0x61))};
      }
      if (k == 0x60) {
        return {0, 0x62};
      }

      switch (k) {
        case 0x0D:  // VK_RETURN
          return {0, static_cast<std::uint8_t>(extended ? 0x58 : 0x28)};
        case 0x1B:  // VK_ESCAPE
          return {0, 0x29};
        case 0x08:  // VK_BACK
          return {0, 0x2A};
        case 0x09:  // VK_TAB
          return {0, 0x2B};
        case 0x20:  // VK_SPACE
          return {0, 0x2C};
        case 0xBD:  // VK_OEM_MINUS
          return {0, 0x2D};
        case 0xBB:  // VK_OEM_PLUS
          return {0, 0x2E};
        case 0xDB:  // VK_OEM_4 ([)
          return {0, 0x2F};
        case 0xDD:  // VK_OEM_6 (])
          return {0, 0x30};
        case 0xDC:  // VK_OEM_5 (\)
          return {0, 0x31};
        case 0xBA:  // VK_OEM_1 (;)
          return {0, 0x33};
        case 0xDE:  // VK_OEM_7 (')
          return {0, 0x34};
        case 0xC0:  // VK_OEM_3 (`)
          return {0, 0x35};
        case 0xBC:  // VK_OEM_COMMA
          return {0, 0x36};
        case 0xBE:  // VK_OEM_PERIOD
          return {0, 0x37};
        case 0xBF:  // VK_OEM_2 (/)
          return {0, 0x38};
        case 0x14:  // VK_CAPITAL
          return {0, 0x39};
        case 0x2C:  // VK_SNAPSHOT (PrintScreen)
          return {0, 0x46};
        case 0x91:  // VK_SCROLL
          return {0, 0x47};
        case 0x13:  // VK_PAUSE
          return {0, 0x48};
        case 0x2D:  // VK_INSERT
          return {0, 0x49};
        case 0x24:  // VK_HOME
          return {0, 0x4A};
        case 0x21:  // VK_PRIOR (PageUp)
          return {0, 0x4B};
        case 0x2E:  // VK_DELETE
          return {0, 0x4C};
        case 0x23:  // VK_END
          return {0, 0x4D};
        case 0x22:  // VK_NEXT (PageDown)
          return {0, 0x4E};
        case 0x27:  // VK_RIGHT
          return {0, 0x4F};
        case 0x25:  // VK_LEFT
          return {0, 0x50};
        case 0x28:  // VK_DOWN
          return {0, 0x51};
        case 0x26:  // VK_UP
          return {0, 0x52};
        case 0x90:  // VK_NUMLOCK
          return {0, 0x53};
        case 0x6F:  // VK_DIVIDE
          return {0, 0x54};
        case 0x6A:  // VK_MULTIPLY
          return {0, 0x55};
        case 0x6D:  // VK_SUBTRACT
          return {0, 0x56};
        case 0x6B:  // VK_ADD
          return {0, 0x57};
        case 0x6E:  // VK_DECIMAL
          return {0, 0x63};
        case 0x5D:  // VK_APPS (Menu)
          return {0, 0x65};
        default:
          return {0, 0};
      }
    }

    class SerialPort {
    public:
      ~SerialPort() {
        close();
      }

      bool open(const std::string &port_path, int baudrate) {
        close();
#ifdef _WIN32
        std::string full_path = port_path;
        if (full_path.rfind("\\\\.\\", 0) != 0 && full_path.rfind("COM", 0) == 0) {
          full_path = "\\\\.\\" + full_path;
        }
        handle_ = CreateFileA(
          full_path.c_str(),
          GENERIC_READ | GENERIC_WRITE,
          0,
          nullptr,
          OPEN_EXISTING,
          0,
          nullptr
        );
        if (handle_ == INVALID_HANDLE_VALUE) {
          return false;
        }

        DCB dcb {};
        dcb.DCBlength = sizeof(dcb);
        if (!GetCommState(handle_, &dcb)) {
          close();
          return false;
        }
        dcb.BaudRate = static_cast<DWORD>(baudrate);
        dcb.ByteSize = 8;
        dcb.Parity = NOPARITY;
        dcb.StopBits = ONESTOPBIT;
        dcb.fDtrControl = DTR_CONTROL_ENABLE;
        dcb.fRtsControl = RTS_CONTROL_ENABLE;
        dcb.fOutX = FALSE;
        dcb.fInX = FALSE;
        dcb.fOutxCtsFlow = FALSE;
        dcb.fOutxDsrFlow = FALSE;
        if (!SetCommState(handle_, &dcb)) {
          close();
          return false;
        }

        COMMTIMEOUTS timeouts {};
        timeouts.ReadIntervalTimeout = 5;
        timeouts.ReadTotalTimeoutConstant = 15;
        timeouts.ReadTotalTimeoutMultiplier = 0;
        timeouts.WriteTotalTimeoutConstant = 50;
        timeouts.WriteTotalTimeoutMultiplier = 0;
        SetCommTimeouts(handle_, &timeouts);
        PurgeComm(handle_, PURGE_RXCLEAR | PURGE_TXCLEAR);
        return true;
#else
        speed_t speed = B115200;
        switch (baudrate) {
          case 4800:
            speed = B4800;
            break;
          case 9600:
            speed = B9600;
            break;
          case 19200:
            speed = B19200;
            break;
          case 38400:
            speed = B38400;
            break;
          case 57600:
            speed = B57600;
            break;
          case 115200:
            speed = B115200;
            break;
          case 230400:
            speed = B230400;
            break;
          default:
            BOOST_LOG(warning) << "[RePad CH9329] Unsupported POSIX baudrate "sv << baudrate << ", falling back to 115200"sv;
            speed = B115200;
            break;
        }

        fd_ = ::open(port_path.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
        if (fd_ < 0) {
          return false;
        }

        termios attrs {};
        if (tcgetattr(fd_, &attrs) != 0) {
          close();
          return false;
        }

        attrs.c_iflag = 0;
        attrs.c_oflag = 0;
        attrs.c_cflag = CS8 | CREAD | CLOCAL;
        attrs.c_lflag = 0;
        attrs.c_cc[VMIN] = 0;
        attrs.c_cc[VTIME] = 0;
        cfsetispeed(&attrs, speed);
        cfsetospeed(&attrs, speed);

        if (tcsetattr(fd_, TCSANOW, &attrs) != 0) {
          close();
          return false;
        }
        tcflush(fd_, TCIOFLUSH);
        return true;
#endif
      }

      void close() {
#ifdef _WIN32
        if (handle_ != INVALID_HANDLE_VALUE) {
          CloseHandle(handle_);
          handle_ = INVALID_HANDLE_VALUE;
        }
#else
        if (fd_ >= 0) {
          ::close(fd_);
          fd_ = -1;
        }
#endif
      }

      bool is_open() const {
#ifdef _WIN32
        return handle_ != INVALID_HANDLE_VALUE;
#else
        return fd_ >= 0;
#endif
      }

      void flush_input() {
#ifdef _WIN32
        if (handle_ != INVALID_HANDLE_VALUE) {
          PurgeComm(handle_, PURGE_RXCLEAR);
        }
#else
        if (fd_ >= 0) {
          tcflush(fd_, TCIFLUSH);
        }
#endif
      }

      bool write_all(const std::uint8_t *data, std::size_t len) {
        if (!is_open()) {
          return false;
        }
#ifdef _WIN32
        DWORD written = 0;
        return WriteFile(handle_, data, static_cast<DWORD>(len), &written, nullptr) && written == len;
#else
        std::size_t sent = 0;
        while (sent < len) {
          const ssize_t n = ::write(fd_, data + sent, len - sent);
          if (n > 0) {
            sent += static_cast<std::size_t>(n);
          } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
            pollfd pfd {fd_, POLLOUT, 0};
            if (::poll(&pfd, 1, 20) <= 0) {
              return false;
            }
          } else {
            return false;
          }
        }
        return true;
#endif
      }

      std::size_t read_bytes(std::uint8_t *buf, std::size_t expect_min, std::size_t max_len, int timeout_ms) {
        if (!is_open()) {
          return 0;
        }
#ifdef _WIN32
        std::size_t got = 0;
        const DWORD deadline = GetTickCount() + static_cast<DWORD>(timeout_ms);
        while (got < expect_min && got < max_len) {
          DWORD n = 0;
          if (ReadFile(handle_, buf + got, static_cast<DWORD>(max_len - got), &n, nullptr) && n > 0) {
            got += n;
          }
          if (GetTickCount() >= deadline) {
            break;
          }
        }
        return got;
#else
        std::size_t got = 0;
        int remaining_ms = timeout_ms;
        while (got < expect_min && got < max_len && remaining_ms > 0) {
          pollfd pfd {fd_, POLLIN, 0};
          const int rc = ::poll(&pfd, 1, remaining_ms);
          if (rc <= 0) {
            break;
          }
          const ssize_t n = ::read(fd_, buf + got, max_len - got);
          if (n > 0) {
            got += static_cast<std::size_t>(n);
          } else if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            break;
          }
          remaining_ms -= 2;
        }
        return got;
#endif
      }

    private:
#ifdef _WIN32
      HANDLE handle_ = INVALID_HANDLE_VALUE;
#else
      int fd_ = -1;
#endif
    };

    std::vector<std::string> discover_candidate_ports() {
      std::vector<std::string> ports;
#ifdef _WIN32
      HKEY hkey = nullptr;
      if (RegOpenKeyExA(HKEY_LOCAL_MACHINE, "HARDWARE\\DEVICEMAP\\SERIALCOMM", 0, KEY_READ, &hkey) == ERROR_SUCCESS) {
        DWORD idx = 0;
        char val_name[256] {};
        BYTE data[256] {};
        for (;;) {
          DWORD val_name_len = sizeof(val_name);
          DWORD data_len = sizeof(data) - 1;
          DWORD type = 0;
          const LONG rc = RegEnumValueA(hkey, idx++, val_name, &val_name_len, nullptr, &type, data, &data_len);
          if (rc != ERROR_SUCCESS) {
            break;
          }
          if (type == REG_SZ && data_len > 0) {
            data[data_len] = '\0';
            ports.emplace_back(reinterpret_cast<const char *>(data));
          }
        }
        RegCloseKey(hkey);
      }
      if (ports.empty()) {
        for (int i = 1; i <= 32; ++i) {
          ports.emplace_back("COM" + std::to_string(i));
        }
      }
#else
      const std::array<const char *, 5> patterns {
        "/dev/cu.usbmodem*",
        "/dev/cu.wchusbserial*",
        "/dev/cu.usbserial*",
        "/dev/ttyACM*",
        "/dev/ttyUSB*",
      };
      for (const char *pat : patterns) {
        glob_t g {};
        if (glob(pat, 0, nullptr, &g) == 0) {
          for (std::size_t i = 0; i < g.gl_pathc; ++i) {
            ports.emplace_back(g.gl_pathv[i]);
          }
          globfree(&g);
        }
      }
#endif
      return ports;
    }

    class Ch9329Backend {
    public:
      Ch9329Backend() {
        const auto configured_port = get_env_str("REPAD_CH9329_PORT");
        if (configured_port.empty()) {
          return;
        }

        const int baud = get_env_int("REPAD_CH9329_BAUD", 115200);
        wait_ack_ = get_env_int("REPAD_CH9329_WAIT_ACK", 1) != 0;

        if (configured_port == "auto") {
          for (const auto &candidate : discover_candidate_ports()) {
            if (try_connect(candidate, baud)) {
              return;
            }
          }
          BOOST_LOG(error) << "[RePad CH9329] REPAD_CH9329_PORT=auto but no CH9329 responded at "sv << baud << " bps"sv;
        } else {
          if (!try_connect(configured_port, baud)) {
            BOOST_LOG(error) << "[RePad CH9329] Failed to open/probe CH9329 on "sv << configured_port << " @ "sv << baud << " bps"sv;
          }
        }
      }

      ~Ch9329Backend() {
        shutdown();
      }

      bool active() const {
        return active_;
      }

      void shutdown() {
        std::lock_guard lock {mutex_};
        if (active_) {
          release_all_locked();
          serial_.close();
          active_ = false;
          BOOST_LOG(info) << "[RePad CH9329] Closed serial port and released all HID state"sv;
        }
      }

      void release_all() {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }
        release_all_locked();
      }

      void move_mouse(int delta_x, int delta_y) {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }
        last_was_abs_ = false;
        send_rel_locked(delta_x, delta_y, 0);
      }

      void abs_mouse(const touch_port_t &touch_port, float x, float y) {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }

        const float origin_x = static_cast<float>(touch_port.logical_width > 0 ? touch_port.offset_x : touch_port.env_offset_x);
        const float origin_y = static_cast<float>(touch_port.logical_height > 0 ? touch_port.offset_y : touch_port.env_offset_y);
        const float width = static_cast<float>(touch_port.logical_width > 0 ? touch_port.logical_width : touch_port.width);
        const float height = static_cast<float>(touch_port.logical_height > 0 ? touch_port.logical_height : touch_port.height);

        if (width <= 1.0f || height <= 1.0f) {
          return;
        }

        const float nx = std::clamp((x - origin_x) / width, 0.0f, 1.0f);
        const float ny = std::clamp((y - origin_y) / height, 0.0f, 1.0f);
        last_abs_x_ = static_cast<std::uint16_t>(std::clamp<long>(std::lround(nx * 4096.0f), 0L, 4095L));
        last_abs_y_ = static_cast<std::uint16_t>(std::clamp<long>(std::lround(ny * 4096.0f), 0L, 4095L));
        has_abs_pos_ = true;
        last_was_abs_ = true;

#ifdef __APPLE__
        const float target_x = std::clamp(x, origin_x, origin_x + width - 1.0f);
        const float target_y = std::clamp(y, origin_y, origin_y + height - 1.0f);
        // macOS WindowServer window-dragging stalls with USB HID Absolute Mouse (Report ID 2)
        // motion updates, while CH9329's Report ID 1 (CMD_MS_REL) has its buttons outside the
        // Physical Pointer collection so AppleUserHIDEventDriver ignores Report ID 1 clicks.
        // Therefore on macOS:
        // - Report ID 2 (CMD_MS_ABS) handles positioning when idle AND all button down/up events.
        // - While a button is held, active drags drive smooth relative motion via Report ID 1
        //   (CMD_MS_REL) closed-loop against the live CoreGraphics cursor position.
        if (mouse_buttons_ != 0) {
          float cur_x = last_screen_x_;
          float cur_y = last_screen_y_;
          read_macos_cursor_pos(cur_x, cur_y);

          const float err_x = target_x - cur_x;
          const float err_y = target_y - cur_y;
          const float dist = std::hypot(err_x, err_y);
          last_screen_x_ = target_x;
          last_screen_y_ = target_y;

          if (dist < 0.75f) {
            return;
          }

          // Sub-linear damping compensates for macOS mouse acceleration to prevent overshoot.
          const float step_dist = (dist <= 6.0f)
            ? (dist * 0.85f)
            : std::min(36.0f, 5.5f + std::sqrt(dist - 6.0f) * 3.0f);
          const float ratio = step_dist / dist;
          int dx = static_cast<int>(std::lround(err_x * ratio));
          int dy = static_cast<int>(std::lround(err_y * ratio));
          if (dx == 0 && std::fabs(err_x) >= 1.0f) {
            dx = err_x > 0.0f ? 1 : -1;
          }
          if (dy == 0 && std::fabs(err_y) >= 1.0f) {
            dy = err_y > 0.0f ? 1 : -1;
          }
          if (dx != 0 || dy != 0) {
            dragged_rel_ = true;
            send_rel_locked(dx, dy, 0);
          }
          return;
        }

        last_screen_x_ = target_x;
        last_screen_y_ = target_y;
        send_abs_locked(last_abs_x_, last_abs_y_, 0, 0x00);
#else
        send_abs_locked(last_abs_x_, last_abs_y_, 0, mouse_buttons_);
#endif
      }

      void button_mouse(int button, bool release) {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }

        std::uint8_t mask = 0;
        switch (button) {
          case BUTTON_LEFT:
            mask = 0x01;
            break;
          case BUTTON_RIGHT:
            mask = 0x02;
            break;
          case BUTTON_MIDDLE:
            mask = 0x04;
            break;
          default:
            return;
        }

        if (release) {
          mouse_buttons_ &= static_cast<std::uint8_t>(~mask);
        } else {
          mouse_buttons_ |= mask;
        }

#ifdef __APPLE__
        // Emit button state via Report ID 2 (CMD_MS_ABS), whose button usages live inside the
        // Physical Pointer collection and are reliably delivered by AppleUserHIDEventDriver.
        // Sync abs coordinates from live cursor when coming from trackpad or relative drag so
        // the cursor never jumps on press or release.
        if (!has_abs_pos_ || !last_was_abs_ || dragged_rel_) {
          sync_abs_from_macos_cursor_locked();
        }
        send_abs_locked(last_abs_x_, last_abs_y_, 0, mouse_buttons_);
        if (release && mouse_buttons_ == 0) {
          dragged_rel_ = false;
          send_rel_locked(0, 0, 0);
        }
#else
        // Keep button state on the same HID report (Report ID 2 for abs, Report ID 1 for rel)
        // to avoid split-report latching on Windows/Linux HID drivers.
        if (last_was_abs_ && has_abs_pos_) {
          send_abs_locked(last_abs_x_, last_abs_y_, 0, mouse_buttons_);
        } else {
          send_rel_locked(0, 0, 0);
        }
#endif
      }

      void scroll(int high_res_distance) {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }

        scroll_accum_ += high_res_distance;
        const int notches = scroll_accum_ / WHEEL_DELTA_VAL;
        if (notches == 0) {
          return;
        }
        scroll_accum_ %= WHEEL_DELTA_VAL;
        send_rel_locked(0, 0, std::clamp(notches, -127, 127));
      }

      void keyboard_update(std::uint16_t modcode, bool release, std::uint8_t /*flags*/, bool extended) {
        std::lock_guard lock {mutex_};
        if (!active_) {
          return;
        }

        const auto mapped = vk_to_hid(modcode, extended);
        if (mapped.modifier_bit == 0 && mapped.usage_id == 0) {
          BOOST_LOG(debug) << "[RePad CH9329] Unmapped VK code: 0x"sv << std::hex << modcode << std::dec;
          return;
        }

        bool changed = false;
        if (mapped.modifier_bit != 0) {
          const auto next = release
            ? static_cast<std::uint8_t>(modifiers_ & ~mapped.modifier_bit)
            : static_cast<std::uint8_t>(modifiers_ | mapped.modifier_bit);
          if (next != modifiers_) {
            modifiers_ = next;
            changed = true;
          }
        } else {
          auto it = std::find(keys_.begin(), keys_.end(), mapped.usage_id);
          if (release) {
            if (it != keys_.end()) {
              keys_.erase(it);
              changed = true;
            }
          } else {
            if (it == keys_.end() && keys_.size() < 6) {
              keys_.push_back(mapped.usage_id);
              changed = true;
            }
          }
        }

        if (changed) {
          flush_keyboard_locked();
        }
      }

    private:
      bool try_connect(const std::string &port_path, int baudrate) {
        if (!serial_.open(port_path, baudrate)) {
          return false;
        }

        // Probe with CMD_GET_INFO (0x01)
        const std::array<std::uint8_t, 6> probe {FRAME_HEAD_0, FRAME_HEAD_1, DEFAULT_ADDR, CMD_GET_INFO, 0x00, 0x03};
        serial_.flush_input();
        if (!serial_.write_all(probe.data(), probe.size())) {
          serial_.close();
          return false;
        }

        std::array<std::uint8_t, 32> resp {};
        const auto n = serial_.read_bytes(resp.data(), 14, resp.size(), 150);
        if (n < 14 || resp[0] != FRAME_HEAD_0 || resp[1] != FRAME_HEAD_1 || resp[3] != 0x81) {
          serial_.close();
          return false;
        }

        std::uint32_t sum = 0;
        for (std::size_t i = 0; i < 13; ++i) {
          sum += resp[i];
        }
        if ((sum & 0xFF) != resp[13]) {
          serial_.close();
          return false;
        }

        port_name_ = port_path;
        baudrate_ = baudrate;
        active_ = true;
        release_all_locked();

        BOOST_LOG(info)
          << "[RePad CH9329] Active on "sv << port_name_
          << " @ "sv << baudrate_ << " bps (ver=0x"sv << std::hex << static_cast<int>(resp[5]) << std::dec
          << ", usb_connected="sv << (resp[6] == 1 ? "true"sv : "false"sv)
          << ", wait_ack="sv << (wait_ack_ ? "true"sv : "false"sv) << ")"sv;
        return true;
      }

      void send_frame_locked(std::uint8_t cmd, const std::uint8_t *payload, std::size_t len) {
        std::array<std::uint8_t, 32> frame {};
        if (len + 6 > frame.size()) {
          return;
        }
        frame[0] = FRAME_HEAD_0;
        frame[1] = FRAME_HEAD_1;
        frame[2] = DEFAULT_ADDR;
        frame[3] = cmd;
        frame[4] = static_cast<std::uint8_t>(len);
        if (len > 0) {
          std::memcpy(frame.data() + 5, payload, len);
        }
        std::uint32_t sum = 0;
        for (std::size_t i = 0; i < len + 5; ++i) {
          sum += frame[i];
        }
        frame[len + 5] = static_cast<std::uint8_t>(sum & 0xFF);

        if (wait_ack_) {
          serial_.flush_input();
        }
        if (!serial_.write_all(frame.data(), len + 6)) {
          BOOST_LOG(warning) << "[RePad CH9329] Serial write failed on "sv << port_name_;
          return;
        }
        if (wait_ack_) {
          std::array<std::uint8_t, 16> ack {};
          serial_.read_bytes(ack.data(), 7, ack.size(), 15);
        }
      }

      void flush_keyboard_locked() {
        std::array<std::uint8_t, 8> payload {};
        payload[0] = modifiers_;
        payload[1] = 0x00;
        for (std::size_t i = 0; i < keys_.size() && i < 6; ++i) {
          payload[2 + i] = keys_[i];
        }
        send_frame_locked(CMD_KB_GENERAL, payload.data(), payload.size());
      }

      void send_rel_locked(int dx, int dy, int wheel) {
        int rem_x = dx;
        int rem_y = dy;
        int rem_w = std::clamp(wheel, -127, 127);
        bool first = true;
        while (first || rem_x != 0 || rem_y != 0) {
          first = false;
          const int step_x = std::clamp(rem_x, -127, 127);
          const int step_y = std::clamp(rem_y, -127, 127);
          const int step_w = rem_w;
          rem_x -= step_x;
          rem_y -= step_y;
          rem_w = 0;

          std::array<std::uint8_t, 5> payload {
            0x01,
            static_cast<std::uint8_t>(mouse_buttons_ & 0x07),
            static_cast<std::uint8_t>(static_cast<std::int8_t>(step_x)),
            static_cast<std::uint8_t>(static_cast<std::int8_t>(step_y)),
            static_cast<std::uint8_t>(static_cast<std::int8_t>(step_w)),
          };
          send_frame_locked(CMD_MS_REL, payload.data(), payload.size());
        }
      }

#ifdef __APPLE__
      static bool read_macos_cursor_pos(float &out_x, float &out_y) {
        CGEventRef ev = CGEventCreate(nullptr);
        if (!ev) {
          return false;
        }
        const CGPoint loc = CGEventGetLocation(ev);
        CFRelease(ev);
        out_x = static_cast<float>(loc.x);
        out_y = static_cast<float>(loc.y);
        return true;
      }

      void sync_abs_from_macos_cursor_locked() {
        float cur_x = 0.0f;
        float cur_y = 0.0f;
        if (!read_macos_cursor_pos(cur_x, cur_y)) {
          return;
        }
        const CGRect bounds = CGDisplayBounds(CGMainDisplayID());
        if (bounds.size.width <= 1.0 || bounds.size.height <= 1.0) {
          return;
        }
        const float nx = std::clamp(static_cast<float>((cur_x - bounds.origin.x) / bounds.size.width), 0.0f, 1.0f);
        const float ny = std::clamp(static_cast<float>((cur_y - bounds.origin.y) / bounds.size.height), 0.0f, 1.0f);
        last_abs_x_ = static_cast<std::uint16_t>(std::clamp<long>(std::lround(nx * 4096.0f), 0L, 4095L));
        last_abs_y_ = static_cast<std::uint16_t>(std::clamp<long>(std::lround(ny * 4096.0f), 0L, 4095L));
        last_screen_x_ = cur_x;
        last_screen_y_ = cur_y;
        has_abs_pos_ = true;
      }
#endif

      void send_abs_locked(std::uint16_t raw_x, std::uint16_t raw_y, int wheel, std::uint8_t buttons) {
        std::array<std::uint8_t, 7> payload {
          0x02,
          static_cast<std::uint8_t>(buttons & 0x07),
          static_cast<std::uint8_t>(raw_x & 0xFF),
          static_cast<std::uint8_t>((raw_x >> 8) & 0xFF),
          static_cast<std::uint8_t>(raw_y & 0xFF),
          static_cast<std::uint8_t>((raw_y >> 8) & 0xFF),
          static_cast<std::uint8_t>(static_cast<std::int8_t>(std::clamp(wheel, -127, 127))),
        };
        send_frame_locked(CMD_MS_ABS, payload.data(), payload.size());
      }

      void release_all_locked() {
        modifiers_ = 0;
        keys_.clear();
        mouse_buttons_ = 0;
        scroll_accum_ = 0;
        flush_keyboard_locked();
        send_rel_locked(0, 0, 0);
        if (has_abs_pos_) {
          send_abs_locked(last_abs_x_, last_abs_y_, 0, 0x00);
        }
      }

      std::mutex mutex_;
      SerialPort serial_;
      std::string port_name_;
      int baudrate_ = 115200;
      bool wait_ack_ = true;
      bool active_ = false;

      std::uint8_t modifiers_ = 0;
      std::vector<std::uint8_t> keys_;
      std::uint8_t mouse_buttons_ = 0;
      int scroll_accum_ = 0;
      std::uint16_t last_abs_x_ = 0;
      std::uint16_t last_abs_y_ = 0;
      bool has_abs_pos_ = false;
      bool last_was_abs_ = false;
#ifdef __APPLE__
      float last_screen_x_ = 0.0f;
      float last_screen_y_ = 0.0f;
      bool dragged_rel_ = false;
#endif
    };

    Ch9329Backend &instance() {
      static Ch9329Backend backend;
      return backend;
    }

  }  // namespace

  bool is_active() {
    return instance().active();
  }

  void shutdown() {
    instance().shutdown();
  }

  void release_all() {
    instance().release_all();
  }

  void move_mouse(int delta_x, int delta_y) {
    instance().move_mouse(delta_x, delta_y);
  }

  void abs_mouse(const touch_port_t &touch_port, float x, float y) {
    instance().abs_mouse(touch_port, x, y);
  }

  void button_mouse(int button, bool release) {
    instance().button_mouse(button, release);
  }

  void scroll(int high_res_distance) {
    instance().scroll(high_res_distance);
  }

  void keyboard_update(std::uint16_t modcode, bool release, std::uint8_t flags, bool extended) {
    instance().keyboard_update(modcode, release, flags, extended);
  }

}  // namespace platf::ch9329
