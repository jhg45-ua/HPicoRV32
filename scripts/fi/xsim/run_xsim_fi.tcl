# ==============================================================================
# Proyecto: HPicoRV32 — Campaña ligera 1-SEU en Vivado XSim (CPU/SoC + IMEM + DMEM)
# Uso:      cd build/xsim && FI_NUM_RUNS=10 xsim sim_tmr1_ecc1 <<< "source -notrace ../../scripts/fi/run_xsim_fi.tcl"
# ==============================================================================

# Helper: obtiene el valor de una variable de entorno, o un valor por defecto
proc get_env {name default_val} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return $default_val
}

set cfg_tmr      [get_env FI_TMR       1]
set cfg_ecc      [get_env FI_ECC       1]
set num_runs     [get_env FI_NUM_RUNS  100]
set base_seed    [get_env FI_SEED      42]
set targets_file [get_env FI_TARGETS   "../fi_targets/targets_tmr${cfg_tmr}_ecc${cfg_ecc}.tsv"]

# Inicializa generador pseudoaleatorio de Tcl con semilla reproducible
expr {srand($base_seed)}

# 1. Cargar catalogo CPU/SoC generado por scripts/fi/gen_targets.py
if {![file exists $targets_file]} {
    puts "ERROR: No existe $targets_file. Ejecuta desde la raiz del repo:"
    puts "  python3 scripts/fi/gen_targets.py --tmr $cfg_tmr --ecc $cfg_ecc"
    exit 1
}

set cpu_targets {}
set fp [open $targets_file r]
while {[gets $fp line] >= 0} {
    if {$line eq ""} continue
    set cols      [split $line "\t"]
    set raw_path  [lindex $cols 1]
    set reg_label [lindex $cols 2]
    set bit_idx   [lindex $cols 3]
    set domain    [lindex $cols 4]
    # Quita el indice de bit final '[N]' para escribir palabra completa en XSim
    regsub {\[[0-9]+\]$} $raw_path "" word_path
    lappend cpu_targets [list $word_path $reg_label $bit_idx $domain]
}
close $fp
set num_cpu_targets [llength $cpu_targets]

# 2. Procedimientos base (validados en test_xsim_base.tcl)

# Configura los triggers de parada
proc setup_stop_triggers {} {
    catch {remove_conditions -all}
    add_condition -notrace -name stop_done {/tb_fi_soc/done_flag == 1} {stop}
    add_condition -notrace -name stop_trap {/tb_fi_soc/trap_flag == 1} {stop}
}

# Inyecta un cambio de bit (SEU) en la ruta especificada
proc inject_seu {path bit_idx} {
    # Current value (binario) y ancho de palabra
    set cur     [string trim [get_value -radix bin $path]]
    set width   [string length $cur]
    # str_idx: indice de caracter en cadena binaria MSB->LSB (el bit Verilog 0 es el ultimo caracter)
    set str_idx [expr {$width - 1 - $bit_idx}]
    set old_bit [string index $cur $str_idx]
    set new_bit [expr {$old_bit eq "0" ? "1" : "0"}]
    set new_val [string replace $cur $str_idx $str_idx $new_bit]
    set_value -radix bin $path $new_val
    puts "Inyectando SEU en $path (bit $bit_idx): $old_bit -> $new_bit"
    return [list $old_bit $new_bit $width]
}

# Helper: reinicia, engancha fase (55 + 3 ns) y salta a target_cycle
proc goto_cycle {target_cycle} {
    restart
    setup_stop_triggers
    run 58 ns
    set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    if {$target_cycle > $cur_c} {
        run [expr {($target_cycle - $cur_c) * 10}] ns
    }
}

# Distancia de Hamming entre dos strings hex (soporta 32b y 39b)
set POPCOUNT {0 1 1 2 1 2 2 3 1 2 2 3 2 3 3 4}
proc hex_hamming {h1 h2} {
    global POPCOUNT
    set s1 [string tolower $h1]
    set s2 [string tolower $h2]
    set len [string length $s1]
    set d 0
    for {set i 0} {$i < $len} {incr i} {
        set c1 [string index $s1 $i]
        set c2 [string index $s2 $i]
        if {$c1 ne $c2} {
            if {![string is xdigit $c1] || ![string is xdigit $c2]} { return 99 }
            scan $c1 %x v1
            scan $c2 %x v2
            incr d [lindex $POPCOUNT [expr {$v1 ^ $v2}]]
        }
    }
    return $d
}

# Helper: captura estado de arquitectura (PC + registros) para comparacion
proc capture_arch_state {} {
    set pc [get_value -radix hex /tb_fi_soc/uut/cpu/reg_pc]
    set regs {}
    for {set r 1} {$r <= 31} {incr r} {
        lappend regs [get_value -radix hex "/tb_fi_soc/uut/cpu/cpuregs\[$r\]"]
    }
    return [list $pc $regs]
}

# 3. Golden Run 
# Preparamos triggers de parada y ejecutamos hasta el final (done_flag=1 o trap_flag=1)
setup_stop_triggers
run 2000 us

# g(olden)_var
set g_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set g_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
set g_warmup [get_value -radix unsigned /tb_fi_soc/warmup_cycle]
set g_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set g_ulen   [get_value -radix unsigned /tb_fi_soc/uart_len]
set g_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]
set g_arch   [capture_arch_state]
set g_pc     [lindex $g_arch 0]
set g_regs   [lindex $g_arch 1]

if {$g_done != 1 || $g_trap != 0} {
    puts "ERROR: Golden Run fallo (done=$g_done trap=$g_trap)."
    exit 1
}

set win_len        [expr {$g_cycles - $g_warmup}]
set timeout_cycles [expr {$g_cycles * 3}]

puts "=== FI XSim (TMR=$cfg_tmr ECC=$cfg_ecc | N=$num_runs | seed=$base_seed) ==="
puts "  Golden OK: warmup=$g_warmup cycles=$g_cycles timeout=$timeout_cycles uart_len=$g_ulen"
puts "  Objetivos: CPU_SOC=$num_cpu_targets bits | IMEM=2048x39b | DMEM=2048x39b"

# 4. Bucle principal de 1-SEU (sorteo independiente de 1/3 por ejecuccion)
# cnt -> contador de resultados por categoria; bcnt -> contador de resultados por dominio (CPU_SOC, IMEM, DMEM)
array set cnt  {No_Effect 0 Latent 0 Wrong_Result 0 Timed_Out 0 Exception 0}
array set bcnt {CPU_SOC 0 IMEM 0 DMEM 0}

for {set r 0} {$r < $num_runs} {incr r} {
    set blk_pick [expr {int(rand() * 3)}]
    if {$blk_pick == 0} {
        # Objetivo CPU_SOC: sorteo de registro, bit y dominio (TMR/ECC)
        set block  "CPU_SOC"
        set t      [lindex $cpu_targets [expr {int(rand() * $num_cpu_targets)}]]
        set wpath  [lindex $t 0]
        set tlabel [lindex $t 1]
        set bit    [lindex $t 2]
        set domain [lindex $t 3]
    } elseif {$blk_pick == 1} {
        # Objetivo IMEM: sorteo de palabra (0..2047) y bit (0..38)
        set block  "IMEM"
        set widx   [expr {int(rand() * 2048)}]
        set wpath  "/tb_fi_soc/uut/imem/u_bram/mem\[$widx\]"
        set tlabel "imem.mem\[$widx\]"
        set bit    [expr {int(rand() * 39)}]
        set domain "imem"
    } else {
        # Objetivo DMEM: sorteo de palabra (0..2047) y bit (0..38)
        set block  "DMEM"
        set widx   [expr {int(rand() * 2048)}]
        set wpath  "/tb_fi_soc/uut/dmem/u_bram/mem\[$widx\]"
        set tlabel "dmem.mem\[$widx\]"
        set bit    [expr {int(rand() * 39)}]
        set domain "dmem"
    }
    incr bcnt($block)

    # Ciclo de inyeccion aleatorio dentro de la ventana de ejecucion (warmup..done)
    set inj_cycle [expr {$g_warmup + int(rand() * $win_len)}]

    # Vamos al ciclo de inyeccion, inyectamos el bit flip y y si es IMEM/DMEM, leemos el valor inyectado para comparacion posterior
    goto_cycle $inj_cycle
    inject_seu $wpath $bit
    set val_inj ""
    if {$block eq "IMEM" || $block eq "DMEM"} {
        set val_inj [get_value -radix hex $wpath]
    }

    # Dejamos correr hasta el final (done_flag=1 o trap_flag=1) o hasta timeout
    set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    if {[get_value -radix unsigned /tb_fi_soc/done_flag] == 0 &&
        [get_value -radix unsigned /tb_fi_soc/trap_flag] == 0 &&
        $timeout_cycles > $cur_c} {
        run [expr {($timeout_cycles - $cur_c) * 10}] ns
    }

    # Oraculos finales; f(inal)_var
    set f_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
    set f_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
    set f_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    set f_ulen   [get_value -radix unsigned /tb_fi_soc/uart_len]
    set f_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]
    set uart_match [expr {$f_ulen == $g_ulen && $f_ubytes eq $g_ubytes ? 1 : 0}]

    set f_arch   [capture_arch_state]
    set pc_match [expr {[lindex $f_arch 0] eq $g_pc ? 1 : 0}]
    set f_regs   [lindex $f_arch 1]
    set regs_logic_match 1
    for {set i 0} {$i < 31} {incr i} {
        set gv [lindex $g_regs $i]
        set fv [lindex $f_regs $i]
        if {$fv ne $gv} {
            if {$cfg_ecc == 0 || [hex_hamming $fv $gv] != 1} {
                set regs_logic_match 0
            }
        }
    }

    # Estado fisico de la palabra de memoria al acabar (scrubbed vs latente)
    set scrubbed  -1
    set mem_clean  1
    if {$block eq "IMEM" || $block eq "DMEM"} {
        set val_end   [get_value -radix hex $wpath]
        set mem_clean [expr {$val_end ne $val_inj ? 1 : 0}]
        if {$block eq "IMEM"} {
            set sbu [get_value -radix unsigned /tb_fi_soc/uut/count_ecc_imem_sbu]
        } else {
            set sbu [get_value -radix unsigned /tb_fi_soc/uut/count_ecc_dmem_sbu]
        }
        set scrubbed [expr {$sbu > 0 && $val_end ne $val_inj ? 1 : 0}]
    }

    # Clasificacion Travessini (5 categorias)
    if {$f_trap == 1} {
        set outcome "Exception"
    } elseif {$f_done == 0} {
        set outcome "Timed_Out"
    } elseif {$uart_match == 0} {
        set outcome "Wrong_Result"
    } elseif {$regs_logic_match == 1 && $pc_match == 1 && $mem_clean == 1} {
        set outcome "No_Effect"
    } else {
        set outcome "Latent"
    }
    incr cnt($outcome)

    puts [format {  [%3d/%3d] %-7s %-20s bit=%2d @cyc=%5d -> %-12s (dCyc=%+d scrub=%d)} \
        [expr {$r + 1}] $num_runs $block $tlabel $bit $inj_cycle $outcome [expr {$f_cycles - $g_cycles}] $scrubbed]
}

puts "\n=== RESUMEN (N=$num_runs) ==="
puts "  Bloques:    CPU_SOC=$bcnt(CPU_SOC) | IMEM=$bcnt(IMEM) | DMEM=$bcnt(DMEM)"
puts "  Travessini: No_Effect=$cnt(No_Effect) | Latent=$cnt(Latent) | Wrong_Result=$cnt(Wrong_Result) | Timed_Out=$cnt(Timed_Out) | Exception=$cnt(Exception)"

exit 0