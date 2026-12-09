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

# Helper: reinicia, engancha fase (+3 ns) y salta a target_cycle
proc goto_cycle {target_cycle} {
    restart
    setup_stop_triggers
    run 58 ns
    set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    if {$target_cycle > $cur_c} {
        run [expr {($target_cycle - $cur_c) * 10}] ns
    }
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

# --- PASO 4A: Prueba 1-SEU en cpuregs (LUTRAM ECC 39b) ---
puts "\n=== \[PASO 4A\] PRUEBA 1-SEU EN CPUREGS (ECC 39b) ==="
goto_cycle $inj_cycle
set reg_idx [get_value -radix unsigned /tb_fi_soc/uut/cpu/decoded_rs1]
if {$reg_idx == 0} { set reg_idx 15 }
set reg_path "/tb_fi_soc/uut/cpu/cpuregs\[$reg_idx\]"

set reg_orig [get_value -radix hex $reg_path]
set info     [inject_seu $reg_path 3]
set reg_inj  [get_value -radix hex $reg_path]
puts "  Objetivo: cpuregs\[$reg_idx\] bit 3 (ancho=[lindex $info 2]b) | 0x$reg_orig -> 0x$reg_inj"

run 2000 us
set f_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set f_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
set f_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set reg_sbu  [get_value -radix unsigned /tb_fi_soc/uut/cpu/count_ecc_reg_sbu]
set umatch   [expr {[get_value -radix hex /tb_fi_soc/uart_bytes] eq $g_ubytes ? 1 : 0}]
puts "  Fin: done=$f_done trap=$f_trap cycles=$f_cycles uart_match=$umatch count_ecc_reg_sbu=$reg_sbu"

# --- PASO 4B: Prueba 1-SEU en IMEM (BRAM ECC 39b + scrubbing) ---
puts "\n=== \[PASO 4B\] PRUEBA 1-SEU EN IMEM (ECC 39b) ==="
goto_cycle $inj_cycle
set pc_hex    [get_value -radix hex /tb_fi_soc/uut/cpu/reg_pc]
set imem_idx  [expr {"0x$pc_hex" >> 2}]
set imem_path "/tb_fi_soc/uut/imem/u_bram/mem\[$imem_idx\]"

set imem_orig [get_value -radix hex $imem_path]
set info      [inject_seu $imem_path 3]
set imem_inj  [get_value -radix hex $imem_path]
puts "  Objetivo: imem/mem\[$imem_idx\] (PC=0x$pc_hex) bit 3 (ancho=[lindex $info 2]b) | 0x$imem_orig -> 0x$imem_inj"

run 2000 us
set f_done    [get_value -radix unsigned /tb_fi_soc/done_flag]
set f_trap    [get_value -radix unsigned /tb_fi_soc/trap_flag]
set f_cycles  [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set imem_sbu  [get_value -radix unsigned /tb_fi_soc/uut/count_ecc_imem_sbu]
set imem_end  [get_value -radix hex $imem_path]
set scrubbed  [expr {$imem_end eq $imem_orig ? 1 : 0}]
set umatch    [expr {[get_value -radix hex /tb_fi_soc/uart_bytes] eq $g_ubytes ? 1 : 0}]
puts "  Fin: done=$f_done trap=$f_trap cycles=$f_cycles (+[expr {$f_cycles - $g_cycles}]) uart_match=$umatch"
puts "  ECC IMEM: count_ecc_imem_sbu=$imem_sbu | scrubbed=$scrubbed (final=0x$imem_end)"

# --- PASO 4C: Prueba 1-SEU en DMEM (BRAM ECC 39b + scrubbing) ---
puts "\n=== \[PASO 4C\] PRUEBA 1-SEU EN DMEM (ECC 39b) ==="
goto_cycle [expr {$g_warmup + 10000}]
# Paramos en la proxima lectura real de DMEM para atacar una palabra activa del vector
add_condition -notrace -name find_dmem_rd {/tb_fi_soc/uut/dmem/valid_i == 1 && /tb_fi_soc/uut/dmem/wstrb_i == 0000} {stop}
run 200 us
setup_stop_triggers

set rd_addr   [get_value -radix unsigned /tb_fi_soc/uut/dmem/addr_i]
set dmem_idx  [expr {$rd_addr + 5}]
set dmem_path "/tb_fi_soc/uut/dmem/u_bram/mem\[$dmem_idx\]"

set dmem_orig [get_value -radix hex $dmem_path]
set info      [inject_seu $dmem_path 3]
set dmem_inj  [get_value -radix hex $dmem_path]
puts "  Objetivo: dmem/mem\[$dmem_idx\] (rd_addr=$rd_addr) bit 3 (ancho=[lindex $info 2]b) | 0x$dmem_orig -> 0x$dmem_inj"

run 2000 us
set f_done    [get_value -radix unsigned /tb_fi_soc/done_flag]
set f_trap    [get_value -radix unsigned /tb_fi_soc/trap_flag]
set f_cycles  [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set dmem_sbu  [get_value -radix unsigned /tb_fi_soc/uut/count_ecc_dmem_sbu]
set dmem_end  [get_value -radix hex $dmem_path]
set scrubbed  [expr {$dmem_end eq $dmem_orig ? 1 : 0}]
set umatch    [expr {[get_value -radix hex /tb_fi_soc/uart_bytes] eq $g_ubytes ? 1 : 0}]
puts "  Fin: done=$f_done trap=$f_trap cycles=$f_cycles (+[expr {$f_cycles - $g_cycles}]) uart_match=$umatch"
puts "  ECC DMEM: count_ecc_dmem_sbu=$dmem_sbu | scrubbed=$scrubbed (final=0x$dmem_end)"

exit 0