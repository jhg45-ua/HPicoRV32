// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Archivo:      sw/apps/coremark/core_portme.c
// Descripción:  Port bare-metal de CoreMark (rdcycle 32b, UART, LEDs y oráculo FI)
// =============================================================================
#include <stdarg.h>
#include "coremark.h"
#include "../../common/io.h"

#ifdef SIM_FAST
#define UART_DIV       14u
#define UART_FLUSH_DLY 64u
#else
#define UART_DIV       868u
#define UART_FLUSH_DLY 3000u
#endif

/* 1. Semillas volátiles exigidas por core_util.c cuando SEED_METHOD == SEED_VOLATILE */
#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

volatile uint32_t fi_result[5];

/* 2. Temporización hardware mediante contador rdcycle de 32 bits */
static inline CORETIMETYPE barebones_clock(void) {
#ifdef SIM_FAST
    // En campaña FI evitamos leer rdcycle: un +1 ciclo de ST_SCRUB en BRAM ECC
    // alteraría total_time en cpuregs y provocaría falsos 'Latent' en regs_phys_match.
    return 0u;
#else
    CORETIMETYPE cycles;
    __asm__ volatile (
        ".option push\n\t"
        ".option arch, +zicsr\n\t"
        "rdcycle %0\n\t"
        ".option pop"
        : "=r"(cycles)
    );
    return cycles;
#endif
}

static CORETIMETYPE start_time_val, stop_time_val;

void start_time(void) {
    start_time_val = barebones_clock();
}

void stop_time(void) {
    stop_time_val = barebones_clock();
}

CORE_TICKS get_time(void) {
    // Resta sin signo en 32b: exacta incluso con 1 desbordamiento (< 42.9 s @ 100 MHz)
    return (CORE_TICKS)(stop_time_val - start_time_val);
}

secs_ret time_in_secs(CORE_TICKS ticks) {
    return ((secs_ret)ticks) / (secs_ret)EE_TICKS_PER_SEC;
}

ee_u32 default_num_contexts = 1;

/* 3. Salida formateada UART (ee_printf) */
#ifdef SIM_FAST
// En campaña FI suprimimos las trazas largas de core_main.c (que incluyen Total ticks)
// y emitimos una firma compacta y 100% determinista en portable_fini().
int ee_printf(const char *fmt, ...) {
    (void)fmt;
    return 0;
}

static void puthex16(uint16_t val) {
    for (int shift = 12; shift >= 0; shift -= 4) {
        putc("0123456789ABCDEF"[(val >> shift) & 0xFu]);
    }
}
#else
// Implementación mínima de ee_printf() para placa/rendimiento (%d, %u, %lu, %x, %04x, %s, %c)
static int uart_put_uint(uint32_t val, uint32_t base, int min_width, char pad) {
    char buf[12];
    int len = 0;
    int count = 0;

    if (val == 0u) {
        buf[len++] = '0';
    } else {
        while (val != 0u) {
            uint32_t d = val % base;
            buf[len++] = (d < 10u) ? (char)('0' + d) : (char)('a' + (d - 10u));
            val /= base;
        }
    }
    while (len < min_width) {
        putc(pad);
        min_width--;
        count++;
    }
    while (len > 0) {
        putc(buf[--len]);
        count++;
    }
    return count;
}

int ee_printf(const char *fmt, ...) {
    va_list ap;
    int count = 0;
    va_start(ap, fmt);

    while (*fmt) {
        if (*fmt != '%') {
            putc(*fmt++);
            count++;
            continue;
        }
        fmt++; // saltar '%'

        char pad = ' ';
        int width = 0;
        if (*fmt == '0') {
            pad = '0';
            fmt++;
        }
        while (*fmt >= '0' && *fmt <= '9') {
            width = width * 10 + (*fmt - '0');
            fmt++;
        }
        // En RV32 ILP32, 'long' y 'int' miden 32 bits; ignoramos el prefijo 'l'
        if (*fmt == 'l') {
            fmt++;
        }

        switch (*fmt) {
            case 'd': {
                int32_t v = va_arg(ap, int32_t);
                uint32_t u;
                if (v < 0) {
                    putc('-');
                    count++;
                    u = 0u - (uint32_t)v;
                } else {
                    u = (uint32_t)v;
                }
                count += uart_put_uint(u, 10u, width, pad);
                break;
            }
            case 'u':
                count += uart_put_uint(va_arg(ap, uint32_t), 10u, width, pad);
                break;
            case 'x':
                count += uart_put_uint(va_arg(ap, uint32_t), 16u, width, pad);
                break;
            case 's': {
                const char *s = va_arg(ap, const char *);
                if (!s) s = "(null)";
                while (*s) {
                    putc(*s++);
                    count++;
                }
                break;
            }
            case 'c':
                putc((char)va_arg(ap, int));
                count++;
                break;
            case '%':
                putc('%');
                count++;
                break;
            default:
                if (*fmt) {
                    putc(*fmt);
                    count++;
                }
                break;
        }
        if (*fmt) fmt++;
    }

    va_end(ap);
    return count;
}
#endif

/* 4. Hooks de inicio y cierre del benchmark */
void portable_init(core_portable *p, int *argc, char *argv[]) {
    (void)argc;
    (void)argv;

    // Fin de warm-up (crt0.S): fija divisor UART y abre la ventana FI
    REG_UART_CLKDIV = UART_DIV;
    REG_LEDS = 0x0001u;

    p->portable_id = 1;
}

void portable_fini(core_portable *p) {
    // Recuperamos results[0] desde &(results[0].port) sin tocar external/coremark/
    // Formato fijo: "CM E=0000 L=E714 M=1FD7 S=8E3A F=E714\r\n" (39 bytes <= 64 B)
    const core_results *res = (const core_results *)(
        (const uint8_t *)p - offsetof(core_results, port)
    );

    fi_result[0] = (uint32_t)(uint16_t)res->err;
    fi_result[1] = (uint32_t)res->crclist;
    fi_result[2] = (uint32_t)res->crcmatrix;
    fi_result[3] = (uint32_t)res->crcstate;
    fi_result[4] = (uint32_t)res->crc;
#ifdef SIM_FAST
    puts("CM E=");
    puthex16((uint16_t)res->err);
    puts(" L=");
    puthex16(res->crclist);
    puts(" M=");
    puthex16(res->crcmatrix);
    puts(" S=");
    puthex16(res->crcstate);
    puts(" F=");
    puthex16(res->crc);
    putc('\n');
#endif

    // Esperar a que el último byte termine de salir por simpleuart antes de done_flag
    delay(UART_FLUSH_DLY);
    REG_LEDS = 0x7FFFu;

    p->portable_id = 0;
}