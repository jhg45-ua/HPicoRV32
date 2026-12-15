# ==============================================================================
# Proyecto: HPicoRV32 (Hardened PicoRV32)
# Archivo:  Nexys-A7-100T-Debug.xdc — Restricciones CDC para BSCANE2 (DEBUG=1)
# ==============================================================================

# Reloj JTAG interno procedente de la primitiva BSCANE2 (20 MHz -> margen para 10 MHz OpenOCD)
create_clock -name jtag_tck_clk -period 50.00 [get_pins -hier -filter {NAME =~ *bscan_dtmcs/TCK}]

# Cruce asíncrono entre el reloj del sistema (100 MHz) y TCK de BSCANE2
# Protegido por hazard3_apb_async_bridge (handshake 4 fases + sincronizador 2FF ASYNC_REG)
set_clock_groups -asynchronous \
    -group [get_clocks sys_clk_pin] \
    -group [get_clocks jtag_tck_clk]