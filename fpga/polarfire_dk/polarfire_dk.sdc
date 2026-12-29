# ==============================================================================
# HPicoRV32 — Restricciones de temporización para PolarFire SoC Discovery Kit
# Reloj de entrada: 50 MHz (periodo 20 ns) en REF_CLK_50MHz
# El reloj derivado de 100 MHz lo genera y restringe automáticamente PF_CCC_C0.
# ==============================================================================

create_clock -name {REF_CLK_50MHz} -period 20.000 [get_ports {REF_CLK_50MHz}]
