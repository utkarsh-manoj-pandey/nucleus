// Nucleus virtual board: host side of sim/virtual_board.sv.
//
//   build/vboard/vboard +BOOT_HEX=build/fw/bootrom.word.hex [options]
//     --flash FILE@OFFSET   put FILE into the SPI flash (repeatable; offsets from 0)
//     --save-flash FILE     write the flash contents back on exit
//     --link PATH           also make PATH a symlink to the serial port
//     --button              hold button S2 (GPIO[0]): the boot ROM waits for a serial image
//     --max-cycles N        stop after N clock cycles
//     --exit-on-halt        exit with the program's exit code when it executes HALT
//
// The console UART appears as a pseudo-terminal whose name is printed on start. Send SIGUSR1
// to press the reset button.
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <termios.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#include "Vvirtual_board.h"
#include "verilated.h"

static volatile sig_atomic_t g_reset = 0, g_quit = 0;

// 8 MB SPI NOR flash (mode 0): READ, FAST READ, JEDEC ID, status, WREN, page program, erase
class Flash {
 public:
  std::vector<uint8_t> mem = std::vector<uint8_t>(8u << 20, 0xFF);
  int miso = 1;

  void eval(int cs_n, int sck, int mosi) {
    if (cs_n) {
      if (!cs_q_) finish();
      cs_q_ = 1;
      sck_q_ = sck;
      miso = 1;
      return;
    }
    if (cs_q_) {
      cs_q_ = 0;
      bits_ = 0;
      count_ = 0;
      out_ = 0xFF;
      sck_q_ = sck;
    }
    if (sck && !sck_q_) {                       // rising edge: sample MOSI
      in_ = uint8_t(in_ << 1 | mosi);
      if (++bits_ == 8) {
        bits_ = 0;
        byte(in_);
      }
    } else if (!sck && sck_q_) {                // falling edge: drive MISO
      miso = out_ >> (7 - bits_) & 1;
    }
    sck_q_ = sck;
  }

 private:
  int cs_q_ = 1, sck_q_ = 0, bits_ = 0;
  unsigned count_ = 0;
  uint8_t in_ = 0, out_ = 0xFF, cmd_ = 0;
  uint32_t addr_ = 0;
  bool wel_ = false;

  void byte(uint8_t b) {
    unsigned n = count_++;
    if (n == 0) {
      cmd_ = b;
      addr_ = 0;
      if (b == 0x06) wel_ = true;
      if (b == 0x04) wel_ = false;
      if (b == 0x05) out_ = wel_ ? 2 : 0;       // never busy
      if (b == 0x9F) out_ = 0xEF;
      return;
    }
    if (cmd_ == 0x9F) {
      out_ = n == 1 ? 0x40 : 0x17;              // 64 Mbit
      return;
    }
    if (cmd_ == 0x05) return;
    if (n <= 3) addr_ = addr_ << 8 | b;
    unsigned first = cmd_ == 0x0B ? 4 : 3;
    if (cmd_ == 0x03 || cmd_ == 0x0B) {
      if (n >= first) out_ = mem[addr_++ % mem.size()];
    } else if (cmd_ == 0x02 && n > 3 && wel_) {
      mem[addr_ % mem.size()] &= b;             // programming only clears bits
      addr_ = (addr_ & ~0xFFu) | ((addr_ + 1) & 0xFF);
    }
  }

  void finish() {
    uint32_t size = cmd_ == 0x20 ? 4096 : cmd_ == 0x52 ? 32768 : cmd_ == 0xD8 ? 65536 : 0;
    if (size && count_ == 4 && wel_) memset(&mem[(addr_ & ~(size - 1)) % mem.size()], 0xFF, size);
    if ((size && count_ == 4) || (cmd_ == 0x02 && count_ > 4)) wel_ = false;
  }
};

int main(int argc, char** argv) {
  VerilatedContext ctx;
  ctx.commandArgs(argc, argv);
  Flash flash;
  std::string link, save;
  uint64_t max_cycles = 0;
  bool exit_on_halt = false, button = false;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    bool more = i + 1 < argc;
    if (a == "--flash" && more) {
      std::string v = argv[++i];
      size_t at = v.rfind('@');
      uint32_t off = at == std::string::npos ? 0 : uint32_t(strtoul(v.c_str() + at + 1, nullptr, 0));
      std::ifstream f(v.substr(0, at), std::ios::binary);
      std::vector<char> d((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
      if (!f || off + d.size() > flash.mem.size()) {
        fprintf(stderr, "error: cannot place %s in flash\n", v.c_str());
        return 2;
      }
      memcpy(&flash.mem[off], d.data(), d.size());
    } else if (a == "--save-flash" && more) {
      save = argv[++i];
    } else if (a == "--link" && more) {
      link = argv[++i];
    } else if (a == "--max-cycles" && more) {
      max_cycles = strtoull(argv[++i], nullptr, 0);
    } else if (a == "--exit-on-halt") {
      exit_on_halt = true;
    } else if (a == "--button") {
      button = true;
    } else if (a[0] != '+') {
      fprintf(stderr, "error: unknown option %s\n", a.c_str());
      return 2;
    }
  }

  // The slave side stays open here, so output is kept until a tool connects and a tool that
  // disconnects does not hang up the line.
  int pty = posix_openpt(O_RDWR | O_NOCTTY);
  if (pty < 0 || grantpt(pty) || unlockpt(pty)) {
    perror("pty");
    return 2;
  }
  std::string name = ptsname(pty);
  int slave = open(name.c_str(), O_RDWR | O_NOCTTY);
  termios tio;
  tcgetattr(slave, &tio);
  cfmakeraw(&tio);
  tcsetattr(slave, TCSANOW, &tio);
  fcntl(pty, F_SETFL, O_NONBLOCK);
  if (!link.empty()) {
    unlink(link.c_str());
    if (symlink(name.c_str(), link.c_str())) perror("symlink");
  }
  signal(SIGUSR1, [](int) { g_reset = 1; });
  signal(SIGINT, [](int) { g_quit = 1; });
  signal(SIGTERM, [](int) { g_quit = 1; });
  printf("[vboard] serial console: %s\n", name.c_str());
  fflush(stdout);

  Vvirtual_board top{&ctx};
  const int DIV = 16;                            // clocks per UART bit (see virtual_board.sv)
  int tx_cnt = -1, rx_cnt = -1, tx_shift = 0, rx_shift = 0, exit_code = 0;
  std::deque<uint8_t> to_board;
  std::string from_board;
  top.uart_rx_i = 1;
  top.gpio_in_i = button;
  top.flash_miso_i = 1;
  uint64_t reset_until = 8, ended_at = 0;

  for (uint64_t cyc = 0; !g_quit && !ctx.gotFinish(); cyc++) {
    if (g_reset) {
      g_reset = 0;
      reset_until = cyc + 8;
    }
    top.rst_ni = cyc >= reset_until;
    top.clk_i = 0;
    top.eval();
    top.clk_i = 1;
    top.eval();
    ctx.timeInc(1);

    flash.eval(top.flash_cs_no, top.flash_sck_o, top.flash_mosi_o);
    top.flash_miso_i = flash.miso;

    // Board TX -> terminal: sample mid-bit
    if (tx_cnt < 0) {
      if (!top.uart_tx_o) tx_cnt = 0;
    } else {
      tx_cnt++;
      if (tx_cnt % DIV == DIV / 2) {
        int bit = tx_cnt / DIV;
        if (bit >= 1 && bit <= 8) tx_shift = tx_shift >> 1 | top.uart_tx_o << 7;
        if (bit == 9) {
          from_board.push_back(char(tx_shift));
          tx_cnt = -1;
        }
      }
    }
    // Terminal -> board RX: start bit, 8 data bits, stop bit
    if (rx_cnt < 0) {
      if (!to_board.empty()) {
        rx_shift = 0x200 | to_board.front() << 1;
        to_board.pop_front();
        rx_cnt = 0;
      }
    }
    if (rx_cnt >= 0) {
      top.uart_rx_i = rx_shift >> (rx_cnt / DIV) & 1;
      if (++rx_cnt == 10 * DIV) rx_cnt = -1;
    }

    if ((cyc & 0x3FF) == 0) {
      uint8_t buf[256];
      if (to_board.size() < 64) {
        ssize_t n = read(pty, buf, sizeof buf);
        if (n > 0) to_board.insert(to_board.end(), buf, buf + n);
      }
      if (!from_board.empty()) {
        ssize_t n = write(pty, from_board.data(), from_board.size());
        if (n > 0) from_board.erase(0, size_t(n));
        if (from_board.size() > 65536) from_board.clear();   // nobody is listening
      }
      // A halted program or a halted core with a quiet line: do not burn a CPU core
      if ((top.halted_o || top.dbg_halted_o) && to_board.empty() && rx_cnt < 0 && tx_cnt < 0 &&
          from_board.empty()) {
        pollfd p{pty, POLLIN, 0};
        poll(&p, 1, 1);
      }
    }
    bool ended = top.halted_o || top.sim_exit_valid_o;
    if (!ended) ended_at = cyc;
    // Leave when the console is drained, or soon after the end if nobody reads it
    if (exit_on_halt && ended && tx_cnt < 0 && (from_board.empty() || cyc - ended_at > 1u << 20)) {
      exit_code = int(top.sim_exit_valid_o ? top.sim_exit_code_o : top.exit_code_o) & 0xFF;
      break;
    }
    if (max_cycles && cyc >= max_cycles) {
      fprintf(stderr, "[vboard] stopped after %llu cycles\n", (unsigned long long)cyc);
      exit_code = 124;
      break;
    }
  }
  top.final();
  if (!save.empty()) std::ofstream(save, std::ios::binary).write((const char*)flash.mem.data(), flash.mem.size());
  if (!link.empty()) unlink(link.c_str());
  close(slave);
  return exit_code;
}
