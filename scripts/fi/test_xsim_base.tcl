# ==============================================================================
# Proyecto: HPicoRV32 — Paso 2: Golden Run + restart en Vivado XSim
# Uso:      cd build/xsim && xsim sim_tmr1_ecc1 -tclbatch ../../scripts/fi/test_xsim_base.tcl
# ==============================================================================

# 1. Prepara condiciones de parada (equivalente a 'when' en Questa)
proc setup_stop_triggers {} {
    catch {remove_conditions -all}
    add_condition -notrace -name stop_done {/tb_fi_soc/done_flag == 1} {stop}
    add_condition -notrace -name stop_trap {/tb_fi_soc/trap_flag == 1} {stop}
}

# Inyecta un fallo de bit (SEU) en la ruta especificada
proc inject_seu {path bit_idx} {
    set cur   [string trim [get_value -radix bin $path]]
    set width [string length $cur]
    # Cadena binaria MSB->LSB: el bit Verilog 0 es el ultimo caracter (width - 1)
    set str_idx [expr {$width - 1 - $bit_idx}]
    set old_bit [string index $cur $str_idx]
    set new_bit [expr {$old_bit eq "0" ? "1" : "0"}]
    set new_val [string replace $cur $str_idx $str_idx $new_bit]

    set_value -radix bin $path $new_val
    return [list $old_bit $new_bit $width]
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

# --- PASO 3: Prueba 1-SEU sobre FF TMR (reg_pc_r0, bit 5) ---
puts "\n=== \[PASO 3\] PRUEBA 1-SEU EN FF TMR (reg_pc_r0) ==="
set inj_cycle [expr {$g_warmup + 5000}]

restart
setup_stop_triggers
run 58 ns
# Sacamos el ciclo actual para calcular el tiempo de espera hasta el ciclo de inyeccion
set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt] 
run [expr {($inj_cycle - $cur_c) * 10}] ns

set r0_before  [get_value -radix hex      /tb_fi_soc/uut/cpu/reg_pc_r0]
set tmr_before [get_value -radix unsigned /tb_fi_soc/uut/cpu/count_tmr_pc]

set info [inject_seu /tb_fi_soc/uut/cpu/reg_pc_r0 5]
set r0_inj [get_value -radix hex /tb_fi_soc/uut/cpu/reg_pc_r0]
set r1_inj [get_value -radix hex /tb_fi_soc/uut/cpu/reg_pc_r1]
puts "  Inyectado en ciclo $inj_cycle (bit 5: [lindex $info 0]->[lindex $info 1], ancho=[lindex $info 2]b)"
puts "  Justo tras set_value: r0=0x$r0_inj (antes 0x$r0_before) | r1=0x$r1_inj | count_tmr_pc=$tmr_before"

# Avanzamos exactamente 1 ciclo (10 ns) para observar el self-healing en directo
run 10 ns
set r0_next  [get_value -radix hex      /tb_fi_soc/uut/cpu/reg_pc_r0]
set r1_next  [get_value -radix hex      /tb_fi_soc/uut/cpu/reg_pc_r1]
set tmr_next [get_value -radix unsigned /tb_fi_soc/uut/cpu/count_tmr_pc]
puts "  +1 ciclo (self-heal): r0=0x$r0_next | r1=0x$r1_next | count_tmr_pc=$tmr_next"

# Dejamos terminar la aplicacion y verificamos el oraculo
run 2000 us
set f_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set f_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
set f_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set f_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]
set umatch   [expr {$f_ubytes eq $g_ubytes ? 1 : 0}]
puts "  Fin corrida: done=$f_done trap=$f_trap cycles=$f_cycles uart_match=$umatch"

exit 0