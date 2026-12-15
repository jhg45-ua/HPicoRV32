// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Archivo:      tb/sim_jtag_rbb.cpp
// Descripción:  Puente TCP OpenOCD remote_bitbang <-> Verilator (soc DEBUG=1)
// =============================================================================

#include <arpa/inet.h>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include "Vsoc.h"
#include "verilated.h"

static volatile sig_atomic_t g_stop = 0;
static void on_sigint(int) { g_stop = 1; }

static uint16_t g_last_leds = 0xFFFF;
static uint8_t  g_last_trap = 0xFF;

static void tick_soc(Vsoc *dut, int cycles) {
    for (int i = 0; i < cycles; ++i) {
        dut->clk = 0;
        dut->eval();
        dut->clk = 1;
        dut->eval();
        if (dut->leds != g_last_leds) {
            g_last_leds = dut->leds;
            std::printf("[SIM] LEDs = 0x%04x\n", g_last_leds);
            std::fflush(stdout);
        }
        if (dut->trap != g_last_trap) {
            g_last_trap = dut->trap;
            std::printf("[SIM] trap = %u\n", g_last_trap);
            std::fflush(stdout);
        }
    }
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGINT, on_sigint);

    int port = (argc > 1) ? std::atoi(argv[1]) : 9824;

    Vsoc *dut = new Vsoc;
    dut->clk         = 0;
    dut->resetn      = 0;
    dut->ser_rx      = 1;
    dut->jtag_tck    = 0;
    dut->jtag_tms    = 1;
    dut->jtag_tdi    = 0;
    // Flanco real 1 -> 0 en jtag_trst_n + 2 pulsos TCK para inicializar src_pready_r=1
    dut->jtag_trst_n = 1;
    dut->eval();
    dut->jtag_trst_n = 0;
    dut->eval();
    for (int i = 0; i < 2; ++i) {
        dut->jtag_tck = 1; dut->eval();
        dut->jtag_tck = 0; dut->eval();
    }

    // Power-On Reset completo (63 ciclos POR + margen)
    tick_soc(dut, 10);
    dut->resetn = 1;
    tick_soc(dut, 80);
    dut->jtag_trst_n = 1;
    tick_soc(dut, 10);

    // Servidor TCP para OpenOCD remote_bitbang
    int srv = ::socket(AF_INET, SOCK_STREAM, 0);
    if (srv < 0) { std::perror("socket"); return 1; }
    int opt = 1;
    ::setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    sockaddr_in addr;
    std::memset(&addr, 0, sizeof(addr));
    addr.sin_family      = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port        = htons(static_cast<uint16_t>(port));

    if (::bind(srv, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) < 0) {
        std::perror("bind");
        return 1;
    }
    if (::listen(srv, 1) < 0) { std::perror("listen"); return 1; }

    std::printf("[RBB] HPicoRV32 Verilator escuchando en 127.0.0.1:%d ...\n", port);
    std::fflush(stdout);

    // Esperar cliente OpenOCD mientras la CPU sigue ejecutando
    ::fcntl(srv, F_SETFL, O_NONBLOCK);
    int cli = -1;
    while (!g_stop && cli < 0) {
        cli = ::accept(srv, nullptr, nullptr);
        if (cli < 0) {
            tick_soc(dut, 200);
            ::usleep(1000);
        }
    }
    if (cli < 0) { ::close(srv); delete dut; return 0; }

    ::fcntl(cli, F_SETFL, O_NONBLOCK);
    std::printf("[RBB] OpenOCD conectado.\n");
    std::fflush(stdout);

    bool quit = false;
    char buf[256];
    while (!g_stop && !quit) {
        ssize_t n = ::read(cli, buf, sizeof(buf));
        if (n > 0) {
            for (ssize_t i = 0; i < n; ++i) {
                char c = buf[i];
                if (c >= '0' && c <= '7') {
                    int v = c - '0';
                    dut->jtag_tck = (v >> 2) & 1;
                    dut->jtag_tms = (v >> 1) & 1;
                    dut->jtag_tdi = (v >> 0) & 1;
                    dut->eval();
                    tick_soc(dut, 6); // 6 ciclos clk por semi-ciclo TCK (~8.3 MHz)
                } else if (c == 'R') {
                    dut->eval();
                    char out = dut->jtag_tdo ? '1' : '0';
                    (void)::write(cli, &out, 1);
                } else if (c == 'r' || c == 's') {
                    dut->jtag_trst_n = 1;
                    tick_soc(dut, 6);
                } else if (c == 't' || c == 'u') {
                    dut->jtag_trst_n = 0;
                    tick_soc(dut, 6);
                } else if (c == 'Q') {
                    quit = true;
                    break;
                }
            }
        } else if (n == 0) {
            std::printf("[RBB] OpenOCD desconectado.\n");
            break;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            // Sin comandos JTAG pendientes: avanza la CPU en tiempo real
            tick_soc(dut, 200);
            ::usleep(100);
        } else {
            std::perror("read");
            break;
        }
    }

    ::close(cli);
    ::close(srv);
    delete dut;
    std::printf("[RBB] Simulación finalizada.\n");
    return 0;
}