# Bitácora Técnica — HPicoRV32

Registro cronológico de hitos, verificaciones en simulación y métricas reales de implementación (*post-route* en **Vivado** y **openXC7**) en **Digilent Nexys A7-100T** (`xc7a100tcsg324-1`) para comparar la evolución de recursos y frecuencia frente al diseño base.

---

## [2026-10-30] — Inicio del proyecto: SoC base con PicoRV32 y firmware bare-metal

### Objetivo
Levantar un *System-on-Chip* funcional mínimo en la placa **Digilent Nexys A7-100T** (100 MHz) alrededor del núcleo **PicoRV32** (RV32I, bus nativo sin AXI), sin técnicas de endurecimiento frente a radiación, junto con un flujo de firmware bare-metal propio.

### Trabajo realizado (fase inicial en `picorv32-soc`)
- Integración inicial de `picorv32` conectado a memoria BRAM unificada de 16 KB (4096 palabras de 32 bits), periférico UART (`simpleuart` a 115200 baudios, divisor `868`) y registro de 15 LEDs + indicador `trap` en LED15.
- Desarrollo del firmware básico en C/ensamblador RISC-V (`rv32i` / `ilp32`):
  - **Bootloader UART** en `0x0000_0000`: autocomprobación de LEDs y RAM, mensaje `READY` y recepción de binarios hacia `0x0000_0800`.
  - **Aplicación contador**: parpadeo en `leds[14:0]` y envío periódico de latido por puerto serie.
- Primeras pruebas exploratorias de TMR y ECC sobre la base de trabajo antes de planificar una reorganización limpia por ramas.

---

## [2026-11-13] — Hito 0: Transición a `shrv32` y línea base verificada (`feat/baseline-soc`)

### Cambios de arquitectura y organización
- Reestructuración limpia en `shrv32` con submódulos de solo lectura (`external/picorv32`, `external/harv`), separación modular en `rtl/` (`core/`, `mem/`, `periph/`, `top/`), `sw/` unificado y scripts duales para Vivado batch/GUI (`create_project.tcl`, `build.tcl`).
- Extracción de la memoria a [`bram_sp.v`](../rtl/mem/bram_sp.v) (lectura/escritura síncrona con máscara por bytes `wstrb`) y módulo raíz [`soc.v`](../rtl/top/soc.v) (latencia de lectura de 1 ciclo en BRAM mediante mux combinacional sobre `ram_rdata`).
- Adaptación del firmware en `sw/` (`bootloader.elf`: `564` B; `counter.elf`: `600` B) con recompilación automática ante cambios de `FW` o `SIM_FAST`.

### Verificación en simulación y linting
- **Verilator (`make lint`):** superado sin errores (`0` avisos bloqueantes sobre `soc`).
- **Icarus Verilog (`iverilog -g2001` + `vvp` con `tb_soc.v`):** arranque tras *Power-On Reset* (63 ciclos), banner UART completo, contador en LEDs (`0x0001`..`0x0040` con `[SHRV32 Latido] Contador = 0..3` usando `SIM_FAST=1`, y `Contador = 0` con `SIM_FAST=0`) y salida limpia sin `trap`.

### Métricas de implementación en Vivado (`impl_1` — *Post-Route*)
- **Herramienta y dispositivo:** Vivado `v2025.2` (lin64) · `xc7a100tcsg324-1` (`-1`) · Reloj objetivo `sys_clk_pin` = `100.000 MHz` (`10.000 ns`).

| Recurso / Métrica | Usado | Disponible | Utilización | Notas |
| --- | ---: | ---: | ---: | --- |
| **Slice LUTs** | 1114 | 63400 | 1.76 % | 1070 lógica + 44 LUTRAM (`cpuregs`) |
| **Slice Registers (FF)** | 703 | 126800 | 0.55 % | 680 `FDRE` + 23 `FDSE`, 0 latches |
| **Block RAM Tile (`RAMB36E1`)** | 4 | 135 | 2.96 % | 16 KB (`bram_sp`) inferidos como BRAM |
| **DSPs** | 0 | 240 | 0.00 % | RV32I base sin multiplicador hardware |
| **Bonded IOB** | 20 | 210 | 9.52 % | `clk`, `resetn`, `trap`, `leds[14:0]`, UART |
| **BUFGCTRL** | 1 | 32 | 3.13 % | Reloj principal `clk` |

| Parámetro de Timing (`sys_clk_pin` @ 100 MHz) | Valor | Endpoints con fallo | Notas |
| --- | ---: | ---: | --- |
| **WNS (Setup)** | +3.531 ns | 0 / 2267 | $F_{\max}$ estimada $\approx 154.6\text{ MHz}$ |
| **WHS (Hold)** | +0.104 ns | 0 / 2267 | Cumple holgura mínima |
| **WPWS (Pulse Width)** | +3.750 ns | 0 / 796 | Cumple ancho de pulso |

### Observaciones técnicas
- **Camino crítico:** `ram/mem_reg_3/CLKARDCLK` (`RAMB36E1`) $\rightarrow$ 3 niveles de LUT $\rightarrow$ `cpu/reg_out_reg[10]/D` (`6.373 ns` de retardo de datos).
- **Aviso `SYNTH-6` (x4):** Vivado indica que el registro de salida de las `RAMB36E1` no usa una etapa adicional interna (`DOA_REG`), al estar multiplexado directamente hacia la CPU. Con `+3.531 ns` de margen a 100 MHz no supone problema en la línea base, pero conviene tenerlo en cuenta cuando se añada lógica combinacional de decodificación **ECC** en la ruta de lectura.
- **Aviso `TIMING-18` (x19):** Esperable en esta etapa al tratarse de E/S lentas o asíncronas (`resetn`, `leds`, `trap`, `ser_tx`, `ser_rx`) sin restricciones `set_input_delay`/`set_output_delay` en el `.xdc`.
- **Modo proyecto Vivado:** `$readmemh` en `synth_1`/`sim_1` requiere referenciar `"firmware.hex"` por nombre base y marcar el fichero como `Memory Initialization Files` en `create_project.tcl`.

---

## [2026-11-14] — Análisis del core de referencia HARV ([`harv_notes.md`](harv_notes.md))

### Objetivo
Estudiar las técnicas de tolerancia a fallos del submódulo [`external/harv`](../external/harv) (TMR y codificación Hamming SEC-DED) para definir qué patrones adoptar y qué errores evitar antes de iniciar la fase de endurecimiento RTL de SHRV32.

### Trabajo realizado
- Revisión completa del esquema TMR (`control_tmr.vhd`, `alu_tmr.vhd`) y de protección Hamming (`hamming_pkg.vhd`, `hamming_encoder.vhd`, `hamming_decoder.vhd`, `hamming_register.vhd`, `regfile.vhd`, `instr_fetch.vhd`) documentada en [`harv_notes.md`](harv_notes.md).
- Criterios aprovechables para SHRV32:
  - Atributos de síntesis portables entre Vivado (`DONT_TOUCH`) y Synplify/PolarFire (`syn_radhardlevel`, `syn_keep`, `syn_noprune`, `syn_safe_case`).
  - Capa de diagnóstico y telemetría mediante contadores `SBU`/`DBU` y discrepancias TMR habilitados solo en transacciones válidas.
- Carencias y *bugs* de HARV a evitar en SHRV32:
  - TMR "macro" sin *self-healing* en `control_tmr` (el estado votado nunca realimenta `proc_status_r`) y triplicación combinacional costosa en `alu_tmr`.
  - Hamming sin *auto-scrubbing*, banco de registros en flip-flops + `MUXF7` (sin inferir LUTRAM), matriz no balanceada frente a Hsiao (39,32), *bug* de paridad global en `get_parity_data_result` para reset no nulo y registro de configuración `harden_conf_r` sin reset ni protección (SPOF).

### Decisiones de diseño para siguientes hitos
- Mantener la ejecución multiciclo de `picorv32` aplicando TMR selectivo con realimentación (*self-healing*) sobre registros críticos (`reg_pc`, estados de control).
- Implementar ECC mediante código **Hsiao SEC-DED (39,32)** balanceado con *auto-scrubbing* en el banco de registros (preservando LUTRAM) y controlador *Read-Modify-Write* en [`bram_sp.v`](../rtl/mem/bram_sp.v).

---

## [2026-11-15] — Hito 1: TMR selectivo con *self-healing* y telemetría CSR (`feature/tmr`)

### Objetivo
Implementar Triple Redundancia Modular (TMR) de grano fino con corrección síncrona en 1 ciclo (*self-healing*) sobre el camino de PC y registros críticos de control de `picorv32`, exponiendo contadores de fallos en CSRs de solo lectura y validando mediante inyección de SEUs por máscaras XOR e implementación en Vivado.

### Cambios realizados
- **Votador combinacional reutilizable ([`tmr_voter.v`](../rtl/core/tmr_voter.v)):** votador 2-de-3 parametrizado por ancho (`WIDTH`) con detección simétrica de discrepancia (`err`) y atributos de preservación (`keep`, `syn_keep`) frente a optimizaciones de síntesis.
- **Protección de dominio PC y control en [`picorv32.v`](../rtl/core/picorv32.v) (controlado por `ENABLE_TMR`, activo en [`soc.v`](../rtl/top/soc.v)):**
  - Triplicación con `dont_touch` / `syn_preserve` sobre `reg_pc`, `reg_next_pc` (32 bits), `cpu_state` (8 bits), `mem_state` (2 bits) y `latched_rd` (`regindex_bits` bits), además de reset explícito de `decoded_rd` y `latched_rd` para evitar propagación de `X` al votador.
  - Patrón *self-healing* sin condiciones de carrera dentro del mismo `always @(posedge clk)`: inicialización por defecto `next_<reg> = <voted>` al comienzo del ciclo y escritura simultánea en `_r0/_r1/_r2 <= next_<reg>` al final.
- **Telemetría CSR y soporte en firmware:**
  - Nuevos CSRs custom User R/O (`0xCC0` $\rightarrow$ `count_tmr_pc`, `0xCC1` $\rightarrow$ `count_tmr_ctrl`) en [`picorv32.v`](../rtl/core/picorv32.v) muestreados síncronamente en el flanco previo a la reparación por *self-healing*.
  - Lectura mediante `.option push / .option arch, +zicsr / csrr / .option pop` + `puthex()` en [`io.h`](../sw/common/io.h) (conservando `-march=rv32i` estricto en el resto del firmware) e impresión en el latido UART de [`main.c`](../sw/apps/counter/main.c) (`counter.elf`: `728` B; `bootloader.elf`: `564` B).

### Verificación en simulación y linting
- **Test unitario ([`tb_tmr_voter.v`](../tb/tb_tmr_voter.v)):** 5/5 pruebas superadas (`make sim TB=tb/tb_tmr_voter.v`) incluyendo fallo de 1 bit, multi-bit en una réplica, bits disjuntos en múltiples réplicas y límite 2-de-3 en el mismo bit.
- **Test SoC con inyección SEU ([`tb_soc.v`](../tb/tb_soc.v)):** `make sim SIM_FAST=1` superado sin `trap` hasta `50 ms` (`LEDs = 0x0060`):
  - Buffer de línea UART para evitar solapamientos con el monitor de LEDs.
  - Campaña de 7 inyecciones XOR (`inject_pc_seu` x3 sobre `reg_pc_r0`, `reg_pc_r1` multi-bit y `reg_next_pc_r1`; `inject_ctrl_seu` x4 sobre `cpu_state_r0`, `cpu_state_r2`, `mem_state_r1` y `latched_rd_r0`), verificando enmascaramiento inmediato, *self-healing* en `10 ns` (`1` ciclo) y lectura exacta por UART (`PC=00000003 CTRL=00000004` en `Contador = 1..5`).
- **Verilator (`make lint`):** superado sin avisos en macOS (`Verilator 5.054`). En Linux Workstation (`Verilator 5.036`) falla por flag desconocido `-Wno-PROCASSINIT` en el `Makefile` (pendiente de filtrar según versión).

### Métricas de implementación en Vivado (`impl_1` — *Post-Route*)
- **Herramienta y dispositivo:** Vivado `v2025.2` (lin64) · `xc7a100tcsg324-1` (`-1`) · Reloj objetivo `sys_clk_pin` = `100.000 MHz` (`10.000 ns`).

| Recurso / Métrica | Usado | Disponible | Utilización | Variación vs. base |
| --- | ---: | ---: | ---: | --- |
| **Slice LUTs** | 1429 | 63400 | 2.25 % | `+315` (+28.3 % · `1385` lógica + `44` LUTRAM) |
| **Slice Registers (FF)** | 936 | 126800 | 0.74 % | `+233` (+33.1 % · `914` `FDRE` + `22` `FDSE`, `0` latches) |
| **Block RAM Tile (`RAMB36E1`)** | 4 | 135 | 2.96 % | `0` (sin cambios) |
| **DSPs** | 0 | 240 | 0.00 % | `0` (sin cambios) |
| **Bonded IOB** | 20 | 210 | 9.52 % | `0` (sin cambios) |
| **BUFGCTRL** | 1 | 32 | 3.13 % | `0` (sin cambios) |

| Parámetro de Timing (`sys_clk_pin` @ 100 MHz) | Valor | Endpoints con fallo | Notas |
| --- | ---: | ---: | --- |
| **WNS (Setup)** | +2.298 ns | 0 / 2691 | $F_{\max}$ estimada $\approx 129.8\text{ MHz}$ (`-1.233 ns` vs. base) |
| **WHS (Hold)** | +0.110 ns | 0 / 2691 | Cumple holgura mínima |
| **WPWS (Pulse Width)** | +3.750 ns | 0 / 1029 | Cumple ancho de pulso |

### Observaciones técnicas
- **Preservación real de las 3 réplicas:** el incremento de `+233` FFs (`+158` FFs de réplicas redundantes + `64` FFs de `count_tmr_pc`/`count_tmr_ctrl` + registros de decodificación/fanout) y la presencia explícita de `cpu/gen_tmr_pc.u_voter_next_pc/` y `cpu/reg_next_pc_r0_reg[28]` en `timing.rpt` confirman que `dont_touch` impidió la fusión booleana en Vivado.
- **Camino crítico:** `cpu/latched_branch_reg/C` (`FDRE`) $\rightarrow$ `cpu/gen_tmr_pc.u_voter_next_pc/` (`LUT6` + 5 `CARRY4` + `LUT3`, 7 niveles lógicos) $\rightarrow$ `cpu/reg_next_pc_r0_reg[28]/D` (`7.272 ns` de retardo de datos: `2.095 ns` lógica, `5.177 ns` ruta).
- **Avisos de Vivado:** mismos avisos no bloqueantes que en el Hito 0 (`SYNTH-6` x4 en BRAM y `TIMING-18` x19 en E/S sin restricciones).

---

## [2026-11-15] — Flujo abierto `openXC7` y preservación de TMR en Yosys (`build/openxc7`)

### Objetivo
Integrar un flujo de síntesis, *place & route*, generación de *bitstream* y programación completamente *open source* con **openXC7** (`SYNTH=openxc7`) en macOS nativo para la **Digilent Nexys A7-100T**, asegurando que **Yosys** conserve físicamente las réplicas TMR sin introducir primitivas propietarias en `rtl/core/`.

### Cambios realizados
- **Integración dual en [`Makefile`](../Makefile):**
  - Añadidas variables `SYNTH ?= vivado`, `OPENXC7_DIR` (`build/openxc7`) y `CHIPDB_DIR` (`$(HOME)/.cache/openxc7`), seleccionando el `.bit` objetivo también en `make prog`.
  - Generación bajo demanda del `chipdb-xc7a100tcsg324-1.bin` (`xilinx_gen.py` + `bbasm`) e implementación mediante `yosys` $\rightarrow$ `nextpnr-xilinx` $\rightarrow$ `fasm2frames` $\rightarrow$ `xc7frames2bit`.
- **Compatibilidad del fichero de restricciones ([`Nexys-A7-100T-Master.xdc`](../fpga/nexys_a7/Nexys-A7-100T-Master.xdc)):** limpieza de espacios dentro de `{puerto}`, `;` finales y comentarios en la misma línea (manteniendo compatibilidad con Vivado y el parser XDC de `nextpnr-xilinx`).
- **Preservación de TMR en Yosys ([`picorv32.v`](../rtl/core/picorv32.v) + [`Makefile`](../Makefile)):**
  - Añadido `keep = "true"` junto a `dont_touch = "true", syn_preserve = 1` en las 5 declaraciones `reg` TMR (`reg_pc_r0..r2`, `reg_next_pc_r0..r2`, `mem_state_r0..r2`, `cpu_state_r0..r2`, `latched_rd_r0..r2`).
  - Propagación explícita del atributo tras `proc` antes de `synth_xilinx`: `hierarchy -check -top soc; proc; setattr -set keep 1 a:keep %ci1 t:*dff* %i; synth_xilinx -flatten -abc9 -arch xc7 -top soc; write_json soc.json`.

### Verificación en simulación, linting y placa
- **Lint (`make lint`):** superado sin errores (`Verilator 5.054`).
- **Simulación:** validados tanto el banco unitario ([`tb_tmr_voter.v`](../tb/tb_tmr_voter.v), `5/5` casos `[PASS]`) como la campaña SEU en [`tb_soc.v`](../tb/tb_soc.v) (`make sim SIM_FAST=1`).
- **Validación en placa real:** generación de `build/openxc7/shrv32.bit` (`3825904` bytes) y programación correcta en la Nexys A7-100T mediante `make prog SYNTH=openxc7` (`openFPGALoader`), confirmando arranque, LEDs y telemetría UART sin fallos.

### Métricas de implementación en openXC7 (`nextpnr-xilinx` — *Post-Route*)
- **Herramientas y dispositivo:** `Yosys 0.69` + `nextpnr-xilinx` (`himbaechel`) + `fasm2frames` + `xc7frames2bit` (`/opt/openxc7`) · `xc7a100tcsg324-1` · Reloj `clk` = `100.000 MHz` (`10.000 ns`).

| Recurso / Métrica | Usado | Disponible | Utilización | Notas / Comparativa |
| --- | ---: | ---: | ---: | --- |
| **Primitivas LUT (Yosys)** | 1767 | — | — | `255 LUT2` + `388 LUT3` + `214 LUT4` + `634 LUT5` + `276 LUT6` (+ `12 RAM32M`, `126 CARRY4`) |
| **`SLICE_LUTX` (`nextpnr`)** | 2671 | 126800 | 2 % | Conteo interno de sitios en `nextpnr-xilinx` |
| **`SLICE_FFX` / FFs totales** | 918 | 126800 | 0 % | `904 FDRE` + `14 FDSE` (vs. `695` FFs antes del arreglo de `keep` y `936` FFs en Vivado Hito 1) |
| **Block RAM Tile (`RAMB36E1`)** | 4 | 135 | 2 % | `0 / 270 RAMB18E1` (16 KB `bram_sp`, igual que Vivado) |
| **$F_{\max}$ (`cpu.clk` @ 100 MHz)** | 135.96 MHz | — | PASS | `3 warnings, 0 errors` (vs. $\approx 129.8\text{ MHz}$ en Vivado Hito 1) |

### Observaciones técnicas
- **Por qué `keep` en `reg` no bastaba en Yosys:** durante `proc_dff`, Yosys hereda atributos desde el bloque `always`, no desde las declaraciones `reg`; y `opt_merge` solo protege biestables si la **celda** FF tiene `keep`. Antes de propagar el atributo mediante `setattr -set keep 1 a:keep %ci1 t:*dff* %i`, Yosys colapsaba las réplicas `_r0/_r1/_r2` reduciendo el diseño a `695` FFs. Etiquetar el `always` principal habría impedido podar registros de depuración sin uso (`dbg_rs1val`, `dbg_rs2val`); la selección tras `proc` conserva exclusivamente los FFs TMR manteniendo `dead_ffs = 0` y *fanout* idéntico entre réplicas en `soc.json` (`reg_pc`: `32x3`, `67/67/67`; `reg_next_pc`: `32x3`, `75/75/75`; `cpu_state`: `8x3`, `21/21/21`; `latched_rd`: `5x3`, `10/10/10`; `mem_state`: `2x3`, `4/4/4`).
- **Generador de bitstream (`xc7frames2bit` vs `fpga-as`):** en pruebas iniciales con `fpga-as` en macOS el bitstream declaraba longitud `0` en cabecera (`'e'`) y omitía el ECC por *frame*, provocando `Done 0x0` en `openFPGALoader`. El cambio a `fasm2frames` + `xc7frames2bit` genera una cabecera `'e'` exacta (`3825788` bytes de payload) y carga limpiamente en la placa.

---

## [2026-11-15] — Integración de Verilator como simulador RTL (`build/verilator-sim`)

### Objetivo
Incorporar **Verilator** (`--binary` con soporte `--timing`) en el [`Makefile`](../Makefile) como alternativa de alta velocidad frente a Icarus Verilog reutilizando directamente los mismos *testbenches* Verilog, manteniendo `iverilog` como simulador por defecto.

### Cambios realizados
- Selector `SIM ?= iverilog` (`iverilog` | `verilator`) en `make sim`, generando el ejecutable de Verilator en `build/vlt_$(TB_TOP)` mediante `--Mdir` y `--top-module $(TB_TOP)` (`TB_TOP ?= $(basename $(notdir $(TB)))`).
- Flag `TRACE ?= 1` para habilitar (`--trace` $\rightarrow$ `build/dump.vcd`) o desactivar (`TRACE=0`) el volcado de ondas.
- Centralización de las supresiones de avisos en `VLT_WARN_FLAGS`, compartida entre `make lint` y `make sim SIM=verilator` (necesaria para puertos de traza sin conectar de `picorv32` en [`soc.v`](../rtl/top/soc.v) y extensiones/truncamientos implícitos de ancho en [`simpleuart.v`](../rtl/periph/simpleuart.v)).

### Verificación y comparativa de rendimiento (`tb_soc.v` base, 30 ms / 3M ciclos)
- **Herramienta:** Verilator `5.054` (compilación C++ paralela con `-j 0`).
- **Simulación funcional (`make sim SIM_FAST=1 SIM=verilator`):** arranque correcto tras POR, banner UART completo, secuencia en LEDs `0x0001`..`0x0040` con `[SHRV32 Latido] Contador = 0..3` y salida limpia por *timeout* sin `trap` (idéntica a Icarus Verilog).
- **Tiempos medidos:**
  - `SIM=verilator TRACE=1`: `1.377 s` de simulación (*walltime*; `1.616 s` en la prueba previa) frente a `~51 s` en `vvp` generando el mismo `build/dump.vcd` (`833 MB`).
  - `SIM=verilator TRACE=0`: `0.666 s` de simulación al omitir la escritura en disco del VCD.
- **Linting (`make lint`):** superado sin errores (`0.039 s`).

### Observaciones técnicas
- **Simulador de 2 estados vs. 4 estados:** Verilator no modela `X` ni `Z` (inicializa los registros a `0` por defecto), por lo que puede ocultar fallos de *reset* o lecturas de memoria no inicializadas que `iverilog` (4 estados) y Vivado sí exponen. Se mantiene `iverilog` como referencia por defecto y Verilator para iteración rápida y futuras campañas largas de inyección de fallos SEU.
- **Simulación monohilo (`1` hilo) frente a `--threads`:** aunque `-j 0` paraleliza la compilación C++ (`10` hilos), las pruebas con `--threads 4` (`5.386 s` *walltime* con `--trace`) y `--threads 10` (`3.289 s` *walltime* sin `--trace`) resultaron ~4–5× más lentas que en 1 hilo debido al sobrecoste de sincronización entre hilos en cada flanco de reloj sobre un SoC pequeño (~1114 LUTs / 703 FFs). Se mantiene la simulación monohilo salvo que el diseño escale significativamente en futuros hitos.

---

## [2026-11-15] — Separación de memoria Harvard: IMEM / DMEM (`feature/harvard-mem`)

Primer paso preparatorio para el endurecimiento con ECC (basado en el análisis de HARV en `docs/harv_notes.md`): división de la BRAM unificada de 16 KB (`4096 × 32 bits`) en dos memorias independientes con separación estricta *Write XOR Execute* (`W^X`) por bus.

### Arquitectura y cambios implementados
- **Mapa de memoria Harvard en [`soc.v`](../rtl/top/soc.v):**
  - **IMEM (`0x0000_0000 – 0x0000_1FFF`, 8 KB, 2048 palabras):** instanciación de `bram_sp` con `USE_INIT = 1'b1` (precarga de `firmware.hex`), puerto de escritura fijado en hardware a `wstrb = 4'b0000` y `wdata = 32'h0`. Admite *fetches* de instrucciones (`mem_instr == 1`) y lecturas de solo lectura (`!(|mem_wstrb)`) para acceder a `.rodata`/`.srodata` (cadenas UART).
  - **DMEM (`0x0000_2000 – 0x0000_3FFF`, 8 KB, 2048 palabras):** instanciación de `bram_sp` con `USE_INIT = 1'b0` (sin carga inicial en síntesis/simulación, preparada para futura migración a IP ECC sin `.coe`). Acceso exclusivo a lectura/escritura de datos (`!mem_instr`).
  - **Protección `W^X` (`harv_err` $\rightarrow$ `trap`):** cualquier escritura hacia IMEM o *fetch* de instrucción en DMEM activa `harv_err`, engancha `harv_fault_r` (conectado a `trap = cpu_trap | harv_fault_r`) y responde `mem_ready = 1` en el ciclo siguiente para evitar bloqueos del bus.
- **[`bram_sp.v`](../rtl/mem/bram_sp.v):** incorporación del parámetro `parameter [0:0] USE_INIT = 1'b1` envolviendo el bloque `initial $readmemh(...)` dentro de `generate if (USE_INIT)`.
- **Toolchain software ([`sections.ld`](../sw/boot/sections.ld), [`crt0.S`](../sw/boot/crt0.S), [`sw/Makefile`](../sw/Makefile), [`Makefile`](../Makefile)):**
  - Definición explícita de regiones `IMEM (rx)` (`0x00000000`, 8K) y `DMEM (rw)` (`0x00002000`, 8K), con `.data : AT(_etext)` para copiar datos inicializados desde IMEM a DMEM en el arranque (`crt0.S`), inicialización de `.bss` a cero y `_estack = 0x00004000`.
  - Parametrización completa de `APP` (`counter` por defecto) y `SIM_FAST`, ajustando `MEM_WORDS := 2048` en `makehex.py` (imagen de 8 KB).

### Verificación funcional (`iverilog` / `verilator`)
- `make lint` (`Verilator 5.054`): `0` errores y `0` *warnings* en 14 módulos RTL (`0.042 s`).
- `make sim SIM_FAST=1 SIM=iverilog` y `make sim SIM_FAST=1 SIM=verilator`:
  - Compilación del *firmware* `counter` (`text=684`, `data=0`, `bss=0`, binario `684 B` en `SIM_FAST=1`; `688 B` en `SIM_FAST=0`).
  - Ejecución completa en ambos simuladores: *banner* UART, **7/7** inyecciones SEU superadas (`PC target=0/1/4` $\rightarrow$ `count_tmr_pc=3`; `CTRL target=0/2/4/6` $\rightarrow$ `count_tmr_ctrl=4`), 6 latidos (`Contador = 0..5`) y finalización limpia por *timeout* (`50 ms`) sin `trap`.
  - Inspección de trazas en `build/dump.vcd`: conmutación correcta de `dmem_sel` en accesos a pila y `harv_err == 0` en toda la ejecución.

### Resultados de síntesis y P&R (`openXC7` — `xc7a100tcsg324-1`)
Flujo ejecutado con `make synth SYNTH=openxc7` (`Yosys 0.69` + `nextpnr-xilinx` + `fasm2frames` + `xc7frames2bit`) y validado físicamente en la placa **Digilent Nexys A7-100T**:

| Recurso / Métrica | Unificada (baseline openXC7) | Harvard IMEM+DMEM | Delta |
| :--- | :---: | :---: | :---: |
| **Yosys Logic LUTs (LUT2–LUT6)** | `1767` | `1772` (`260 LUT2`, `370 LUT3`, `234 LUT4`, `620 LUT5`, `288 LUT6`) | `+5` |
| **Post-route `SLICE_LUTX`** | `2671` | `2684 / 126800` (`2%`) | `+13` |
| **Flip-Flops (`SLICE_FFX`)** | `918` | `921 / 126800` (`0%` — `907 FDRE`, `14 FDSE`) | `+3` |
| **LUTRAM (`RAM32M` / `cpuregs`)** | `12` | `12` | `0` |
| **Carry chains (`CARRY4`)** | `126` (Yosys) | `128` (Yosys) / `131 / 15850` (`nextpnr`, `0%`) | `+2` (Yosys) |
| **Block RAM (`RAMB36E1`)** | `4` | `4 / 135` (`2%` — `2` IMEM + `2` DMEM) | `0` |
| **Frecuencia máx. (`cpu.clk`)** | `135.96 MHz` | `131.58 MHz` (`PASS` @ `100.00 MHz`) | `-4.38 MHz` |
| **Camino crítico** | — | `7.60 ns` (`2.28 ns` lógica + `5.32 ns` ruta) | — |

### Observaciones técnicas
- **Cero sobrecoste en BRAM (`4 RAMB36E1`):** dividir la memoria de `4096 × 32b` en dos bancos independientes de `2048 × 32b` mantiene el mismo consumo exacto de bloques físicos (`imem.mem.0.0/0.1` inicializadas y `dmem.mem.0.0/0.1` sin inicializar), ya que cada `RAMB36E1` en profundidad `2048` opera con ancho nativo de hasta 18 bits (`2 × 2048 × 16b` útiles por banco).
- **Sobrecoste mínimo en lógica:** los `+3` flip-flops adicionales corresponden exactamente a los registros de decodificación de respuesta (`imem_read_r`, `dmem_read_r`) y al *latch* de fallo Harvard (`harv_fault_r`).
- **Camino crítico:** continúa acotado dentro de PicoRV32 (`cpu.latched_branch` $\rightarrow$ `next_reg_next_pc[31:0][26]`) con `2.40 ns` de *slack* positivo frente al requisito de `10.00 ns` (`100 MHz`).
- **Nota pendiente (Fase 2 ECC):** los comentarios iniciales de [`bram_sp.v`](../rtl/mem/bram_sp.v) todavía mencionan `16 KB (4096 palabras)`; conviene actualizarlos al introducir el controlador ECC de memoria.

---

## [2026-11-16] — Hito 2: Protección ECC SEC-DED en registros y memorias Harvard (`feature/ecc-mem`)

### Objetivo
Endurecer los elementos de almacenamiento del SoC (**banco de registros `cpuregs`**, **IMEM de 8 KB** y **DMEM de 8 KB**) frente a *Single Event Upsets* (SEU) mediante códigos **SEC-DED (39,32)** con **auto-scrubbing** hardware de errores simples (`SBE`), parada segura (`trap`) ante errores dobles incorregibles (`DBE`), soporte *Read-Modify-Write* (`RMW`) para escrituras parciales (`sb`/`sh`) y telemetría dedicada por CSR y MMIO, manteniendo compatibilidad dual entre el flujo RTL portable (`iverilog`, `Verilator`, `openXC7`, PolarFire) y la IP oficial **Block Memory Generator (`blk_mem_gen` v8.4)** con *Soft ECC* en Vivado.

### Arquitectura y cambios implementados

1. **Códec combinacional Hsiao SEC-DED (39,32) ([`ecc_secded.v`](../rtl/core/ecc_secded.v)):**
   - Matriz de paridad **Hsiao (39,32)** sistemática (`[38:32]` paridad + `[31:0]` datos) con ecuaciones balanceadas de 13–14 entradas XOR por fila (`HSIAO_P0..P6`), reduciendo la profundidad lógica frente a Hamming clásico.
   - Cada columna de datos tiene peso impar exacto (`3` unos), garantizando que la palabra nula `32'h0000_0000` codifique a `39'h0` (estado inicial válido tras *reset-to-zero* en FPGA sin falsos errores).
   - `ecc_secded_dec` reutiliza `ecc_secded_enc` para calcular el síndrome de 7 bits (`sbiterr_o` si síndrome $\neq 0$ con peso impar; `dbiterr_o` si síndrome $\neq 0$ con peso par) y corrige tanto los 32 bits de datos (`data_o`) como los 7 bits de paridad (`ecc_o`) para permitir *auto-scrubbing* completo.

2. **Banco de registros `cpuregs` de 39 bits con *auto-scrubbing* oportunista ([`picorv32.v`](../rtl/core/picorv32.v)):**
   - Ampliación de `cpuregs` a `32 × 39` bits bajo `ENABLE_ECC = 1`, preservando un único puerto de escritura síncrono y dos puertos de lectura asíncronos para seguir infiriendo **LUTRAM (`14 × RAM32M`)** en lugar de flip-flops.
   - Un codificador `u_enc_cpuregs` en la ruta de *write-back* y dos decodificadores combinacionales (`u_dec_rs1`, `u_dec_rs2`) en las salidas de lectura.
   - **Auto-scrubbing en 1 ciclo sin penalización de CPI:** cuando la CPU no escribe en `rd` (`!cpuregs_cpu_wen`), si `rs1` o `rs2` presentan `sbiterr`, se reescribe la palabra reparada de 39 bits (`{cpuregs_ecc_fix, cpuregs_rs_dec}`) en el mismo flanco de reloj (`cpuregs_scrub1` con prioridad sobre `cpuregs_scrub2`).
   - **Supresión de falsos *traps* en lecturas especulativas:** `reg_dbe_event` cualifica los errores dobles con el uso real de `rs1` (`reg_uses_rs1`) y `rs2` (`reg_uses_rs2`) según el tipo de instrucción en `cpu_state_ld_rs1`, evitando *traps* espurios cuando instrucciones tipo I/U/J/CSR decodifican campos `rs1`/`rs2` que no son registros fuente.
   - **Telemetría CSR:** nuevos contadores de solo lectura `CSR_ECC_REG_SBU` (`0xCC2`) y `CSR_ECC_REG_DBU` (`0xCC3`), más transición directa a `cpu_state_trap` ante `reg_dbe_event`.

3. **Controlador ECC de memoria BRAM con *scrubbing*, RMW y backend dual ([`bram_ecc.v`](../rtl/mem/bram_ecc.v), [`bram_sp.v`](../rtl/mem/bram_sp.v)):**
   - Parametrización de [`bram_sp.v`](../rtl/mem/bram_sp.v) con `DATA_WIDTH` (`32`/`39`), `BYTE_WRITE` (`0` = escritura atómica de palabra completa) e inicialización a cero en simulación (`gen_zero_init` cuando `USE_INIT = 0`) para alinear simuladores de 4 estados (`iverilog`) con el arranque físico de las BRAM en FPGA.
   - Máquina de estados en [`bram_ecc.v`](../rtl/mem/bram_ecc.v) (`ST_IDLE`, `ST_READ`, `ST_SCRUB`, `ST_RMW_READ`, `ST_RMW_WRITE`) con registro de salida `rdata_o` que corta la ruta combinacional entre la BRAM, el decodificador ECC y el núcleo:
     - `sw` (`wstrb = 4'b1111`): codificación y escritura directa en **1 ciclo**.
     - `lw` (`wstrb = 4'b0000`): lectura síncrona + decodificación y registro en **2 ciclos** (**3 ciclos** si detecta `SBE` y ejecuta `ST_SCRUB` reescribiendo `scrub_word_q`). En `IMEM` (`READ_ONLY = 1'b1`), las escrituras desde el bus quedan bloqueadas, pero `ST_SCRUB` sí repara internamente la BRAM ante un `SBE`.
     - `sb`/`sh` parciales (`0 < wstrb < 4'b1111`): secuencia *Read-Modify-Write* de **3 ciclos** (`ST_RMW_READ` $\rightarrow$ `ST_RMW_WRITE`), reparando al vuelo cualquier `SBE` previo en la palabra base antes de mezclar los bytes nuevos, y **abortando la escritura** si detecta un `DBE` previo para no enmascarar corrupción con paridad nueva válida.
   - **Backend dual (`VIVADO_ECC_IP`):**
     - Por defecto (`iverilog`, `Verilator`, `openXC7`, `sim_1` en Vivado y banco `imem`): usa `bram_sp` de 39 bits + `ecc_secded_enc`/`ecc_secded_dec`.
     - En síntesis de Vivado (`sources_1` con `VIVADO_ECC_IP=1` en [`create_project.tcl`](../fpga/nexys_a7/create_project.tcl)): `dmem` instancia la IP oficial `blk_mem_gen_dmem_ecc` (*Simple Dual-Port RAM*, `2048 × 32`, `CONFIG.ECC {false}`, `CONFIG.ecctype {Soft_ECC}`, `CONFIG.softecc {true}` $\rightarrow$ `C_USE_SOFTECC = 1, C_USE_ECC = 0`), manteniendo nuestra FSM de RMW y *auto-scrubbing* por encima de la IP.

4. **Integración en [`soc.v`](../rtl/top/soc.v) y toolchain de firmware ([`makehex.py`](../sw/common/makehex.py), [`io.h`](../sw/common/io.h), [`main.c`](../sw/apps/counter/main.c)):**
   - Generación de imágenes de 39 bits (`10` dígitos hexadecimales por línea) mediante `python3 common/makehex.py ... 2048 --ecc` en [`sw/Makefile`](../sw/Makefile).
   - Contadores MMIO de telemetría de memoria en `0x3000_0000..0x3000_000C` (`REG_ECC_IMEM_SBU`, `REG_ECC_IMEM_DBU`, `REG_ECC_DMEM_SBU`, `REG_ECC_DMEM_DBU`), bloqueo de escrituras y activación de `ecc_fault_r` ($\rightarrow$ `trap`) ante cualquier `DBE` en IMEM o DMEM.
   - Ampliación del latido UART en [`main.c`](../sw/apps/counter/main.c) (`counter.elf`: `904` B `.text` con `SIM_FAST=0`, `900` B con `SIM_FAST=1`, más `4` B `.data` y `4` B `.bss`) ejercitando variables en `.data`/`.bss` con accesos `lw`/`sw` y `sb` (RMW) e imprimiendo `PC`, `CTRL`, `SBU`, `DBU`, `ISBU`, `IDBU`, `DSBU` y `DDBU`.

### Verificación en simulación y linting
- **Verilator (`make lint`):** `0` errores y `0` avisos bloqueantes tanto en modo RTL por defecto como con `-DVIVADO_ECC_IP=1` (usando *stub* de `blk_mem_gen_dmem_ecc`).
- **Test unitario del códec ([`tb_ecc_secded.v`](../tb/tb_ecc_secded.v)):** **5468/5468** comprobaciones superadas en `iverilog` (palabra nula `32'h0 -> 39'h0` + 7 patrones $\times$ `[1 nominal + 39 SBE + 741 DBE]`).
- **Test unitario del controlador BRAM ECC ([`tb_bram_ecc.v`](../tb/tb_bram_ecc.v)):** **6/6** pruebas superadas en `iverilog` y `Verilator` (`sw` 1c / `lw` 2c, `sb`/`sh` RMW 3c incluyendo palabra virgen a `0`, *auto-scrubbing* de SBE en dato y paridad, RMW sobre palabra con SBE previo, detección de DBE + aborto seguro de RMW, y bloqueo de escritura externa con *scrubbing* interno en `READ_ONLY=1`).
- **Test integral del SoC ([`tb_soc.v`](../tb/tb_soc.v)):** campaña completa superada (`make sw SIM_FAST=1`) en `Verilator` (`2.513 s` *walltime* sin traza) e `iverilog`:
  - Fase 1 (recuperable): 7 inyecciones TMR (`PC=3`, `CTRL=4`) + 3 SBE en `cpuregs` (`SBU=3`) + prueba de bloqueo de falso positivo en `rs2` especulativo (`x18`) + 2 SBE en IMEM (`ISBU=2`) + 2 SBE en DMEM (`DSBU=2`), verificando *auto-scrubbing* y lectura exacta por UART en `[SHRV32 Latido] Contador = 1` (`PC=00000003 CTRL=00000004 SBU=00000003 DBU=00000000 ISBU=00000002 IDBU=00000000 DSBU=00000002 DDBU=00000000`).
  - Fase 2 (errores dobles fatales, tras `LEDs = 0x0020`): inyección secuencial con *reset* entre pruebas de DBE en `cpuregs[x8]`, DBE en IMEM y DBE en DMEM, confirmando `trap = 1` inmediato (`count_ecc_reg_dbu=1`, `imem_dbu=1`, `dmem_dbu=1`) en los 3 casos.

### Métricas de implementación Post-Route (`xc7a100tcsg324-1` @ 100 MHz)

Comparativa de las tres implementaciones cerradas en el Hito 2 frente al Hito 1 (TMR sin ECC):
1. **Vivado RTL (100 % Verilog portable):** Hsiao RTL en `cpuregs`, `imem` y `dmem`.
2. **Vivado + IP Soft ECC (`VIVADO_ECC_IP=1`):** Hsiao RTL en `cpuregs` e `imem`, e IP `blk_mem_gen_dmem_ecc` en `dmem`.
3. **`openXC7` (`SYNTH=openxc7`):** flujo libre completo (`Yosys 0.69` + `nextpnr-xilinx`) sobre el RTL 100 % portable, validado también en placa física.

| Recurso / Métrica | Hito 1 (TMR) | Hito 2 Vivado (RTL puro) | Hito 2 Vivado (IP Soft ECC) | Hito 2 `openXC7` (RTL puro) |
| --- | ---: | ---: | ---: | ---: |
| **Slice LUTs (Vivado) / `SLICE_LUTX` (`nextpnr`)** | `1429` (`2.25 %`) | `2135` (`3.37 %` · `+706`) | `2111` (`3.33 %` · `+682`) | `3886 / 126800` (`3 %` · `2580` LUTs Yosys) |
| **LUT as Logic / LUT as Distributed RAM** | `1385` / `44` | `2079` / `56` | `2055` / `56` | `2580` / `14 RAM32M` |
| **Slice Registers (FF)** | `936` (`0.74 %`) | `1375` (`1.08 %` · `+439`) | `1368` (`1.08 %` · `+432`) | `1360` (`1 %` · `1349 FDRE` + `11 FDSE`, `+439` vs. Harvard) |
| **Block RAM Tiles (`RAMB36` eq.)** | `4` (`4 RAMB36E1`) | `5` (`4 RAMB36E1` + `2 RAMB18E1`) | `5` (`4 RAMB36E1` + `2 RAMB18E1`) | `5` eq. (`10 RAMB18E1` / `270`, `3 %`) |
| **Carry Chains (`CARRY4`)** | — (`126` `openXC7`) | `159` | `159` | `179` (`176` Yosys) |
| **WNS Setup @ 100 MHz** | `+2.298 ns` | `+0.226 ns` (`0` fallos) | `+0.240 ns` (`0` fallos) | `+0.40 ns` (`PASS`) |
| **WHS Hold @ 100 MHz** | `+0.110 ns` | `+0.033 ns` (`0` fallos) | `+0.061 ns` (`0` fallos) | `PASS` |
| **$F_{\max}$ estimada (`clk`)** | $\approx 129.8\text{ MHz}$ | $\approx 102.3\text{ MHz}$ | $\approx 102.5\text{ MHz}$ | `104.13 MHz` |

### Observaciones técnicas
- **Coste de área del endurecimiento ECC:** proteger `cpuregs`, `imem` y `dmem` añade `~682–706` Slice LUTs, `+432–439` FFs y solo **`+1` Block RAM Tile** (`5` tiles en total frente a `4`, pasando cada banco de `2048 × 32` a `2048 × 39` bits con `2 RAMB36E1 + 1 RAMB18E1`), más `+2` primitivas `RAM32M` (`14` en total) para almacenar los 7 bits extra de paridad en el banco de registros sin perder inferencia de LUTRAM.
- **Resolución del DRC `MDRV-1` en `blk_mem_gen_dmem_ecc`:** activar simultáneamente `CONFIG.ECC {true}` y `CONFIG.softecc {true}` en Tcl encendía a la vez `C_USE_ECC = 1` (ECC *hard* de primitiva `RAMB36E1` en modo `512 × 64`, forzando 4 bancos en profundidad y el mux `has_mux_b.B`) y `C_USE_SOFTECC = 1` (ECC *soft* en LUTs), generando doble driver sobre `sbiterr` y `dbiterr`. Fijar `CONFIG.ECC {false}` junto a `CONFIG.ecctype {Soft_ECC}` y `CONFIG.softecc {true}` selecciona exclusivamente el modo *Soft ECC* (`C_USE_ECC = 0, C_USE_SOFTECC = 1`), reduciendo DMEM a `2 RAMB36E1 + 1 RAMB18E1` y eliminando por completo el conflicto DRC.
- **Camino crítico a 100 MHz (`WNS = +0.240 ns`):** la ruta crítica ya no pasa por las memorias BRAM (aisladas por el registro `rdata_o` de `bram_ecc`), sino por la lectura asíncrona en LUTRAM de `cpuregs` + decodificación combinacional Hsiao (`u_dec_rs1`/`u_dec_rs2`) + lógica de detección/votación TMR (`9.611 ns` en Vivado con IP; `9.772 ns` en Vivado RTL; `9.60 ns` en `openXC7`). Los tres flujos cierran *timing* a `100.000 MHz` sin violaciones.

---

## [2026-11-19] — Consolidación arquitectónica y migración a HPicoRV32

### Objetivo
Auditar, limpiar y consolidar todas las modificaciones de endurecimiento (TMR selectivo con *self-healing*, bus Harvard `W^X`, ECC Hsiao SEC-DED en `cpuregs`/`IMEM`/`DMEM` y CSRs de telemetría), completar la cobertura de verificación en simulación (incluyendo violaciones Harvard `W^X`), migrar el nombre del proyecto de `SHRV32` a **HPicoRV32** (*Hardened PicoRV32*) y validar una síntesis limpia en `openXC7`.

### Cambios consolidados
- **Higiene RTL (`rtl/core/`, `rtl/mem/`):**
  - Cabeceras estándar `HPicoRV32` (preservando la licencia ISC original en [`picorv32.v`](../rtl/core/picorv32.v)), `` `timescale 1 ns / 1 ps `` en [`tmr_voter.v`](../rtl/core/tmr_voter.v), [`bram_sp.v`](../rtl/mem/bram_sp.v) y [`bram_ecc.v`](../rtl/mem/bram_ecc.v), limpieza de comentarios obsoletos y supresión puntual de `UNUSEDSIGNAL` sobre `reencoded[31:0]` en [`ecc_secded.v`](../rtl/core/ecc_secded.v).
  - En [`bram_sp.v`](../rtl/mem/bram_sp.v), parámetros por defecto alineados a `WORDS = 2048` / `ADDR_BITS = 11` y declaración `integer init_idx;` movida dentro de `gen_zero_init` para eliminar avisos estáticos cuando `USE_INIT = 1`.
- **Parametrización del SoC ([`soc.v`](../rtl/top/soc.v)):**
  - Exposición de `ENABLE_TMR` y `ENABLE_REG_ECC` en el módulo raíz y derivación automática de `IMEM_ADDR_BITS`/`DMEM_ADDR_BITS` mediante función constante `clog2` Verilog-2001 y cálculo `dmem_byte_off = mem_addr - DMEM_BASE`.
- **Cobertura de pruebas ([`tb_soc.v`](../tb/tb_soc.v)):**
  - Adición de `check_harvard_exec_dmem` (*fetch* ilegal en `0x0000_2000`) y `check_harvard_write_imem` (escritura ilegal en `0x0000_0000`), verificando `harv_err`, bloqueo de `imem_sel`/`dmem_sel`, enclavamiento de `harv_fault_r` $\rightarrow$ `trap = 1` y respuesta `mem_ready = 1`.
- **Infraestructura, firmware y documentación:**
  - Actualización a `HPicoRV32` (`hpicorv32.bit` / `hpicorv32.xpr`) en [`Makefile`](../Makefile), `fpga/nexys_a7/`, [`sw/`](../sw/), [`.vscode/settings.json`](../.vscode/settings.json), [`AGENTS.md`](../AGENTS.md), [`README.md`](../README.md) y fuentes `.tex`/`.tikz` en [`docs/arch/`](arch/).
  - Detección dinámica `VLT_PROCASSINIT_FLAG` en [`Makefile`](../Makefile) para compatibilidad multi-versión con Verilator, desacoplamiento `SIM_DEPS` para pruebas unitarias sin toolchain RISC-V, y conservación de [`bootloader.c`](../sw/boot/bootloader.c) y [`upload.py`](../sw/common/upload.py) como referencia histórica pre-Harvard.

### Verificación en simulación y linting
- **Lint estricto (`Verilator 5.054`):**
  - Módulos propios con `-Wall`: `0` avisos y `0` errores en `tmr_voter.v`, `ecc_secded.v` (`-Wno-DECLFILENAME`), `bram_sp.v` y `bram_ecc.v`.
  - Matriz de parámetros en `soc`: `0` errores en `ENABLE_TMR=0/1 × ENABLE_REG_ECC=0/1`, con `IMEM_WORDS=4096, DMEM_WORDS=1024`, y en backend dual `-DVIVADO_ECC_IP=1` (con *stub* de `blk_mem_gen_dmem_ecc`).
- **Batería de testbenches (`iverilog -g2001` y `Verilator`):**
  - [`tb_tmr_voter.v`](../tb/tb_tmr_voter.v): `5/5` casos superados en ambos simuladores.
  - [`tb_ecc_secded.v`](../tb/tb_ecc_secded.v): `5468/5468` comprobaciones superadas en ambos simuladores.
  - [`tb_bram_ecc.v`](../tb/tb_bram_ecc.v): `6/6` pruebas superadas en ambos simuladores.
  - [`tb_soc.v`](../tb/tb_soc.v) (`SIM_FAST=1`): superado sin errores en `Verilator` (`2.365 s` sin traza) y en `iverilog` (4 estados), validando banner `HPicoRV32 (Hardened PicoRV32) - Nexys A7-100T`, latido `[HPicoRV32 Latido] Contador = 1 | PC=00000003 CTRL=00000004 SBU=00000003 DBU=00000000 ISBU=00000002 IDBU=00000000 DSBU=00000002 DDBU=00000000`, 3 fallos DBE fatales y 2 violaciones Harvard `W^X`.

### Métricas de implementación en `openXC7` (`xc7a100tcsg324-1` @ 100 MHz)
Firmware de FPGA compilado con `SIM_FAST=0` (`.text = 908` B, `.data = 4` B, `.bss = 4` B) y generación limpia de `build/openxc7/hpicorv32.bit` (`3825904` bytes):

| Recurso / Métrica | Hito 2 `openXC7` (SHRV32) | Consolidación `openXC7` (HPicoRV32) | Delta |
| --- | ---: | ---: | ---: |
| **Yosys Logic LUTs (`LUT2`–`LUT6`)** | `2580` | `2617` (`513 LUT2`, `520 LUT3`, `424 LUT4`, `856 LUT5`, `304 LUT6`) | `+37` |
| **Post-route `SLICE_LUTX` (`nextpnr`)** | `3886 / 126800` (`3 %`) | `3922 / 126800` (`3 %`) | `+36` |
| **LUTRAM (`RAM32M` / `cpuregs`)** | `14` | `14` | `0` |
| **Flip-Flops (`SLICE_FFX`)** | `1360` (`1349 FDRE` + `11 FDSE`) | `1360 / 126800` (`1 %` · `1349 FDRE` + `11 FDSE`, `0` latches) | `0` |
| **Block RAM (`RAMB18E1`)** | `10 / 270` (`5` eq. `RAMB36`) | `10 / 270` (`3 %` · `5` eq. `RAMB36`) | `0` |
| **Carry Chains (`CARRY4`)** | `179` (`176` Yosys) | `178 / 15850` (`1 %` · `176` Yosys) | `-1` (`0` Yosys) |
| **$F_{\max}$ (`cpu.clk` @ 100 MHz)** | `104.13 MHz` (`PASS`) | `112.82 MHz` (`PASS`, `3 warnings, 0 errors`) | `+8.69 MHz` |

### Observaciones de auditoría post-síntesis (`soc.json` y `nextpnr.log`)
- **Cero *latches* y preservación exacta 3× de TMR:** la inspección de `build/openxc7/soc.json` confirma `0` celdas `LDCE`/latch y las 3 réplicas exactas en los 5 registros protegidos (`reg_pc`: `32/32/32`, `reg_next_pc`: `32/32/32`, `cpu_state`: `8/8/8`, `latched_rd`: `5/5/5`, `mem_state`: `2/2/2`).
- **Camino crítico:** `imem.u_bram.mem.0.2.DOADO6` $\rightarrow$ decodificador Hsiao (`imem.dec_sbiterr`) $\rightarrow$ `$auto$ff.cc:337:slice$17695.D` (`8.86 ns` totales: `3.60 ns` lógica + `5.26 ns` ruta, *slack* mínimo positivo `+1.14 ns` frente al periodo de `10.00 ns`).
- **Coste de parametrización (`clog2` / `dmem_byte_off`):** `0` FFs, `0` `RAMB18E1`, `0` `RAM32M` y `0` `CARRY4` adicionales en Yosys.

---

## [2026-11-22] — Fase 1 (Tarea 1): Especificación del sistema de inyección de fallos desacoplado (`docs/fi-spec` — conservado en rama `feat/fault-injector`)

> [!NOTE]
> **Estado en Git (`feat/fault-injector`):** Toda la implementación hardware del inyector de fallos (`rtl/periph/fault_injector.v`, `rtl/top/soc_fi_top.v`, `rtl/top/soc_core.v`, `fpga/nexys_a7/Nexys-A7-100T-FI.xdc`, `sw/apps/fi_bench/main.c`, `tb/tb_fault_injector.v`, `tb/tb_fault_campaign.v` y los hooks `ENABLE_FI`) se conserva íntegra en la rama dedicada **`feat/fault-injector`**, manteniendo en `main` el diseño base limpio sin puertos ni parámetros `ENABLE_FI`.

### Objetivo
Definir la arquitectura, interfaz y metodología de verificación de un mecanismo de inyección de fallos desacoplado del SoC (válido tanto en simulación RTL como en hardware sobre la **Nexys A7-100T**), cerrando las decisiones de diseño de la Fase 1 y alineando el criterio de evaluación experimental con el artículo de referencia de **HARV** ([`harv_notes.md`](harv_notes.md#L190)).

### Decisiones de arquitectura (Opción B — Inyector HW desacoplado)

1. **Desacoplamiento del bus y aislamiento de vuelo (`soc` vs. `soc_core`):**
   - El módulo inyector (`rtl/periph/fault_injector.v`) **no se conecta al bus de memoria/MMIO de `picorv32`** ni requiere colaboración del firmware bajo prueba, evitando el *efecto observador* y manteniendo el control del experimento aunque la CPU entre en `trap` o *hang*.
   - Se extraerá el cuerpo actual de [`soc.v`](../rtl/top/soc.v) a `rtl/top/soc_core.v` con `parameter [0:0] ENABLE_FI = 1'b0` y el bus FI como puertos dedicados.
   - [`soc.v`](../rtl/top/soc.v) permanecerá como *wrapper* de vuelo instanciando `soc_core #(.ENABLE_FI(1'b0))`, conservando intactos los 6 puertos físicos de [`Nexys-A7-100T-Master.xdc`](../fpga/nexys_a7/Nexys-A7-100T-Master.xdc) (`clk`, `resetn`, `trap`, `leds`, `ser_tx`, `ser_rx`) y garantizando **0 % de sobrecoste** en área, FFs, LUTRAM, BRAM y timing mediante `generate if (ENABLE_FI)`.
   - Para pruebas en placa (`FI=1`), `rtl/top/soc_fi_top.v` instanciará `soc_core #(.ENABLE_FI(1'b1))` junto con `fault_injector`, mapeado a `SW[4:0]` y `BTNC` en `fpga/nexys_a7/Nexys-A7-100T-FI.xdc`.

2. **Protocolo de *handshake* armado hasta consumo (`fi_valid` / `fi_ack`):**
   - **Por qué hace falta:** los registros TMR se actualizan cada ciclo (`ack` inmediato), pero `cpuregs` solo se escribe cuando `cpuregs_cpu_wen = 1` y `imem`/`dmem` solo decodifican en `ST_READ`/`ST_RMW_READ`. Un pulso ciego de 1 ciclo se perdería casi siempre en DMEM o `cpuregs`.
   - **Interfaz del bus FI hacia `soc_core`:**
     - Entradas: `fi_valid_i`, `fi_target_i[3:0]`, `fi_rep_mask_i[2:0]`, `fi_bit_mask_i[38:0]`.
     - Salida: `fi_ack_o` (pulso combinacional de 1 ciclo emitido por el objetivo cuando consume la inyección).
   - **Temporización sin lazos combinacionales:** todas las salidas de `fault_injector.v` (`fi_valid_o`, `fi_target_o`, `fi_rep_mask_o`, `fi_bit_mask_o`) salen registradas en flip-flops (`ST_ARMED`). El objetivo activo devuelve `fi_ack_o = 1` de forma puramente combinacional a partir de `fi_valid_i` y su estado registrado; en el mismo `posedge clk`, el objetivo captura el *bit-flip* y `fault_injector` desarma `fi_valid_o <= 1'b0`.
   - **Regla de seguridad (*gating*):** dentro de `soc_core` y `picorv32`, toda inyección se habilita únicamente bajo `sys_resetn && !trap && (cpu_state != cpu_state_trap)`, impidiendo corromper el POR de 63 ciclos o sacar a la CPU de un estado `trap`.

3. **Mapa de objetivos (`fi_target[3:0]`) y ubicación exacta de cada saboteador XOR:**

| `fi_target` | Módulo | Elemento objetivo | Ancho útil | Punto de inyección XOR | Modelo y comportamiento |
| :---: | --- | --- | :---: | --- | --- |
| `4'd0` | `picorv32` | `reg_pc_r0..r2` | `32` b | Entrada `D` (`next_reg_pc ^ mask`) | SEU/MBU en FF; ejercita votación + *self-healing* |
| `4'd1` | `picorv32` | `reg_next_pc_r0..r2` | `32` b | Entrada `D` (`next_reg_next_pc ^ mask`) | SEU/MBU en FF; ejercita votación + *self-healing* |
| `4'd2` | `picorv32` | `cpu_state_r0..r2` | `8` b | Entrada `D` (`next_cpu_state ^ mask`) | SEU/MBU en FSM principal (`!trap` y `!= trap`) |
| `4'd3` | `picorv32` | `mem_state_r0..r2` | `2` b | Entrada `D` (`next_mem_state ^ mask`) | SEU/MBU en FSM de memoria |
| `4'd4` | `picorv32` | `latched_rd_r0..r2` | `5` b | Entrada `D` (`next_latched_rd ^ mask`) | SEU/MBU en índice `rd` (`regindex_bits`) |
| `4'd5` | `picorv32` | `cpuregs` (`32 × 39` b) | `39` b (`32` sin ECC) | `cpuregs_wrdata_enc ^ mask` en `cpuregs_cpu_wen` | Preserva 1 puerto `W` (`14 RAM32M`) y **0 ns** en lectura |
| `4'd6` | `bram_ecc` | `imem` (`2048 × 39` b) | `39` b | `bram_rdata ^ mask` en `ST_READ` | SBE/DBE antes de `u_dec`; dispara `ST_SCRUB` / `trap` |
| `4'd7` | `bram_ecc` | `dmem` (`2048 × 39` b) | `39` b | `bram_rdata ^ mask` en `ST_READ \|\| ST_RMW_READ` | SBE/DBE antes de `u_dec`; dispara `ST_SCRUB`, aborto RMW / `trap` |

   - **Comparativa justa con `ENABLE_TMR = 0` / `ENABLE_REG_ECC = 0` (estilo HARV):**
     - En objetivos TMR (`0..4`), si `ENABLE_TMR = 0` solo existe la copia física `_r0`, por lo que cualquier petición con `|fi_rep_mask_i` inyectará directamente sobre `_r0` (evitando falsos enmascaramientos al medir el diseño base sin proteger).
     - En `cpuregs` (`4'd5`), cuando `ENABLE_ECC = 0` el banco mide `32` bits, acotando la posición aleatoria de bit al rango `[31:0]`.
   - **Preservación de *timing* y LUTRAM:** al inyectar en `cpuregs_wrdata_enc` (camino de escritura) en lugar de `cpuregs_raw1/2` (camino de lectura asíncrona), se conserva la inferencia de `14 RAM32M` y no se degrada el camino crítico actual de lectura (`cpuregs -> u_dec_rs1 -> TMR`). En `imem`, las salidas registradas de `fault_injector` limitan el impacto en `bram_rdata` a 1 nivel XOR (solo cuando `ENABLE_FI = 1`).
   - **Política `VIVADO_ECC_IP`:** la configuración de vuelo (`FI = 0`) mantiene `VIVADO_ECC_IP=1` en Vivado; la configuración de laboratorio en placa (`FI = 1`) sintetiza `dmem` con el backend RTL Hsiao portable (sin `blk_mem_gen_dmem_ecc`) para inyectar libremente cualquier patrón SBE/DBE sobre los 39 bits físicos.

4. **Especificación funcional de `rtl/periph/fault_injector.v`:**
   - **PRNG LFSR de 32 bits:** polinomio primitivo de longitud máxima ($x^{32} + x^{22} + x^2 + x + 1$) con semilla configurable garantizada distinta de cero tras reset.
   - **Muestreo uniforme por rechazo (*rejection sampling*):** en `ST_IDLE`, descarta valores fuera de rango antes de armar `ST_ARMED` (`raw_bit >= 5` en `latched_rd`, `raw_bit >= 39` en ECC/BRAM, `raw_rep == 2'b11` en réplicas TMR y `raw_target >= 6` en perfil CPU-only), logrando distribución uniforme exacta sin sesgo ni divisores combinacionales.
   - **Modos de disparo:**
     - **Dirigido:** carga `(target, rep_mask, bit_mask)` externos al recibir pulso `trig_i`.
     - **Autónomo (LFSR):** temporizador por `interval_cycles` y presupuesto `max_faults` (p. ej. `1` o `10` SEUs espaciados en el tiempo, o flujo continuo con `max_faults = 0` para demo en placa), más selección de perfil **CPU-only** (`0..5`, comparable a HARV) frente a **SoC completo** (`0..7`).
   - **Soporte de fallos fatales dirigidos:** además de `1-SEU`/`10-SEU`, genera máscaras *two-hot* (2 bits distintos para DBE en `cpuregs`/IMEM/DMEM) y soporta salto forzado en `reg_pc` con `fi_rep_mask = 3'b111` hacia `0x0000_2000` para ejercitar la barrera Harvard `W^X` en hardware real.
   - **Telemetría propia:** contador `inj_count_o` incrementado únicamente en `fi_valid_o && fi_ack_i`, más bandera `fi_timeout_o` si un objetivo pasivo no responde dentro del límite configurado.

5. **Especificación de campaña automatizada en simulación (Hito 5, estilo HARV):**
   - **Benchmark finito determinista (`sw/apps/fi_bench/main.c`):** implementación en C bare-metal del algoritmo **Sum of vectors** de HARV (dos arrays de `300` elementos `uint32_t` sumados en un tercer array en DMEM; `3 × 300 × 4 = 3600` B < `8192` B de DMEM) con salida UART separada en oráculo funcional (`RESULT=0xXXXXXXXX`) y telemetría (`TELEM PC=... CTRL=... SBU=... DBU=... ISBU=... IDBU=... DSBU=... DDBU=...`), finalizando con `REG_LEDS = 15'h7FFF`.
   - **Banco de campaña (`tb/tb_fault_campaign.v`):**
     - **Etapa 0 (*Golden run*):** mide `golden_cycles` y captura `golden_result` por UART sin inyecciones.
     - **Etapa 1 (Campaña recuperable `1-SEU` y `10-SEU` espaciados):** `100` tiradas por defecto (`+NUM_RUNS=1000` en Verilator `TRACE=0`), comparando `ENABLE_TMR/REG_ECC` en `0` vs. `1` y perfil CPU-only vs. SoC completo.
     - **Etapa 2 (Campaña fatal dirigida):** DBE en `cpuregs`, IMEM y DMEM + violación Harvard `W^X`, verificando `trap == 1` y telemetría `DBU`/`harv_fault_r` con reset entre tiradas.
     - **Clasificación automática (Tabla 9 de HARV):** `Match` (subdividido en *Corrected/Masked* y *Latent*), `Mismatch` (SDC), `Hang` (> `2 × golden_cycles` o `trap` inesperado) y `Trap controlado` (solo Etapa 2).

### Hoja de ruta de ejecución (Fase 1)
1. **Hito 1 (`docs/fi-spec`):** Especificación técnica (*cerrado en esta entrada*).
2. **Hito 2 (`feat/fault-injector`):** `rtl/periph/fault_injector.v` + `tb/tb_fault_injector.v`.
3. **Hito 3 (`feat/soc-fi-hooks`):** Separación `soc`/`soc_core` + hooks `ENABLE_FI` en `picorv32.v` y `bram_ecc.v` + auditoría `0 % overhead` en `openXC7`.
4. **Hito 4 (`feat/nexys-fi-demo`):** `rtl/top/soc_fi_top.v` + `Nexys-A7-100T-FI.xdc` + `FI=1` en `Makefile` + prueba en Nexys A7-100T.
5. **Hito 5 (`tb/fault-campaign`):** `sw/apps/fi_bench/` + `tb/tb_fault_campaign.v` + métricas de campaña en `docs/logbook.md`.

---

### Hitos 4 y 5 (Fase 1 Completa — rama `feat/fault-injector`): Demo Nexys A7 (`FI=0/1`), Campaña HARV (1,000 corridas) y Ablación TMR×ECC

- **Rama dedicada donde se conserva este desarrollo:** `feat/fault-injector` (retirado de `main` para dejar el diseño base sin hooks `ENABLE_FI`).
- **Revisión arquitectónica de `VIVADO_ECC_IP_FI` (Hito 4):**
  - Se actualiza y sustituye la nota preliminar de Hito 1 que planteaba omitir `blk_mem_gen_dmem_ecc` cuando `FI=1`. Para mantener exactamente el mismo flujo de memoria IP de Xilinx en Vivado, [create_project.tcl](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/fpga/nexys_a7/create_project.tcl) recibe `-tclargs $(FI)` desde el [Makefile](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/Makefile):
    - `FI=0` (vuelo): top `soc`, [Nexys-A7-100T-Master.xdc](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/fpga/nexys_a7/Nexys-A7-100T-Master.xdc) y defines `{VIVADO_MEM_INIT=1 VIVADO_ECC_IP=1}`.
    - `FI=1` (laboratorio): top `soc_fi_top`, [Nexys-A7-100T-FI.xdc](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/fpga/nexys_a7/Nexys-A7-100T-FI.xdc) y defines `{VIVADO_MEM_INIT=1 VIVADO_ECC_IP=1 VIVADO_ECC_IP_FI=1}`, activando en la IP `CONFIG.Use_Error_Injection_Pins {true}` y `CONFIG.Error_Injection_Type {Single_and_Double_Bit_Error_Injection}`.
  - En [bram_ecc.v](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/rtl/mem/bram_ecc.v), la inyección bajo `VIVADO_ECC_IP_FI` ataca los pines `.injectsbiterr` y `.injectdbiterr` durante escrituras (`ip_wea && state != ST_SCRUB`), mientras que el backend RTL y simulación inyectan XOR combinacional en lectura (`ST_READ` / `ST_RMW_READ`).
  - *Nota de verificación:* En este entorno macOS no hay instalación local de `vivado`, por lo que la integración de `VIVADO_ECC_IP=1` / `VIVADO_ECC_IP_FI=1` se verificó con `verilator --lint-only -Wall` contra un stub de `blk_mem_gen_dmem_ecc` (`0` errores), quedando la corrida batch completa de Vivado para la estación con Vivado.

- **Implementación de demo en placa (Hito 4):**
  - [soc_fi_top.v](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/rtl/top/soc_fi_top.v): sincronizadores 2-FF para entradas asíncronas `sw[4:0]` y `btnc`, debouncer de `10 ms` (`DEBOUNCE_CYCLES=1000000`), modo autónomo LFSR continuo a `10 fallos/s` (`AUTO_INTERVAL=32'd10000000`), `ACK_TIMEOUT=32'd2000000` (`20 ms`) para cubrir impresiones UART largas de `counter`, y disparo `W^X` al combinar `sw[3]=1` + `sw[2:0]=3'd1` (`reg_next_pc ^= 32'h0000_2000` en 3 réplicas).
  - En [fault_injector.v](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/rtl/periph/fault_injector.v) se añadió `armed_auto_q` para abortar limpiamente `ST_ARMED -> ST_IDLE` si se baja `sw[4]` en placa antes de recibir ACK.
  - **Cierre de temporización en `openXC7`:** al eliminar el acoplamiento de `state` del multiplexor de lectura ECC en `bram_ecc.v`, aligerar la carga de `cpuregs_cpu_wen` en `picorv32.v` y activar `--tmg-ripup` en `nextpnr-xilinx`:
    - `FI=0` (`soc`): `106.97 MHz` (`PASS @ 100 MHz`, holgura `+652 ps`), bitstream generado.
    - `FI=1` (`soc_fi_top`): `103.49 MHz` (`PASS @ 100 MHz`, holgura `+337 ps`), `1527` FFs (`1500 FDRE + 27 FDSE`), `14 RAM32M`, `10 RAMB18E1`, `198 CARRY4`, `0` latches y réplicas TMR preservadas (`96/96`, `96/96`, `24/24`, `6/6`, `15/15` redes distintas), bitstream generado.

- **Combinaciones físicas de interruptores y botones en Nexys A7-100T (`FI=1`):**
  - **Arranque de la demo:** compilar y programar con `make synth SYNTH=openxc7 FI=1 && make prog SYNTH=openxc7` (o `make synth FI=1` en Vivado) y abrir terminal serie a `115200` baudios (`8N1`).
  - **Controles y pines ([Nexys-A7-100T-FI.xdc](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/fpga/nexys_a7/Nexys-A7-100T-FI.xdc)):**
    - `SW[2:0]` (`M13`, `L16`, `J15`): selector binario del objetivo (`0..7`).
    - `SW[3]` (`R15`): severidad (`0` = fallo recuperable `SBE` / `1` réplica TMR; `1` = fallo fatal `DBE` / `2` réplicas TMR / salto `W^X`).
    - `SW[4]` (`R17`): modo (`0` = disparo manual con `BTNC`; `1` = campaña autónoma continua LFSR a `10 fallos/s` entre todos los objetivos `0..7`).
    - `BTNC` (`N17`): pulsador central de disparo único en modo manual (`SW[4]=0`, con filtro antirrebote de `10 ms`).
    - `CPU_RESETN` (`C12`, botón rojo): reinicia el SoC, apaga el enclave `LED15` (`V11`, señal `trap`) y reanuda la ejecución tras un fallo fatal.
  - **Modo autónomo continuo (`SW[4] = 1`, `BTNC` y `SW[2:0]` ignorados):**
    - `1_0_xxx` (`SW4=1, SW3=0`): lluvia continua de fallos simples recuperables (`10 fallos/s`) sobre `0..7`; `LEDs[14:0]` siguen contando con normalidad, `LED15` permanece apagado y la UART refleja el incremento de `PC`, `CTRL`, `SBU`, `ISBU` y `DSBU`.
    - `1_1_xxx` (`SW4=1, SW3=1`): lluvia continua de fallos fatales (`DBE` / `MBU`) hasta que el primer impacto crítico activa `trap` (`LED15=1`) y detiene la CPU.
  - **Tabla de combinaciones en modo manual (`SW[4] = 0` + pulsar `BTNC`; notación `SW4_SW3_SW2SW1SW0`, `1` = arriba):**

| `SW[4:0]` | `SW[3]` (Severidad) | `SW[2:0]` (Objetivo) | Máscara inyectada (`rep` / `bits`) | Efecto esperado en placa (firmware `counter`) |
| :---: | :---: | :--- | :--- | :--- |
| `0_0_000` | `0` (SBE) | `0` (`reg_pc`) | `rep=3'b001`, `32'h0000_0001` | TMR corrige en 1 ciclo; `LED15=0`, `PC` (CSR `0xCC0`) `+1` en UART. |
| `0_0_001` | `0` (SBE) | `1` (`reg_next_pc`) | `rep=3'b001`, `32'h0000_0001` | TMR corrige en 1 ciclo; `LED15=0`, `PC` `+1` en UART. |
| `0_0_010` | `0` (SBE) | `2` (`cpu_state`) | `rep=3'b001`, `8'h01` | TMR corrige en 1 ciclo; `LED15=0`, `CTRL` (CSR `0xCC1`) `+1` en UART. |
| `0_0_011` | `0` (SBE) | `3` (`mem_state`) | `rep=3'b001`, `2'b01` | TMR corrige en 1 ciclo; `LED15=0`, `CTRL` `+1` en UART. |
| `0_0_100` | `0` (SBE) | `4` (`latched_rd`) | `rep=3'b001`, `5'h01` | TMR corrige en 1 ciclo; `LED15=0`, `CTRL` `+1` en UART. |
| `0_0_101` | `0` (SBE) | `5` (`cpuregs`) | `1` bit (`39'h1`) en escritura | ECC corrige al leer el registro; `LED15=0`, `SBU` (CSR `0xCC2`) `+1` en UART. |
| `0_0_110` | `0` (SBE) | `6` (`IMEM`) | `1` bit (`39'h1`) en lectura | ECC corrige al vuelo (+ *scrub* interno); `LED15=0`, `ISBU` `+1` en UART. |
| `0_0_111` | `0` (SBE) | `7` (`DMEM`) | `1` bit (`39'h1`) *(en escritura si `VIVADO_ECC_IP_FI`)* | ECC corrige al leer `dmem_cnt`/`dmem_byte`; `LED15=0`, `DSBU` `+1` en UART. |
| `0_1_000` | `1` (Fatal) | `0` (`reg_pc`) | `rep=3'b011`, `32'h0000_0001` (bit 0) | MBU vence al votador e introduce desalineación (`PC[0]=1`); dispara *Soft-Trap* `CAUSE=3` (`LEDs=0x7003` + informe UART + `LED15=1` al parar). |
| `0_1_001` | `1` (Fatal) | `1` (`reg_next_pc`, **`W^X`**) | `rep=3'b111`, `32'h0000_2000` | Salto forzado a zona `DMEM` (`0x0000_2000`): viola Harvard `W^X` (`harv_fault_r=1`, `LED15=1`) y dispara *Soft-Trap* `CAUSE=4` (`LEDs=0x7004` + `[HPicoRV32 TRAP]` + parada segura). |
| `0_1_010` | `1` (Fatal) | `2` (`cpu_state`) | `rep=3'b011`, `8'h01` | MBU vence al votador de la FSM principal (cuelgue o trampa `ILLINSN`, `LED15=1` si atrapa). |
| `0_1_011` | `1` (Fatal) | `3` (`mem_state`) | `rep=3'b011`, `2'b01` | MBU vence al votador de la FSM de bus (corrupción o bloqueo de transacción). |
| `0_1_100` | `1` (Fatal) | `4` (`latched_rd`) | `rep=3'b011`, `5'h01` | MBU desvía el registro destino de escritura (corrupción de flujo o estado). |
| `0_1_101` | `1` (Fatal) | `5` (`cpuregs`) | `2` bits (`39'h3`) en escritura | DBE en banco de registros: **Hard-Trap** inmediato al leer el operando (`DBU=1`, `LED15=1`). |
| `0_1_110` | `1` (Fatal) | `6` (`IMEM`) | `2` bits (`39'h3`) en lectura | DBE en memoria de instrucciones: **Hard-Trap** inmediato (`ecc_fault_r=1`, `IDBU=1`, `LED15=1`). |
| `0_1_111` | `1` (Fatal) | `7` (`DMEM`) | `2` bits (`39'h3`) *(en escritura si `VIVADO_ECC_IP_FI`)* | DBE en memoria de datos: `ecc_fault_r=1`, `LED15=1` y *Soft-Trap* `CAUSE=5` (`LEDs=0x7005` + informe UART con `DDBU=1` antes de detenerse). |

- **Benchmark y campaña HARV automatizada (Hito 5):**
  - [fi_bench/main.c](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/sw/apps/fi_bench/main.c): *Sum of vectors* bare-metal de `300` elementos `uint32_t` (`vec_a`, `vec_b`, `vec_c` en DMEM + `.rodata` en IMEM + mezcla RMW `sb`/`sh`), rutina de entrada `__attribute__((naked))` que limpia `x1, x5..x31` para aislar corridas sucesivas sin fuga de SEUs latentes (`1288 B` `.text`, `16 B` `.data`, `3600 B` `.bss`). Emite `RESULT=0x01d3a7bf` y `TELEM ...` por UART antes de señalizar fin en `REG_LEDS=0x7FFF` (`118,720` ciclos totales, `78,758` de cómputo con `SIM_FAST=1`).
  - [picorv32.v](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/rtl/core/picorv32.v): los CSRs de telemetría `0xCC0..0xCC3` devuelven `32'd0` cuando `ENABLE_TMR=0` o `ENABLE_ECC=0` (`0%` impacto con ambos habilitados), habilitando la matriz de ablación `ENABLE_TMR × ENABLE_REG_ECC` con el mismo firmware.
  - [tb_fault_campaign.v](file:///Users/julianhinojosagil/Documents/Dev/HPicoRV32/tb/tb_fault_campaign.v): muestreo síncrono en `@(negedge clk)`, receptor UART automático, Etapa 0 (`GOLDEN` y `GOLDEN-BASE`), Etapa 1 (`1-SEU` y `10-SEU` espaciados al `5%` del cómputo en perfiles CPU `0..5` y SoC `0..7`, más comparativa A/B pareada con `u_base`) y Etapa 2 (DBE dirigido en `cpuregs`, `IMEM`, `DMEM` y salto `W^X`).

- **Resultados observados en campaña Verilator (`TRACE=0`, `fi_bench SIM_FAST=1`):**

| Configuración (`TMR, REG_ECC`) | Perfil / Escenario | Corridas (`N`) | SEUs inyectados (`no-ack=0`) | `Match` (Correg. / Lat.) | `SDC` (`Mismatch`) | `Hang` |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **`(1,1)` Completo (`SOC_PROT`)** | `1-SEU CPU (0..5)` | `1000` | `1000` | **`1000` (`100.0%`)** (`1000` / `0`) | `0` | `0` |
| **`(1,1)` Completo (`SOC_PROT`)** | `1-SEU ALL (0..7)` | `1000` | `1000` | **`1000` (`100.0%`)** (`1000` / `0`) | `0` | `0` |
| **`(1,1)` Completo (`SOC_PROT`)** | `10-SEU CPU (0..5)` | `1000` | `10000` | **`1000` (`100.0%`)** (`1000` / `0`) | `0` | `0` |
| **`(1,1)` Completo (`SOC_PROT`)** | `10-SEU ALL (0..7)` | `1000` | `10000` | **`1000` (`100.0%`)** (`1000` / `0`) | `0` | `0` |
| `(1,0)` Solo TMR (`REG_ECC=0`) | `1-SEU CPU (0..5)` | `200` | `200` | `158` (`79.0%`) (`158` / `0`) | `33` (`16.5%`) | `9` (`4.5%`) |
| `(1,0)` Solo TMR (`REG_ECC=0`) | `1-SEU ALL (0..7)` | `200` | `200` | `173` (`86.5%`) (`173` / `0`) | `25` (`12.5%`) | `2` (`1.0%`) |
| `(1,0)` Solo TMR (`REG_ECC=0`) | `10-SEU CPU (0..5)` | `200` | `1897` | `44` (`22.0%`) (`44` / `0`) | `91` (`45.5%`) | `65` (`32.5%`) |
| `(1,0)` Solo TMR (`REG_ECC=0`) | `10-SEU ALL (0..7)` | `200` | `1888` | `57` (`28.5%`) (`57` / `0`) | `112` (`56.0%`) | `31` (`15.5%`) |
| `(0,1)` Solo Reg-ECC (`TMR=0`) | `1-SEU CPU (0..5)` | `200` | `200` | `82` (`41.0%`) (`24` / `58`) | `15` (`7.5%`) | `103` (`51.5%`) |
| `(0,1)` Solo Reg-ECC (`TMR=0`) | `1-SEU ALL (0..7)` | `200` | `200` | `117` (`58.5%`) (`72` / `45`) | `17` (`8.5%`) | `66` (`33.0%`) |
| `(0,1)` Solo Reg-ECC (`TMR=0`) | `10-SEU CPU (0..5)` | `200` | `1067` | `1` (`0.5%`) (`1` / `0`) | `3` (`1.5%`) | `196` (`98.0%`) |
| `(0,1)` Solo Reg-ECC (`TMR=0`) | `10-SEU ALL (0..7)` | `200` | `815` | `1` (`0.5%`) (`1` / `0`) | `2` (`1.0%`) | `197` (`98.5%`) |
| `(0,0)` Baseline sin TMR/Reg-ECC | `1-SEU CPU (0..5)` | `1000` | `1000` | `297` (`29.7%`) (`0` / `297`) | `215` (`21.5%`) | `488` (`48.8%`) |
| `(0,0)` Baseline sin TMR/Reg-ECC | `10-SEU CPU (0..5)` | `1000` | `5256` | `0` (`0.0%`) (`0` / `0`) | `5` (`0.5%`) | `995` (`99.5%`) |

- **Etapa 2 (fallos fatales dirigidos sobre `(1,1)`):** `cpuregs` DBE (`cpu_trap=1, reg_dbu=1`), `IMEM` DBE (`ecc_fault_r=1, imem_dbu=1`), `DMEM` DBE (`ecc_fault_r=1, dmem_dbu=1`) y salto `W^X` en `reg_next_pc -> 0x0000_2000` (`harv_fault_r=1`), todos con `trap=1` controlado. En Icarus Verilog (`+NUM_RUNS=10`), también pasó todas las etapas (`0 SDC`, `0 Hang` en `SOC_PROT`, `build/dump.vcd` de `330 MB`).

---

## [2026-11-23] — Vector de *Soft-Trap*, CSRs de diagnóstico (`0xCC4`/`0xCC5`) y firmware de gestión de excepciones (`feat/soft-trap`)

### Objetivo
Dotar a **HPicoRV32** de un mecanismo ultraligero de captura y diagnóstico de excepciones por software (*Soft-Trap Vector* en `PROGADDR_TRAP = 0x0000_0010`) que preserve intactas las **14 LUTRAMs (`RAM32M`)** del banco de registros y el cierre de temporización a `100 MHz`, exponiendo la dirección y la causa del fallo en dos nuevos CSRs de solo lectura (`CSR_TRAP_EPC = 0xCC4`, `CSR_TRAP_CAUSE = 0xCC5`) junto con soporte para la instrucción estándar `mret` (`0x3020_0073`) y una rutina de atención a excepciones en ensamblador/C bare-metal.

### Arquitectura y cambios implementados

1. **Separación en hardware entre *Soft-Trap* y *Hard-Trap* ([`picorv32.v`](../rtl/core/picorv32.v), [`soc.v`](../rtl/top/soc.v)):**
   - **Por qué no usar `ENABLE_IRQ = 1` con `QREGS = 1`:** activar los 4 registros de interrupción `q0..q3` amplía `cpuregs` de 32 a 36 palabras (`regindex_bits = 6`), duplicando el consumo de primitivas `RAM32M` (`14` $\rightarrow$ `28`) e insertando multiplexores adicionales en el camino crítico de lectura asíncrona de `cpuregs`.
   - **Esquema *Soft-Trap* (cuando `trap_active == 0` y tanto `IMEM` como `cpuregs` son fiables):**
     - Ante cualquiera de las 5 causas capturables (`1 = TRAP_CAUSE_ILLINSN`, `2 = TRAP_CAUSE_BREAK`, `3 = TRAP_CAUSE_MISALIGN`, `4 = TRAP_CAUSE_HARV_WX`, `5 = TRAP_CAUSE_DMEM_DBE`), el procesador:
       1. Registra la dirección de la instrucción causante en `trap_epc` (`CSR_TRAP_EPC = 0xCC4`; en *fetches* ilegales sobre `DMEM` registra `mem_addr = 0x0000_2000`) y el código de fallo en `trap_cause` (`CSR_TRAP_CAUSE = 0xCC5`).
       2. Activa `trap_active <= 1'b1`, cancela accesos en vuelo (`mem_do_*`, `latched_store`, `decoder_trigger`, `next_mem_state = 0`) y redirige `next_reg_pc = PROGADDR_TRAP` (`0x0000_0010`) reutilizando el camino de `PC` ya protegido por **TMR 2-de-3 con *self-healing***.
   - **Esquema *Hard-Trap* (`cpu_state_trap` $\rightarrow$ `cpu_trap = 1`):**
     - Si ocurre un error doble incorregible en el banco de registros (`reg_dbe_event`) o en la memoria de instrucciones (`bus_imem_dbe_i`), o bien una segunda excepción estando ya dentro del manejador (`trap_active == 1`, incluyendo el `ebreak` final de `trap_halt()`), la CPU transiciona directamente a `cpu_state_trap` sin sobrescribir `trap_epc` ni `trap_cause`.
     - En [`soc.v`](../rtl/top/soc.v), `dmem` y `leds` permanecen accesibles durante la ejecución del *Soft-Trap* (`trap_active == 1, cpu_trap == 0`) para permitir el uso de la pila en `DMEM` y la señalización del código de error en `REG_LEDS`, bloqueando escrituras únicamente al alcanzar `cpu_trap == 1`.
   - **Instrucción `mret` (`32'h3020_0073`):** decodificada en un ciclo en `cpu_state_ld_rs1` (incluyendo `is_rdtrap` e `instr_mret` en `reg_instr_no_rs1` para evitar falsos *traps* por `DBE` especulativo en `rs1`), limpia `trap_active <= 1'b0` y salta a `(trap_epc + 32'd4) & 32'hffff_fffe`.

2. **Vector de excepción en ensamblador y rutina C bare-metal ([`crt0.S`](../sw/boot/crt0.S), [`io.h`](../sw/common/io.h), [`counter/main.c`](../sw/apps/counter/main.c)):**
   - **[`crt0.S`](../sw/boot/crt0.S):** salto `j _reset_init` en `0x0000_0000` alineado con `nop` hasta `.org 0x00000010` (`_trap_vector`). Reserva un marco de pila de 64 bytes en `DMEM` para salvar los 16 registros *caller-saved* de la ABI RISC-V (`ra`, `t0..t6`, `a0..a7`), llama a `jal ra, trap_handler`, restaura el contexto si retorna y ejecuta `mret`. Incluye un símbolo débil `.weak trap_handler` (`ebreak`) para aplicaciones de benchmark sin manejador propio (`fi_bench`).
   - **[`io.h`](../sw/common/io.h) y [`counter/main.c`](../sw/apps/counter/main.c):** helpers `trap_read_epc()`, `trap_read_cause()` y `trap_halt()`, más implementación de `trap_handler()` en C (`counter.elf`: `1388` B `.text`, `4` B `.data`, `8` B `.bss`), que escribe `REG_LEDS = 0x7000 | cause`, vuelca por UART `CAUSE`, `EPC` y los 8 contadores de diagnóstico (`PC`, `CTRL`, `SBU`, `DBU`, `ISBU`, `IDBU`, `DSBU`, `DDBU`), retornando vía `mret` ante `TRAP_CAUSE_BREAK` o ejecutando `trap_halt()` ante fallos críticos.

### Verificación en simulación y campaña estadística
- **Lint (`make lint`):** `0` errores y `0` avisos en `soc` y `soc_fi_top` (`Verilator 5.054`).
- **Banco integral [`tb_soc.v`](../tb/tb_soc.v) (`SIM=verilator` y `SIM=iverilog` de 4 estados):**
  - Superadas todas las pruebas de TMR (`PC=3, CTRL=4`), ECC recuperable (`SBU=3, ISBU=2, DSBU=2`), filtro especulativo `rs2` y *Hard-Trap* en `cpuregs DBE` e `IMEM DBE`.
  - Nuevas pruebas de extremo a extremo del *Soft-Trap Handler*:
    - `CAUSE_BREAK` (`4'd2`): captura en `0x0000_0010`, señalización `LEDs = 0x7002`, impresión UART `[HPicoRV32 TRAP] CAUSE=00000002 EPC=00000408 | PC=00000003 CTRL=00000004 SBU=00000003 DBU=00000000 ISBU=00000002 IDBU=00000000 DSBU=00000002 DDBU=00000000`, retorno con `mret` a `0x0000_040C` y continuación limpia de `main()`.
    - `CAUSE_DMEM_DBE` (`4'd5`), `CAUSE_HARV_WX` (`4'd4`, tanto en *fetch* desde `DMEM` `0x0000_2000` como en escritura a `IMEM` `0x0000_0000`), `CAUSE_ILLINSN` (`4'd1`, con volcado UART completo y escalado a `cpu_state_trap`) y `CAUSE_MISALIGN` (`4'd3`, bloqueo de `mem_valid` y `LEDs = 0x7003`).
- **Campaña estadística [`tb_fault_campaign.v`](../tb/tb_fault_campaign.v) (`N = 1000`):** `1000/1000` (`100.0 %`) `Match`, `0` `SDC` y `0` `Hang` en los 4 perfiles protegidos (`1-SEU` / `10-SEU` × `CPU` / `ALL`) y `4/4` pruebas fatales de Etapa 2 superadas sin regresiones.

### Métricas de implementación Post-Route en `openXC7` (`xc7a100tcsg324-1` @ 100 MHz, `FI=0`)

| Recurso / Métrica | Pre-Soft-Trap (`FI=0`) | Con Soft-Trap + `0xCC4/0xCC5` (`FI=0`) | Delta |
| --- | ---: | ---: | ---: |
| **Yosys Logic LUTs (`LUT2`–`LUT6`)** | `2617` | `2684` (`498 LUT2`, `542 LUT3`, `415 LUT4`, `988 LUT5`, `241 LUT6`) | `+67` (`+2.56 %`) |
| **Post-route `SLICE_LUTX` (`nextpnr`)** | `3922 / 126800` (`3 %`) | `4055 / 126800` (`3 %`) | `+133` |
| **LUTRAM (`RAM32M` / `cpuregs`)** | `14` | `14` | **`0`** |
| **Flip-Flops (`SLICE_FFX`)** | `1360` (`1349 FDRE` + `11 FDSE`) | `1401 / 126800` (`1 %` · `1390 FDRE` + `11 FDSE`, `0` latches) | **`+41`** (`+3.01 %`) |
| **Block RAM (`RAMB18E1`)** | `10 / 270` (`5` eq. `RAMB36`) | `10 / 270` (`3 %` · `5` eq. `RAMB36`) | **`0`** |
| **Carry Chains (`CARRY4`)** | `178 / 15850` | `186 / 15850` (`1 %` · `184` Yosys) | `+8` |
| **$F_{\max}$ (`u_core.clk` @ 100 MHz)** | `106.97 MHz` (`PASS`, `+652 ps`) | **`108.44 MHz`** (`PASS`, `+778 ps`, camino crítico `9.22 ns`) | **`+1.47 MHz`** |

---

## [2026-11-25] — Emisor UART hardware para *Hard-Trap* y verificación SBE/DBE (`uart_fatal_tx`)

### Objetivo
Garantizar y verificar automáticamente en simulación que los errores de 1 bit (**SBE**) en `cpuregs`, `IMEM` y `DMEM` nunca detienen ni interrumpen la ejecución de la aplicación, y dotar al SoC de un mecanismo de diagnóstico por **UART** puramente hardware para los errores incorregibles (**DBE** en `IMEM`/`cpuregs`, doble fallo real en el manejador o `.weak trap_handler`) que entran directamente en *Hard-Trap* (`cpu_state_trap`).

### Cambios implementados
- **Nuevo módulo [`uart_fatal_tx.v`](../rtl/periph/uart_fatal_tx.v):** FSM mínima de 2 estados (`S_IDLE`/`S_SEND`, 45 flip-flops, Verilog-2001 puro) con prefijo personalizable por parámetro (`PREFIX_LEN` / `PREFIX_STR`, saltando relleno `8'h00`) que emite `\r\n<PREFIJO>CAUSE=0000000X EPC=YYYYYYYY\r\n` sin crear lazos combinacionales con `simpleuart.reg_dat_wait`.
- **Núcleo [`picorv32.v`](../rtl/core/picorv32.v) y constantes en [`io.h`](../sw/common/io.h):**
  - Nuevas causas fatales: `6 = TRAP_CAUSE_IMEM_DBE` (`EPC = mem_addr`), `7 = TRAP_CAUSE_REG_DBE` (`EPC = reg_pc`) y `8 = TRAP_CAUSE_DOUBLE` (segunda excepción real dentro de `trap_active == 1`), preservando causa/EPC originales en el `ebreak` de `trap_halt()`.
  - Nuevas salidas registradas de diagnóstico hacia el SoC: `trap_active_o`, `trap_cause_o`, `trap_epc_o`, `hard_trap_pulse_o` y `hard_trap_force_o`.
- **Integración en [`soc.v`](../rtl/top/soc.v):**
  - Instanciación de `simpleuart #(.DEFAULT_DIV(868))` (115200 baudios @ 100 MHz desde el ciclo 0, válido incluso ante fallos durante `crt0.S`) y `uart_fatal_tx` parametrizado desde el *top-level* (`FATAL_MSG_PREFIX`).
  - Flip-flop `trap_uart_logged_r` para evitar duplicar mensajes cuando `trap_handler()` en C ya escribió en la UART antes de `trap_halt()`, cubriendo a la vez el `.weak trap_handler` de `crt0.S` sin alterar `leds` en *Hard-Trap*.
- **Banco integral [`tb_soc.v`](../tb/tb_soc.v):**
  - Captura de líneas UART (`wait_uart_diag`) y verificación automática de prefijo + `EPC` en 8 dígitos hex.
  - Comprobación explícita de no-parada tras SBE (`check_app_alive_after_sbe`, confirmando progreso en LEDs sin *trap* ni disparo de `u_fatal_tx`).
  - Verificación de mensajes UART y parada controlada en `REG_DBE` (`CAUSE=7`), `IMEM_DBE` (`CAUSE=6`), `DMEM_DBE` (`CAUSE=5` desde C sin duplicado hardware) y nueva prueba de doble fallo real en el manejador (`CAUSE=8`).

### Verificación en simulación
- **Icarus Verilog (`make sim SIM_FAST=1`, `-g2001`):** PASS completo (`98.92 ms` simulados): `SBE` sin parada (`LEDs 0x0003 -> 0x0005`), `[HPicoRV32 FATAL] CAUSE=00000007 EPC=00000330`, `CAUSE=00000006 EPC=00000000`, `[HPicoRV32 TRAP] CAUSE=00000005 EPC=000002CC` (sin duplicado), Harvard `W^X`, `ILLINSN`, `MISALIGN` y `CAUSE=00000008 EPC=000001B4`.
- **Verilator (`make sim SIM=verilator SIM_FAST=1`, v5.036):** PASS completo idéntico al ciclo (`98.92 ms`).
- **Pendiente:** síntesis/implementación *post-route* (Vivado / openXC7) y prueba en placa Nexys A7-100T.

---

## [2026-12-03] — Campañas ligeras `1-SEU` (CPU + IMEM/DMEM) y matriz de ablación en Vivado XSim (`feature/fi-xsim`)

### Objetivo
Construir un flujo ligero, autocontenido y reproducible de inyección externa de fallos **`1-SEU`** en **Vivado XSim v2025.2** (sin *hooks* FI en el RTL, sin *workers* paralelos ni *sharding*) que amplíe la evaluación más allá de la CPU para incluir las memorias físicas **IMEM y DMEM completas** (`2048` palabras cada una), incorporando métricas temporales de detección, *scrubbing* y simulación junto con soporte configurable de ECC en memoria para ejecutar la matriz completa de ablación `(TMR, ECC) ∈ {(0,0), (1,0), (0,1), (1,1)}`.

### Cambios implementados
- **Parametrización de ECC en memorias (`main` → `feature/fi-sim` → `feature/fi-xsim`):**
  - [`bram_ecc.v`](../rtl/mem/bram_ecc.v) y [`soc.v`](../rtl/top/soc.v): nuevo parámetro `ENABLE_MEM_ECC` (por defecto igual a `ENABLE_REG_ECC`) para alternar entre BRAM de `39` bits con Hsiao SEC-DED + `ST_SCRUB`/RMW (`ECC=1`) y BRAM plana de `32` bits con `BYTE_WRITE` (`ECC=0`), junto con soporte `ECC=0|1` en [`Makefile`](../Makefile), [`sw/Makefile`](../sw/Makefile) y [`tb_fi_soc.v`](../tb/tb_fi_soc.v).
  - [`gen_targets.py`](../scripts/fi/gen_targets.py): ajuste del catálogo de bits `CPU_SOC` cuando `ECC=0` (`1867`, `2089`, `2453` y `2675` bits para `(0,0)`, `(1,0)`, `(0,1)` y `(1,1)`).
- **Validación base en XSim ([`test_xsim_base.tcl`](../scripts/fi/xsim/test_xsim_base.tcl)):**
  - Flujo CLI aislado en `build/xsim/` (`xvlog -d VIVADO_MEM_INIT`, sin `VIVADO_ECC_IP` para exponer los 39 bits de `bram_sp`, + `xelab -debug all` + `source -notrace`).
  - Verificación de *Golden Run* con [`vec_sum/main.c`](../sw/apps/vec_sum/main.c) (`SIM_FAST=1`: `warmup=20912`, `cycles=73649`, `UART="RES=F0D67979"`), `restart` determinista e inyección no bloqueante `inject_seu` (lectura-XOR-escritura en binario con `get_value`/`set_value -radix bin`) sobre FF TMR (`reg_pc_r0`), `cpuregs` (`39b`), `IMEM` (`39b`, `+1` ciclo `ST_SCRUB`) y `DMEM` (`39b`, `+1` ciclo `ST_SCRUB`).
- **Motor de campaña y lanzador de ablación ([`run_xsim_fi.tcl`](../scripts/fi/xsim/run_xsim_fi.tcl), [`run_campaing.py`](../scripts/fi/xsim/run_campaing.py)):**
  - Bucle de `N = 100` corridas en 1 hilo (`seed = 42`), sorteo independiente `1/3` entre `CPU_SOC` (`.tsv`), `IMEM` (`2048×32/39b`) y `DMEM` (`2048×32/39b`) en ventana `[20912, 73649)`.
  - Taxonomía única de **Travessini (5 categorías)** con **criterio físico uniforme** (`regs_phys_match` y `mem_clean`: un bit sin leer ni *scrubbear* en `cpuregs`/IMEM/DMEM cuenta como `Latent`).
  - Exportación a CSV (`21` columnas) con las **4 métricas temporales**: `wall_ms`, `delta_cycles`, `detect_latency` (condición `add_condition` de 1 disparo sobre los 8 pulsos HW `tmr_*_err`, `reg_*_event`, `imem_*`, `dmem_*`) y `trap_latency`.
- **Documentación gráfica:** diagrama de arquitectura del sistema de campañas en [`docs/arch/xsim-fi-campaign.drawio`](./arch/xsim-fi-campaign.drawio).

### Resultados de la matriz de ablación en Vivado XSim (`N = 100` por caso, `seed = 42`, `400` corridas)

| Config `(TMR, ECC)` | `CPU_SOC` / Mem | `No_Effect` | `Latent` | `Wrong_Result` | `Timed_Out` | `Exc.` | **Dañinos** | `wall_ms` avg | `delta_cycles` (`done=1`) | `detect_latency` avg (`n`) | Tiempo total |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | ---: | ---: | ---: | ---: |
| **`(0, 0)` Base** | `1867` / `2048×32b` | `15 (15.0%)` | `77 (77.0%)` | `7 (7.0%)` | `1 (1.0%)` | `0` | **`8 (8.0%)`** | `1518.3 ms` | `+0.01` (`n=99`) | `—` (`n=0`) | `153.36 s` |
| **`(1, 0)` Solo TMR** | `2089` / `2048×32b` | `16 (16.0%)` | `74 (74.0%)` | `8 (8.0%)` | `2 (2.0%)` | `0` | **`10 (10.0%)`** | `1645.0 ms` | `+0.61` (`n=98`) | `0.0 cyc` (`n=2`) | `166.05 s` |
| **`(0, 1)` Solo ECC** | `2453` / `2048×39b` | `27 (27.0%)` | `71 (71.0%)` | `2 (2.0%)` | `0 (0.0%)` | `0` | **`2 (2.0%)`** | `1582.0 ms` | `-10.12` (`n=100`) | `4044.4 cyc` (`n=11`) | `159.79 s` |
| **`(1, 1)` Completo** | `2675` / `2048×39b` | `28 (28.0%)` | `72 (72.0%)` | `0 (0.0%)` | `0 (0.0%)` | `0` | **`0 (0.0%)`** | `1715.8 ms` | `+0.06` (`n=100`) | `11144.9 cyc` (`n=14`) | `173.33 s` |

### Hallazgos clave y conclusiones
- **Comparativa pareada en memorias (`IMEM=42`, `DMEM=34`):** gracias a `seed=42`, los **`6/6` SEUs sobre palabras activas** (`2` IMEM + `4` DMEM) produjeron fallos críticos sin ECC (`5 Wrong_Result` + `1 Timed_Out`) y se redujeron a **`0/6` fallos** con ECC (`6/6` `scrubbed=1`, coste exacto de `+1` ciclo `ST_SCRUB`).
- **Eficacia del `100 %` en bloques protegidos:** `0` fallos dañinos en TMR (`4/4` `tmr_pc` detectados en `0` ciclos), `cpuregs` con ECC (`11/11` lecturas reparadas vía `reg_sbe`, `+0` ciclos) y BRAM con ECC (`12/12` lecturas activas). Los fallos residuales en `(0,1)` (`uart.cfg_divider` con `-1018` ciclos y `cpu.reg_op1`) y los extra de `(1,0)` (`uart.cfg_divider` `Timed_Out`, `cpu.mem_rdata_q` y `cpuregs` sin ECC) recaen exclusivamente en lógica sin proteger (la diferencia `2` vs. `4` en `CPU_SOC` entre `(0,0)` y `(1,0)` refleja la varianza muestral de `n = 24` y el desplazamiento de índices al crecer el TSV).
- **Latencias y dominancia de `Latent` (`71–77 %`):** en `(1,1)`, `55` de los `72` `Latent` (`76.4 %`) corresponden a BRAM vacía (`vec_sum` ocupa `166/2048 = 8.1 %` de IMEM y `~904/2048 = 44.1 %` de DMEM), `10` a palabras ya leídas/código muerto y `7` a `cpuregs` sin usar. El contraste entre **TMR instantáneo (`0` ciclos)** y **ECC reactivo por demanda** (`4,325.5` ciclos medios en IMEM, `8,371.5` en DMEM y hasta `42,065` en `cpuregs`) motiva como trabajo futuro un ***background scrubber* hardware con TMR selectivo en su FSM** para evitar la acumulación temporal de SBEs hacia `DBE` en misiones espaciales largas.
- **Verificación ejecutada:** campañas completas `4 × 100` en Vivado XSim v2025.2 (`652.53 s` totales, `+13.0 %` en `wall_ms` de `(0,0)` a `(1,1)`, `trap_latency` `n=0`).
- **Pendiente:** commit de [`docs/logbook.md`](./logbook.md) y [`docs/arch/xsim-fi-campaign.drawio`](./arch/xsim-fi-campaign.drawio), síntesis/placa tras `ENABLE_MEM_ECC` y eventual fusión de `feature/fi-xsim` cuando el usuario lo indique.

---

## [2026-12-09] — Prioridades P0 y P1 en XSim: ventana activa de memoria (`.elf` + pila real), perfilado de `cpuregs` y métricas temporales (`feature/fi-xsim`)

### Objetivo
Responder a las prioridades **P0** y **P1** planteadas para la campaña de inyección en Vivado XSim: (P0) acotar el muestreo en IMEM/DMEM a las palabras realmente utilizadas por cada aplicación (secciones `ALLOC` del `.elf` más el uso dinámico real de pila `sp_min.._estack`) manteniendo comparabilidad A/B frente a BRAM completa, y (P1) instrumentar los tiempos *wall-clock* y de reloj RTL (`t_ej`, `t_ej_faulty`, desglose `t_pre_inj`/`t_inj`/`t_post_inj` y `overhead`) como línea base para los *checkpoints* (P2).

### Cambios implementados
- **Extractor automático de rangos ELF ([`gen_mem_ranges.py`](../scripts/fi/gen_mem_ranges.py)):** parsea `riscv64-unknown-elf-objdump -h` filtrando secciones `ALLOC` con tamaño `> 0` (`.text`, `.rodata*`, `.data`, `.bss`) y las mapea por VMA a índices de palabra inclusivos en IMEM y DMEM (`mem_ranges_<app>.tsv`), con geometría parametrizable (`--imem-words`, `--dmem-base`, `--dmem-words`) de cara a *benchmarks* mayores como CoreMark.
- **Monitores pasivos en Golden Run ([`tb_fi_soc.v`](../tb/tb_fi_soc.v)):** registro síncrono `sp_min` sobre `uut.cpu.cpuregs[2][31:0]` (corte sistemático válido en `ECC=0/1`, acotado a `warmup_done && !done_flag` y `[DMEM_BASE..DMEM_END)`) para medir el uso real de pila sin coste de simulación, y máscara `reg_used_mask[31:0]` (`cpuregs_cpu_wen`, `reg_uses_rs1`, `reg_uses_rs2`) solo para perfilado de ocupación arquitectónica de `x1..x31`.
- **Orquestador y motor XSim ([`run_campaing.py`](../scripts/fi/xsim/run_campaing.py), [`run_xsim_fi.tcl`](../scripts/fi/xsim/run_xsim_fi.tcl)):**
  - Flag `--mem-scope active|full` (por defecto `active`) con deduplicación en listas planas ordenadas para muestreo uniforme sobre secciones estáticas y pila dinámica.
  - Cronometraje en microsegundos (`[clock microseconds]`) de `t_ej` (Golden Run), `t_pre_inj`, `t_inj` (Tcl puro), `t_post_inj`, `t_ej_faulty` y `overhead = t_ej_faulty - t_ej`, exportados en CSV de `28` columnas (`golden_us`, `t_pre_inj_us`, `t_inj_us`, `t_post_inj_us`, `t_ej_faulty_us`, `golden_cycles`, `overhead_us`) y resumidos en la tabla final (`t_ej(ms)` vs. `t_flt(ms)`).
  - Revisión y limpieza final: corrección de línea duplicada al escribir filas del CSV de `28` columnas en `run_xsim_fi.tcl`, eliminación de contadores duplicados y documentación de los 4 archivos modificados.

### Resultados A/B en Vivado XSim (`vec_sum`, `N = 100` por caso, `seed = 42`, `800` corridas)
Ventana activa medida en `vec_sum`: **IMEM `167/2048` (`8.2 %`, `[0..166]`)**, **DMEM `904/2048` (`44.1 %`: `.bss [0..899]` + pila real `[2044..2047]`, `sp_min = 0x00003ff0`, `16 B`)** y **`cpuregs` activos `9/31` (`29.0 %`, `mask = 0x0001fd02`)**.

| Config `(TMR, ECC)` | Modo | `No_Effect` | `Latent` | `Wrong_Res` | `Timed_Out` | `Exc.` | **Dañinos** | Scrubbed BRAM | `t_ej` (ms) | `t_faulty` avg (ms) |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | ---: | ---: |
| **`(0, 0)`** | `full` | `15 %` | `77 %` | `7 %` | `1 %` | `0 %` | **`8 %`** | `0` | `1482.9` | `1588.7` |
| **`(0, 0)`** | `active` | `16 %` | `58 %` | `19 %` | `2 %` | `5 %` | **`26 %`** | `0` | `1433.5` | `1539.0` |
| **`(1, 0)`** | `active` | `17 %` | `55 %` | `20 %` | `3 %` | `5 %` | **`28 %`** | `0` | `1562.1` | `1660.7` |
| **`(0, 1)`** | `active` | `47 %` | `51 %` | `2 %` | `0 %` | `0 %` | **`2 %`** | `25` (`12+13`) | `1495.8` | `1651.7` |
| **`(1, 1)`** | `full` | `28 %` | `72 %` | `0 %` | `0 %` | `0 %` | **`0 %`** | `6` (`2+4`) | `1622.3` | `1700.6` |
| **`(1, 1)`** | `active` | **`48 %`** | **`52 %`** | **`0 %`** | **`0 %`** | **`0 %`** | **`0 %`** | **`25` (`12+13`)** | `1740.3` | `1750.1` |

### Hallazgos clave y conclusiones
- **Validación P0 (`100 %` en ventana activa):** en `ablation_active`, `42/42` impactos de IMEM cayeron en `[0..155] ⊂ [0..166]` y `34/34` de DMEM en `[86..875] ⊂ [0..899] ∪ [2044..2047]`, manteniendo idénticas las `24` corridas de `CPU_SOC` respecto a `full`. Acotar la memoria triplica la exposición real en el diseño sin proteger (`8 % → 26 %` dañinos) y multiplica por `4.2×` los saneamientos ECC efectivos (`6 → 25`), con **`0 %` de fallos dañinos** en `(1,1)`.
- **Anatomía del `52 %` de `Latent` residual en `(1,1) active`:** ya sin sesgo de BRAM vacía, los `52` latentes se reparten en `30` de IMEM (`12` en `_trap_vector`, `3` en `_start`, `7` en `_reset_init` y `8` en código frío/ya pasado), `15` de DMEM (`15/15` inyectados tras la última lectura del elemento) y `7` de `CPU_SOC` (`7/7` en registros `cpuregs` inactivos con bit `0` en `0x0001fd02`). Que `_trap_vector` acumule el `23 %` de todos los latentes refuerza la motivación de estudiar un *background scrubber* hardware en ciclos ociosos de `bram_ecc.v`.
- **Línea base P1 para *checkpoints* (P2):** en `(1,1) active`, `t_pre_inj` consume **`1063.8 ms` medios (`60.8 %` de cada corrida)** frente a solo **`1.62 ms` (`< 0.1 %`)** de `t_inj` puro en Tcl y `684.7 ms` de `t_post_inj`, confirmando que re-simular desde ciclo `0` hasta `inj_cycle` es el cuello de botella dominante.
- **Verificación ejecutada:** campañas A/B `2 × 4 × 100` en Vivado XSim v2025.2 (`linux-workstation`), más `make lint` (`Verilator 5.054`), `iverilog -g2001`, `py_compile` y verificación de `28` columnas CSV/`info complete` tras la limpieza final.
- **Pendiente:** prueba corta en XSim tras el fix del CSV de `28` columnas, commit de esta ronda en `feature/fi-xsim`, e implementación de **P2 (*checkpoints/snapshots*)** y **P3 (CoreMark)**.

---

## [2026-12-09] — Prioridad P2 en XSim: *snapshots* RTL completos, *checkpoints* en N tramos y validación bit a bit (`feature/fi-xsim`)

### Objetivo
Implementar en **Vivado XSim v2025.2** (sin soporte nativo de *checkpoint/restore* como Questa ni modificaciones en `rtl/`) un mecanismo completo de guardado y restauración del estado secuencial del SoC (**P2.1**), integrarlo en el orquestador de campañas dividiendo la ventana activa en `2` mitades o `N` tramos (**P2.2**) para ahorrar la re-simulación previa a `inj_cycle`, validar equivalencia **bit a bit** frente a ejecuciones desde ciclo `0` con al menos `10` casos de prueba y habilitar el versionado de resultados en `results/` en [`.gitignore`](../.gitignore).

### Cambios implementados
- **Versionado de resultados ([`.gitignore`](../.gitignore)):** adición de la excepción `!results/**/*.log` manteniendo `build/` (y los *snapshots* temporales en `build/xsim/snaps/`) fuera del repositorio y a salvo de `make clean`.
- ***Snapshots* RTL completos y autotest ([`tb_fi_soc.v`](../tb/tb_fi_soc.v)):**
  - Volcado y restauración de memorias (`IMEM`, `DMEM`, `cpuregs` de `39b`/`32b` vía `$writememh`/`$readmemh`) y de todos los flip-flops escalares del SoC mediante la X-macro única `SNAP_FF_LIST` en binario 4-estados (`%b`, preservando `0/1/x/z` bit a bit): réplicas TMR, datapath/ALU (`alu_out_q`), interfaz de memoria, decodificador completo (incluidos `instr_getq..instr_timer`), CSRs/traps, controladores BRAM junto con el registro síncrono de salida `u_bram.rdata`, `simpleuart`, `uart_fatal_tx` y estado del *testbench* (`cycle_cnt`, `warmup_*`, `trap_cycle`, `sp_min`, `reg_used_mask` y receptor UART con `uart_bytes` en `16 × 32b`).
  - Puertos de disparo `snap_slot`, `snap_save_trig`, `snap_load_trig` y `snap_ok` controlados desde Tcl en fase exacta (`t = 57..58 ns`), corrección de la *race condition* del *reset* inicial liberando `resetn = 1'b1` tras `@(negedge clk)` (`t = 50 ns`) en lugar de sobre `@(posedge clk)`, y autotest integrado `+TEST_SNAP=1`.
- **Orquestación de *checkpoints* en `N` tramos ([`run_xsim_fi.tcl`](../scripts/fi/xsim/run_xsim_fi.tcl), [`run_campaing.py`](../scripts/fi/xsim/run_campaing.py)):**
  - Parámetros `FI_CHECKPOINTS` / `--checkpoints` (`0/1` = desactivado desde ciclo `0`, `2` = corte en `C/2`, `N` = `N` tramos con `N-1` *snapshots*), generando todos los *snapshots* limpios en una sola pasada continua tras el *Golden Run* (`t_snap_gen`) y cargando en cada corrida el *slot* más cercano `≤ inj_cycle` (`setup_stop_triggers` armado tras restaurar).
  - Ampliación del CSV a `29` columnas añadiendo `snap_slot` (`-1` si arranca desde `0`, `0..N-2` si usa *snapshot*) y reporte en consola de `t_snap_gen`.
- **Validador automatizado ([`validate_checkpoints.py`](../scripts/fi/xsim/validate_checkpoints.py)):** ejecuta campañas pareadas `--checkpoints 0` vs. `--checkpoints K` con la misma semilla y comprueba coincidencia exacta en las `16` columnas deterministas del CSV, exigiendo `≥ 10` casos desde *snapshot*.

### Resultados de validación (P2.1 en Icarus y P2.2 en Vivado XSim)
- **Autotest unitario `+TEST_SNAP=1` (`vec_sum`, `SIM_FAST=1`, `TMR=1`, `ECC=1`, Icarus Verilog):** **`PASS`** (`0` diferencias bit a bit en `> 81,000` bits tras borrar a `0` `IMEM`, `DMEM` y `cpuregs` antes de cargar en `C/2 = 47281`): `warmup=20912`, `cycle_cnt=73650`, `cpu_count_cycle=73587`, `reg_pc`, `UART`, `sp_min`, `reg_used_mask`, `31 × 39b cpuregs` y `2048 × 39b DMEM` idénticos.
- **Validación bit a bit en Vivado XSim v2025.2 (`validate_checkpoints.py --runs 25 --seed 42 --configs 1,1 0,0 --checkpoints 2`, `mem=active`, corte `C/2 = 47280`):**

| Config `(TMR, ECC)` | Casos desde *snapshot* | Diffs bit a bit | `t_snap_gen` | `t_faulty` 2ª mitad (`Base -> Ckpt`) | `t_faulty` global (`N=25`) | `overhead` medio | Tiempo total (`Base -> Ckpt`) |
| :---: | :---: | :---: | ---: | :---: | :---: | ---: | :---: |
| **`(1, 1)` Completo** | **`12 / 12`** (`CPU_SOC`, `IMEM`, `DMEM`) | **`0`** | `1270.8 ms` | `1991.9 -> 820.2 ms` (**`2.43×`**) | `1997.4 -> 1432.9 ms` (**`1.39×`**) | `-420.6 ms` | `52.14 s -> 39.26 s` |
| **`(0, 0)` Base** | **`12 / 12`** (`Wrong_Result`, `Exception`, etc.) | **`0`** | `1057.4 ms` | `1596.5 -> 644.9 ms` (**`2.48×`**) | `1651.0 -> 1189.5 ms` (**`1.39×`**) | `-312.8 ms` | `43.19 s -> 32.60 s` |

### Hallazgos clave y conclusiones
- **Cierre de equivalencia en 4 estados:** liberar `resetn` sobre `@(posedge clk)` provocaba una carrera de `1` ciclo entre `soc.reset_cnt` y `tb.cycle_cnt` (`warmup=20911` vs `20912`), eliminada al esperar a `@(negedge clk)` (`t = 50 ns`). La captura de `u_bram.rdata`, `alu_out_q`, `instr_getq..instr_timer` y `sp_min`/`reg_used_mask` garantizó coincidencia exacta incluso en eventos de `imem_sbe`, `dmem_sbe`, `Wrong_Result` y `Exception` (`trap_latency = 4532`, `delta_cycles = -19532` en `(0,0)`).
- **Ganancia real de rendimiento:** las corridas iniciadas desde `C/2` reducen su tiempo en un **`59–60 %`** (`2.43–2.48×` más rápidas), llevando el `overhead` medio respecto al *Golden Run* a valores negativos (`-420.6 ms` y `-312.8 ms`), con un coste fijo `t_snap_gen` de `~1.06–1.27 s` amortizable a `~11–13 ms`/corrida en campañas de `N = 100`.
- **Verificación ejecutada:** `+TEST_SNAP=1` en `iverilog -g2001`, prueba `N=5` y validación pareada `validate_checkpoints.py` (`2 × 25` corridas en `(1,1)` y `(0,0)`) en Vivado XSim v2025.2 (`linux-workstation`), más `make lint`, compilación Python y comprobación de `29` columnas CSV tras el pulido final de comentarios.
- **Pendiente:** commit de documentación y `logbook.md` en `feature/fi-xsim`, campaña oficial `N = 100` en `results/`, prueba con `N > 2` tramos (`--checkpoints 4`) y **P3 (CoreMark)**.

---

## [2026-12-10] — Prioridad P3: Port de CoreMark, parametrización IMEM 32 KB, validación `K=2/8` y campaña `4 × 100` en XSim (`main` + `feature/fi-sim`)

### Objetivo
Portar el *benchmark* estándar **CoreMark** (EEMBC, RV32I bare-metal) sobre **HPicoRV32**, parametrizar de extremo a extremo la memoria Harvard hasta **`IMEM = 32 KB`** (`8192 × 39` b) y **`DMEM = 8 KB`** (`2048 × 39` b), validar la equivalencia bit a bit de los *checkpoints* (`K = 2` y `K = 8`) en una carga `~70×` más larga que `vec_sum`, ejecutar la matriz de ablación `4 × 100` (`--mem-scope active`) en Vivado XSim v2025.2 y consolidar la comparativa frente a `vec_sum` y la evolución de recursos FPGA.

### Cambios implementados
- **Submódulo CoreMark y *port* bare-metal ([`sw/apps/coremark/`](../sw/apps/coremark/), integrado en `main` vía `8ff1222`):**
  - Integración de `external/coremark` como submódulo Git de solo lectura y creación de [`core_portme.h`](../sw/apps/coremark/core_portme.h), [`core_portme.c`](../sw/apps/coremark/core_portme.c) y `app.mk` (`MEM_STATIC`, `HAS_FLOAT=0`, `SEED_VOLATILE`, `MAIN_HAS_NOARGC=1`).
  - **Oráculo UART determinista (`SIM_FAST=1`, `ITERATIONS=1`):** firma fija de `39 B` (`CM E=0000 L=E714 M=1FD7 S=8E3A F=E714`) con `UART_DIV=14` y protocolo de handshake con [`tb_fi_soc.v`](../tb/tb_fi_soc.v) (`REG_LEDS = 0x0001` -> `0x7FFF`). En modo placa (`SIM_FAST=0`) mantiene `ee_printf()` completo y medida real mediante `rdcycle` de 32 bits (`EE_TICKS_PER_SEC = 100000000`).
  - **Corrección anti-falsos-`Latent` (`5aaa48a` en [`core_portme.c`](../sw/apps/coremark/core_portme.c)):** `barebones_clock()` devuelve `0u` bajo `#ifdef SIM_FAST` para evitar que el `+1` ciclo de `ST_SCRUB` en BRAM ECC modifique `total_time` en `cpuregs` y dispare falsos `Latent` en `regs_phys_match` tras un `SBE` saneado.
- **Parametrización de memoria e infraestructura FI/XSim:**
  - Ampliación de la configuración por defecto a `IMEM_WORDS = 8192` (`32 KB`: `0x0000_0000–0x0000_7FFF`) y `DMEM_WORDS = 2048` (`8 KB`: `0x0000_8000–0x0000_9FFF`) en [`Makefile`](../Makefile), [`sw/Makefile`](../sw/Makefile), [`sections.ld`](../sw/boot/sections.ld) y [`soc.v`](../rtl/top/soc.v).
  - Propagación de `DEF_IMEM_WORDS`/`DEF_DMEM_WORDS` en [`tb_fi_soc.v`](../tb/tb_fi_soc.v), cálculo dinámico del ancho de `addr_q` (`13` b en IMEM, `11` b en DMEM) en [`gen_targets.py`](../scripts/fi/gen_targets.py), y parametrización de `--imem-words`, `--dmem-words` y `--golden-max-us` (`100000 us`) en [`run_xsim_fi.tcl`](../scripts/fi/xsim/run_xsim_fi.tcl), [`run_campaing.py`](../scripts/fi/xsim/run_campaing.py) y [`validate_checkpoints.py`](../scripts/fi/xsim/validate_checkpoints.py) (añadiendo `--reuse-base`, `-o/--out-dir` y resumen de `t_ej`/`t_pre_inj`/`t_post_inj`).

### Validación funcional y comparativa de *checkpoints* (`K = 0` vs. `K = 2` vs. `K = 8`)
- **Perfilado de CoreMark (`SIM_FAST=1`, `ITERATIONS=1`):** `.text + .rodata = 10,140 B` (**`2,535 / 8,192` = `30.9 %` IMEM**), `.data = 24 B` + `.bss = 2,020 B` (`511 w`) + pila dinámica `sp_min = 0x00009df0` (`528 B` = `132 w`) ⇒ **`643 / 2,048` = `31.4 %` DMEM**, y **`cpuregs` activos `29 / 31` (`93.5 %`, `mask = 0xffffffe6`)**.
- **Equivalencia 4-estados en Vivado XSim v2025.2 (`+STANDALONE=1` y `+TEST_SNAP=1`):** `PASS` (`0` diferencias bit a bit) tanto en `(1,1)` (`5,183,465` ciclos = `51.83 ms`, `warmup = 12,149`) como en `(0,0)` (`5,177,877` ciclos = `51.78 ms`); la diferencia de `+5,588` ciclos (`+0.11 %`) corresponde exclusivamente al modo RMW de `2,794` escrituras parciales `sb`/`sh` en [`bram_ecc.v`](../rtl/mem/bram_ecc.v).
- **Validación bit a bit con [`validate_checkpoints.py`](../scripts/fi/xsim/validate_checkpoints.py) (`--app coremark --runs 25 --seed 42 --configs 1,1 0,0`, archivada en [`results/xsim/val_ckpt_coremark/`](../results/xsim/val_ckpt_coremark/ckpt8/validate.log)):**

| Config `(TMR, ECC)` | Modo | Casos *ckpt* | Diffs (`CHECK_COLS`) | `t_snap_gen` | `t_pre_inj` avg | `t_post_inj` avg | `t_ej_faulty` avg | *Speedup* (`t_pre` / global) | Tiempo total (`N=25`) |
| :---: | :---: | :---: | :---: | ---: | ---: | ---: | ---: | :---: | ---: |
| **`(1, 1)`** | `K=0` (Base) | `0 / 25` | `—` | `0 s` | `62.73 s` | `71.06 s` | `133.79 s` | `1.00×` / `1.00×` | `3,478.4 s` (`58.0 min`) |
| **`(1, 1)`** | `K=2` (`C/2`) | `12 / 25` | **`0` (`PASS`)** | `67.14 s` | `31.05 s` | `71.77 s` | `102.83 s` | **`2.02×`** / **`1.30×`** (`1.99×` *ckpt*) | `2,774.8 s` (`46.2 min`, `-20.2 %`) |
| **`(1, 1)`** | **`K=8`** | **`22 / 25`** | **`0` (`PASS`)** | `118.42 s` | **`7.35 s`** | `71.48 s` | **`78.83 s`** | **`8.54×`** / **`1.70×`** (`1.88×` *ckpt*) | **`2,220.4 s` (`37.0 min`, `-36.2 %`)** |
| **`(0, 0)`** | `K=0` (Base) | `0 / 25` | `—` | `0 s` | `51.34 s` | `63.33 s` | `114.67 s` | `1.00×` / `1.00×` | `2,976.2 s` (`49.6 min`) |
| **`(0, 0)`** | `K=2` (`C/2`) | `12 / 25` | **`0` (`PASS`)** | `54.63 s` | `25.44 s` | `64.30 s` | `89.74 s` | **`2.02×`** / **`1.28×`** (`2.03×` *ckpt*) | `2,405.8 s` (`40.1 min`, `-19.2 %`) |
| **`(0, 0)`** | **`K=8`** | **`22 / 25`** | **`0` (`PASS`)** | `97.36 s` | **`6.05 s`** | `64.10 s` | **`70.15 s`** | **`8.49×`** / **`1.63×`** (`1.79×` *ckpt*) | **`1,959.2 s` (`32.7 min`, `-34.2 %`)** |

### Resultados de la matriz de ablación CoreMark (`results/xsim/coremark_active_n100/`, `N = 100`, `seed = 42`, `mem = active`, `K = 8`)
Campaña completa ejecutada en Vivado XSim v2025.2 (`91 / 100` corridas desde *snapshot*, duración total **`31,240.87 s` = `8.68 h`**, frente a `~13.7 h` estimadas sin *checkpoints*):

| Config `(TMR, ECC)` | `No_Effect` | `Latent` | `Wrong_Res` | `Timed_Out` | `Exc.` | **Dañinos** | `CPU_SOC` (`n=24`) | `IMEM` (`n=42`) | `DMEM` (`n=34`) | `Scrub` BRAM | `t_ej` (ms) | `t_snap_gen` (ms) | `t_faulty` avg (ms) | Duración |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | ---: | ---: | ---: | ---: |
| **`(0, 0)` Base** | `23 (23%)` | `43 (43%)` | `15 (15%)` | `8 (8%)` | `11 (11%)` | **`34 (34.0%)`** | `18 / 1 / 5` | `0 / 25 / 17` | `5 / 17 / 12` | `0` | `112,432.8` | `98,739.2` | `68,459.3` | `7,058.27 s` |
| **`(1, 0)` Solo TMR** | `19 (19%)` | `45 (45%)` | `15 (15%)` | `11 (11%)` | `10 (10%)` | **`36 (36.0%)`** | `14 / 3 / 7` | `0 / 25 / 17` | `5 / 17 / 12` | `0` | `120,107.5` | `105,981.1` | `77,829.1` | `8,010.21 s` |
| **`(0, 1)` Solo ECC** | `65 (65%)` | `33 (33%)` | `1 (1%)` | `1 (1%)` | `0 (0%)` | **`2 (2.0%)`** | `22 / 0 / 2` | `21 / 21 / 0` | `22 / 12 / 0` | **`41`** (`21+20`) | `125,819.8` | `114,627.3` | `75,585.7` | `7,800.23 s` |
| **`(1, 1)` Completo** | **`67 (67%)`** | **`33 (33%)`** | **`0 (0%)`** | **`0 (0%)`** | **`0 (0%)`** | **`0 (0.0%)`** | **`24 / 0 / 0`** | **`21 / 21 / 0`** | **`22 / 12 / 0`** | **`41`** (`21+20`) | `132,602.1` | `121,003.6` | `81,173.2` | `8,372.16 s` |

*(En `CPU_SOC`, `IMEM` y `DMEM` cada terna muestra `No_Effect / Latent / Dañinos`; logs completos en [`results/xsim/coremark_active_n100/`](../results/xsim/coremark_active_n100/command.log)).*

#### Comparativa resumida: CoreMark vs. `vec_sum` (`--mem-scope active`, `N = 100`)

| Métrica | `vec_sum` (`K = 0`) | **CoreMark (`K = 8`)** | Diferencia clave |
| :--- | :---: | :---: | :--- |
| **Ventana activa (`IMEM` / `DMEM`)** | `8.2 %` (`167/2048`) / `44.1 %` (`904/2048`) | **`30.9 %` (`2535/8192`) / `31.4 %` (`643/2048`)** | `15.2×` más palabras activas de código |
| **Pila (`sp_min`) y `cpuregs` activos** | `16 B` (`4 w`) · `9 / 31` (`29.0 %`) | **`528 B` (`132 w`) · `29 / 31` (`93.5 %`)** | Exposición casi total del banco `x1..x31` |
| **Dañinos `(0, 0)` → `(1, 0)` → `(0, 1)` → `(1, 1)`** | `26 %` → `28 %` → `2 %` → **`0 %`** | **`34 %` → `36 %` → `2 %` → `0 %`** | Mayor vulnerabilidad sin proteger; mismo `0 %` final |
| **Distribución `(1, 1)` (`No_Effect` / `Latent`)** | `48 %` / `52 %` (`25` *scrubs* BRAM) | **`67 %` / `33 %` (`41` *scrubs* BRAM)** | `0` latentes en `CPU_SOC` (`24/24` `No_Effect`) |

### Tabla de evolución de recursos FPGA (`xc7a100tcsg324-1` @ 100 MHz)

| Recurso / Métrica | Hito 0 Base Vivado (`16 KB` unif.) | Hito 2 Vivado IP (`8+8 KB` ECC) | `openXC7` Soft-Trap (`8+8 KB` ECC) | P3 actual (`IMEM 32 KB + DMEM 8 KB`) |
| --- | ---: | ---: | ---: | :---: |
| **Slice LUTs (Vivado) / `SLICE_LUTX` (`nextpnr`)** | `1114` (`1.76 %`) | `2111` (`3.33 %`) | `4055 / 126800` (`3 %` · `2684` Yosys) | *Pendiente de síntesis* |
| **LUTRAM (`cpuregs`)** | `44` LUTs | `56` LUTs | `14 RAM32M` | *Pendiente de síntesis* |
| **Flip-Flops (FF)** | `703` (`0.55 %`) | `1368` (`1.08 %`) | `1401` (`1 %`) | *Pendiente de síntesis* |
| **Block RAM Tiles (`RAMB36` eq.)** | `4` (`4 RAMB36E1`) | `5` (`4 RAMB36E1` + `2 RAMB18E1`) | `5` eq. (`10 RAMB18E1`) | *Pendiente de síntesis* |
| **WNS Setup / $F_{\max}$** | `+3.531 ns` ($\approx 154.6\text{ MHz}$) | `+0.240 ns` ($\approx 102.5\text{ MHz}$) | `+0.778 ns` (`108.44 MHz`) | *Pendiente de síntesis* |

*(Nota: tras ampliar `IMEM` de `2048 × 39` b a `8192 × 39` b en [`soc.v`](../rtl/top/soc.v), los valores reales post-route de Vivado y `openXC7` quedan pendientes hasta ejecutar `make synth`.)*

### Hallazgos clave y conclusiones
- **Eficacia del `100 %` en memoria activa y protección completa en `(1,1)`:** en comparación pareada, las **`29 / 29`** inyecciones dañinas en memoria de `(0,0)` (`17` IMEM + `12` DMEM) y las **`5 / 5`** de `CPU_SOC` quedaron neutralizadas en `(1,1)` (`67 %` `No_Effect`, `33 %` `Latent` — `21` en IMEM y `12` en DMEM —, **`0 %` dañinos**).
- **Justificación experimental de TMR + ECC:** `(1,0)` mantiene `36 %` de fallos dañinos por exposición de memorias y `cpuregs`, mientras que `(0,1)` deja un `2 %` residual en lógica no protegida por ECC (`run=9` `cpu.reg_pc_r0` `Timed_Out` — corregido en `0` ciclos por `tmr_pc` en `(1,1)` — y `run=73` `uart.cfg_divider` `Wrong_Result`).
- **Latencias HW en `(1,1)` (`n = 55`, media `885,727.8` ciclos):** `tmr_pc` **`0.0` ciclos** (`n = 2`), `reg_sbe` **`12,249.8` ciclos** (`n = 12`, `min=5, max=84,638`), `dmem_sbe` **`1,065,823.1` ciclos** (`n = 20`) e `imem_sbe` **`1,297,694.0` ciclos** (`n = 21`), con `delta_cycles = +0.40` ciclos (`n = 100`) y `trap_latency` `n = 0`.
- **Verificación ejecutada:** compilación `APP=coremark` (`ECC=0/1`), `+STANDALONE=1` y `+TEST_SNAP=1` en Vivado XSim v2025.2, validación pareada `validate_checkpoints.py` (`K=2` y `K=8`, `0` diffs en `(1,1)` y `(0,0)`) y campaña `4 × 100` en `results/xsim/coremark_active_n100/`.
- **Pendiente:** ejecutar síntesis *post-route* con `IMEM = 32 KB` (`make synth` en Vivado y/o `openXC7`) para rellenar la última columna de la tabla de recursos, validar en placa Nexys A7-100T (`SIM_FAST=0`) y confirmar el commit de cierre en `feature/fi-sim`.

---

## [2026-12-13] — Consolidación estadística, análisis de exposición física y escalado de simulación (reunión 14 dic)

### Objetivo
Consolidar los resultados semanales de verificación en Vivado XSim v2025.2 (P0: ventana activa `.elf` + pila real; P1: cronometraje desglosado; P2: *snapshots* y *checkpoints* bit a bit en 4 estados; P3: campaña `4 × 100` en CoreMark con `K = 8` en [`results/xsim/coremark_active_n100/`](../results/xsim/coremark_active_n100/command.log)) incorporando intervalos de confianza de Wilson y cota binomial exacta, post-estratificación por bits físicos activos, cuantificación del riesgo de `DBE` en órbita LEO, balance determinista de ciclos y tiempo *wall-clock*, y techo de escalado (Ley de Amdahl + paralelismo) para la reunión de seguimiento del 14 de diciembre.

### Incertidumbre estadística y ponderación por bits físicos activos (`N = 100`, `seed = 42`)

| Config `(TMR, ECC)` | Dañinos crudo (`1/3`) | IC 95 % Wilson global (`N = 100`) | IC 95 % Wilson por bloque (`CPU_SOC` / `IMEM` / `DMEM`) | Bits físicos activos (`CPU / IMEM / DMEM`) | Dañinos ponderado (bits activos) |
| :---: | :---: | :---: | :---: | :---: | :---: |
| **`(0, 0)` Base** | `34.0 %` (`34/100`) | `[25.46 %, 43.72 %]` | `[9.24 %, 40.47 %]` / `[27.04 %, 55.51 %]` / `[21.49 %, 52.09 %]` | `1.80 % / 78.33 % / 19.87 %` (`103,563` b) | **`39.09 %`** (`±12.06 %`) |
| **`(1, 0)` Solo TMR** | `36.0 %` (`36/100`) | `[27.27 %, 45.76 %]` | `[14.91 %, 49.17 %]` / `[27.04 %, 55.51 %]` / `[21.49 %, 52.09 %]` | `2.01 % / 78.16 % / 19.83 %` (`103,785` b) | **`39.22 %`** (`±12.04 %`) |
| **`(0, 1)` Solo ECC** | `2.0 %` (`2/100`) | `[0.55 %, 7.00 %]` | `[2.32 %, 25.85 %]` / `[0.00 %, 8.38 %]` / `[0.00 %, 10.15 %]` | `1.94 % / 78.22 % / 19.84 %` (`126,397` b) | **`0.16 %`** (`±0.21 %`) |
| **`(1, 1)` Completo** | **`0.0 %`** (`0/100`) | **`[0.00 %, 3.70 %]`** *(unilat. `≤ 2.95 %`)* | **`[0.00 %, 13.80 %]`** / `[0.00 %, 8.38 %]` / `[0.00 %, 10.15 %]` | `2.11 % / 78.08 % / 19.81 %` (`126,619` b) | **`0.00 %`** |

- **Contraste `(1, 0)` vs. `(0, 0)` (`+2.0 pp`):** estadísticamente indistinguible del ruido muestral (`z = 0.296`, IC 95 % de la diferencia `[-11.22 %, +15.22 %]`). En `IMEM` (`n = 42`) y `DMEM` (`n = 34`) ambas configuraciones son `100 %` idénticas; la variación nace exclusivamente en `CPU_SOC` (`n = 24`) al cambiar la longitud del catálogo TSV (`1,867 → 2,089` bits en [`gen_targets.py`](../scripts/fi/gen_targets.py)) y desplazarse los índices sorteados por `rand()`.
- **Reparaciones físicas totales en `(1, 1)` (`55 / 55` detecciones = `100 %`):** las `41` acciones anotadas como `Scrub BRAM` (`21` IMEM + `20` DMEM) corresponden únicamente a memoria porque [`run_xsim_fi.tcl`](../scripts/fi/xsim/run_xsim_fi.tcl#L446-L458) deja `scrubbed = -1` en `CPU_SOC`. Sumando los `12` `reg_sbe` reparados por *auto-scrubbing* oportunista (`cpuregs_scrub1/2`) y los `2` `tmr_pc` reparados por *self-healing*, se alcanzan **`55` reparaciones físicas efectivas** (además de `2` sobrescrituras `sw` limpias en DMEM en `run=8` y `run=52`).

### Exposición a `DBE`, latencias reales (mediana vs. media), polaridad y hallazgos técnicos
- **Distribución asimétrica de `detect_latency` en `(1, 1)`:** `tmr_pc` (`n = 2`) mediana **`0`** / media `0.0 cyc`; `reg_sbe` (`n = 12`) mediana **`519 cyc`** (`5.19 µs` @ `100 MHz`) / media `12,249.8 cyc` (`max = 84,638 cyc`, asimetría `23.6×`); `dmem_sbe` (`n = 20`) mediana **`517,244 cyc`** / media `1,065,823.1 cyc` (`max = 3,938,175`); `imem_sbe` (`n = 21`) mediana **`444,693 cyc`** / media `1,297,694.0 cyc` (`max = 4,596,232`).
- **Residencia física de bits corruptos en `(1, 1)` (`@ 100 MHz`) y anatomía del `33 %` `Latent`:**
  - **`IMEM` (`n = 42`):** residencia media **`21.64 ms`** (`2,163,878 cyc` = `41.7 %` de CoreMark, `max = 97.3 %`). Los `21 / 42` (`50.0 %`) `Latent` responden a una causa **espacial (código frío)**: la mediana de `inj_cycle` es casi igual en `Latent` (`1,996,162`) que en `No_Effect` (`1,957,722`), pero la banda de direcciones `[0..767]` concentra `13 / 19` latentes frente a solo `3 / 11` en `[1536..2534]`.
  - **`DMEM` (`n = 32` medibles):** residencia media **`13.92 ms`** (`1,392,300 cyc` = `26.9 %` de CoreMark, `max = 78.3 %`). Los `12 / 34` `Latent` responden a una causa **temporal (inyección tardía)**: `inj_cycle` medio de `3,247,035` en `Latent` frente a `2,299,479` (`-948 k` ciclos) en `No_Effect`.
- **Proyección Poisson de riesgo `DBE` a `1` año en órbita LEO** (sin barrido sobre `1,495` palabras latentes activas / `10,240` palabras totales de `40 KB` BRAM, frente a *background scrubber*):
  - **LEO tranquila (`10⁻⁷` ups/bit·día):** `0.15 %` (`1,495 w`) / `1.03 %` (`40 KB`) sin *scrubber* $\rightarrow$ `1.97 × 10⁻⁶ %` (barrido cada `1 min`) / `3.29 × 10⁻⁸ %` (cada `1 s`).
  - **LEO polar / SSO (`10⁻⁶` ups/bit·día):** **`13.93 %`** / **`64.22 %`** sin *scrubber* $\rightarrow$ `1.97 × 10⁻⁴ %` (`1 min`) / `3.29 × 10⁻⁶ %` (`1 s`).
  - **LEO severa / SAA fuerte (`10⁻⁵` ups/bit·día):** **`100.00 %`** (`~13.8`–`94.4` DBE/año) sin *scrubber* $\rightarrow$ **`0.0197 %`** (`1 min`) / **`0.00033 %`** (`1 s`).
- **Polaridad de inversión:** `77–79 %` `0 → 1` frente a `21–23 %` `1 → 0` (predominio de ceros en direcciones bajas, registros y `.bss`).
- **Anomalías técnicas explicadas a nivel RTL/TB:**
  1. `run=75` en `(0,1)` y `(1,1)` (`imem.mem[143]`): `scrubbed = 1` con `delta_cycles = 0` porque el saneamiento ocurre a `7,021` ciclos del final y el `+1` ciclo de `ST_SCRUB` queda absorbido por el sondeo sobre `uart_dat_wait`.
  2. `run=95` en `(1,1)` (`cpu.cpuregs[4]`): *auto-scrubbing* oportunista (`cpuregs_scrub1/2`) sobre `x4` (`tp`, inactivo en `0xffffffe6`) sin coste de ciclos, al no restringirse por `reg_uses_rs1/rs2` como sí hace `reg_dbe_event` ([`picorv32.v`](../rtl/core/picorv32.v#L1644-L1665)).
  3. `trap_cause = 0` en `run=1` y `run=44` de `(0,0)` y `(1,0)`: al producirse una violación Harvard `W^X` (`harv_err`), [`soc.v`](../rtl/top/soc.v#L256) activa `trap` vía `harv_fault_r` y `stop_trap` detiene XSim `1` ciclo antes de que `picorv32` muestree `bus_harv_err_i` y registre `TRAP_CAUSE_HARV_WX = 4`.

### Rendimiento exacto del simulador XSim, ahorro real y escalado (`K` y paralelismo)
- **Ahorro exacto determinista de ciclos RTL (`4 × 100`, `K = 8`):** **`2,263,993,779 → 1,455,915,023` ciclos** (**`808,078,756` ciclos netos ahorrados = `-35.69 %` / `1.555×`**), recortando los ciclos pre-inyección un **`87.04 %`** (`949.27 M → 123.05 M`, factor **`7.715×`**).
- **Ahorro *wall-clock* validado cruzadamente:** la estimación por tasa `r_gold` (validada sobre [`results/xsim/val_ckpt_coremark/`](../results/xsim/val_ckpt_coremark/ckpt8/validate.log) `N = 25` con errores de solo **`-0.41 %`** en `(1,1)` y **`+0.19 %`** en `(0,0)` respecto a `K = 0` medido) arroja **`50,375.27 s` (`13.99 h`) $\rightarrow$ `31,240.87 s` (`8.68 h`)**, con ahorro neto de **`19,134.40 s` (`5.32 h`, `-37.98 %` / `1.612×`)**.
- **Desglose del coste en XSim:**
  - `t_inj` puro es despreciable (`~1.66 ms/corrida`, `0.002 %` de `t_ej_faulty`), `load_snap_slot` cuesta `~100–124 ms` (comparable a `restart`, `109–156 ms`), y `t_snap_gen` (`440.35 s` totales en las 4 configs) se amortiza en `~2` corridas.
  - El coste por ciclo en XSim sube de `21.71 µs/cyc` en `(0,0)` a `25.58 µs/cyc` en `(1,1)` (`+17.8 %`) por mayor número de señales activas evaluadas (en FPGA a `100 MHz` CoreMark solo añade `+0.11 %` de ciclos). En corridas `Timed_Out`, XSim avanza `2.1–3.1×` más rápido (`7.8–10.6 µs/cyc`), aunque las `11` corridas `Timed_Out` de `(1,0)` siguen consumiendo el `20.44 %` de todo `Σ t_ej_faulty`.
- **Techo de la Ley de Amdahl (`(1,1)`, `K → ∞`) y escalado con `N` y paralelismo:**
  - El límite físico asintótico impuesto por `t_post_inj ≈ 50 %` es **`1.95×` (`-48.63 %`)** para `N = 100` y **`2.00×` (`-49.97 %`)** para `N = 1,000`; **`K = 8` captura ya el `87.5 %` de la reducción alcanzable** (`~6.7 min` adicionales en `(1,1)` al pasar a `K = 16` para `N = 100`, pero `~1.15 h` por config para `N = 1,000`).
  - **Precisión muestral vs. coste:** `N = 300` estrecha la cota unilateral `95 %` de `(1,1)` a `≤ 0.99 %` (`≤ 3.70 %` por bloque) y `N = 1,000` a `≤ 0.30 %` (`≤ 1.14 %` por bloque). Ejecutando las `4` configuraciones en paralelo sobre los `8` núcleos del host (`~422 MB` pico por proceso `xsim`), `N = 100` (`K = 8`) baja de `8.68 h` a **`2.33 h`** (**`3.73×` / `-73.20 %`**, o **`6.02×` / `-83.38 %`** frente a `K = 0` secuencial), y trocear en `8` procesos permitiría completar `N = 100` en `~1.08 h` y `N = 1,000` en `~10.55 h`.

### Siguientes pasos acordados (cierre semanal + propuestas P4)
- **Pendiente inmediato (cierre de P3):** ejecutar síntesis *post-route* en Vivado con `IMEM = 32 KB` (`make synth APP=coremark SIM_FAST=0`) para completar la columna pendiente en la tabla de recursos FPGA de la entrada `[2026-12-10]`.
- **Propuestas P4 tras la reunión del 14 de diciembre:**
  1. **Infraestructura FI:** paralelismo multi-proceso en [`run_campaing.py`](../scripts/fi/xsim/run_campaing.py) (`4`–`8` *workers*), cuotas fijas por bloque (`N/3`), retardo de `1–2` ciclos antes de `stop_trap` ante `harv_err` (`trap_cause = 4`) y evaluación de `-debug` selectivo en `xelab`.
  2. **Arquitectura RTL:** *background scrubber* hardware en [`bram_ecc.v`](../rtl/mem/bram_ecc.v) para acotar el riesgo de `DBE` en misiones largas y TMR selectivo sobre `uart.cfg_divider` (u otros registros persistentes de periféricos).