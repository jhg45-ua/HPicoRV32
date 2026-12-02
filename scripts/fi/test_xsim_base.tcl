# ==============================================================================
# Proyecto: HPicoRV32 — Paso 2: Golden Run + restart en Vivado XSim
# Uso:      cd build/xsim && xsim sim_tmr1_ecc1 -tclbatch ../../scripts/fi/test_xsim_base.tcl
# ==============================================================================

# 1. Prepara condiciones de parada (equivalente a 'when' en Questa)
proc setup_stop_triggers {} {
    catch {remove_conditions -all}
    add_condition -name stop_done {/tb_fi_soc/done_flag == 1} {stop}
    add_condition -name stop_trap {/tb_fi_soc/trap_flag == 1} {stop}
}

# 2. Golden Run (ejecuccion 0, sin fallos)
setup_stop_triggers
run 2000 us

set g_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set g_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
set g_warmup [get_value -radix unsigned /tb_fi_soc/warmup_cycle]
set g_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set g_ulen   [get_value -radix unsigned /tb_fi_soc/uart_len]
set g_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]

puts "=== \[PASO 2\] GOLDEN RUN (Tcl) ==="
puts "  done=$g_done trap=$g_trap warmup=$g_warmup cycles=$g_cycles uart_len=$g_ulen"

if {$g_done != 1 || $g_trap != 0} {
    puts "ERROR: Golden Run fallo."
    exit 1
}

# 3. Prueba de restart: volver a t=0 y repetir una segunda corrida limpia
restart
puts "  Tras restart -> current_time=[current_time]"

setup_stop_triggers
run 2000 us

set r_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set r_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set r_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]

if {$r_done == 1 && $r_cycles == $g_cycles && $r_ubytes eq $g_ubytes} {
    puts "  RESTART OK: segunda corrida identica (cycles=$r_cycles, UART match=1)."
} else {
    puts "ERROR: Tras restart difiere (done=$r_done cycles=$r_cycles)."
    exit 1
}

exit 0