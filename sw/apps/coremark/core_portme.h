// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Archivo:      sw/apps/coremark/core_portme.h
// Descripción:  Configuración y tipos bare-metal de CoreMark para RV32I
// =============================================================================
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include <stddef.h>
#include <stdint.h>

/* 1. Capacidades del entorno bare-metal (sin FPU, sin libc, sin <stdio.h>/<time.h>) */
#ifndef HAS_FLOAT
#define HAS_FLOAT 0      // RV32I no tiene FPU; evita arrastrar soft-float de libgcc
#endif
#ifndef HAS_TIME_H
#define HAS_TIME_H 0     // No existe <time.h> con -nostdlib
#endif
#ifndef USE_CLOCK
#define USE_CLOCK 0      // Medimos ciclos directamente con rdcycle en core_portme.c
#endif
#ifndef HAS_STDIO
#define HAS_STDIO 0      // Sin <stdio.h>; coremark.h no debe incluirlo
#endif
#ifndef HAS_PRINTF
#define HAS_PRINTF 0     // Usamos nuestra propia ee_printf() sobre UART en core_portme.c
#endif

/* 2. Metadatos de compilación mostrados en el informe de CoreMark */
#ifndef COMPILER_VERSION
#ifdef __GNUC__
#define COMPILER_VERSION "GCC " __VERSION__
#else
#define COMPILER_VERSION "unknown"
#endif
#endif

#ifndef COMPILER_FLAGS
#ifdef FLAGS_STR
#define COMPILER_FLAGS FLAGS_STR
#else
#define COMPILER_FLAGS "-Os -march=rv32i -mabi=ilp32"
#endif
#endif

#ifndef MEM_LOCATION
#define MEM_LOCATION "STATIC (DMEM .bss)"
#endif

/* 3. Tipos de datos exactos para RV32I (ILP32: int = puntero = 32 bits) */
typedef int16_t  ee_s16;
typedef uint16_t ee_u16;
typedef int32_t  ee_s32;
typedef uint32_t ee_f32;     // Sin uso con HAS_FLOAT=0 y MATDAT_INT=1
typedef uint8_t  ee_u8;
typedef uint32_t ee_u32;
typedef uint32_t ee_ptr_int; // Debe tener exactamente el mismo ancho que void* (4 B)
typedef size_t   ee_size_t;

#ifndef NULL
#define NULL ((void *)0)
#endif

// Alinea cualquier dirección de DMEM al siguiente múltiplo de 4 bytes (requisito de Matrix)
#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x) - 1) & ~(ee_ptr_int)3))

/* 4. Temporización hardware: contador rdcycle de 32 bits a 100 MHz
 *    En rtl/top/soc.v: ENABLE_COUNTERS=1 y ENABLE_COUNTERS64=0 -> solo 32 bits bajos */
#define CORETIMETYPE     ee_u32
typedef ee_u32           CORE_TICKS;
#define EE_TICKS_PER_SEC 100000000UL

/* 5. Semillas, reserva de memoria y modelo de ejecución */
#ifndef SEED_METHOD
#define SEED_METHOD SEED_VOLATILE // Sin argc/argv en bare-metal
#endif

#ifndef MEM_METHOD
#define MEM_METHOD MEM_STATIC     // Buffer de 2000 B estático en .bss (sin heap/malloc)
#endif

#ifndef MULTITHREAD
#define MULTITHREAD 1             // Núcleo único
#endif

#ifndef MAIN_HAS_NOARGC
#define MAIN_HAS_NOARGC 1         // crt0.S salta con `jal ra, main` sin argumentos
#endif

#ifndef MAIN_HAS_NORETURN
#define MAIN_HAS_NORETURN 0       // int main(void) devuelve 0 hacia el bucle `j 5b` de crt0.S
#endif

/* 6. Número de iteraciones:
 *    - SIM_FAST=1 (campaña FI): 1 iteración para acortar la simulación manteniendo los CRCs
 *    - SIM_FAST=0 (placa/rendimiento): 0 -> CoreMark autocalibra para correr >= 10 s */
#ifndef ITERATIONS
#ifdef SIM_FAST
#define ITERATIONS 1
#else
#define ITERATIONS 0
#endif
#endif

/* 7. Estructura e interfaz del port exigida por coremark.h / core_main.c */
extern ee_u32 default_num_contexts;

typedef struct CORE_PORTABLE_S {
    ee_u8 portable_id;
} core_portable;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) && !defined(VALIDATION_RUN)
#if (TOTAL_DATA_SIZE == 1200)
#define PROFILE_RUN 1
#elif (TOTAL_DATA_SIZE == 2000)
#define PERFORMANCE_RUN 1
#else
#define VALIDATION_RUN 1
#endif
#endif

int ee_printf(const char *fmt, ...);

#endif /* CORE_PORTME_H */