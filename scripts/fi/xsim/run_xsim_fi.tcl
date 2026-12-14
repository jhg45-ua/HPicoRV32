# ==============================================================================
# Proyecto: HPicoRV32 — Campaña ligera 1-SEU en Vivado XSim (CPU/SoC + IMEM + DMEM)
# Uso:      cd build/xsim && FI_NUM_RUNS=10 xsim sim_tmr1_ecc1 <<< "source -notrace ../../scripts/fi/xsim/run_xsim_fi.tcl"
# ==============================================================================

# Helper: obtiene el valor de una variable de entorno, o un valor por defecto
proc get_env {name default_val} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return $default_val
}

set cfg_tmr      [get_env FI_TMR         1]
set cfg_ecc      [get_env FI_ECC         1]
set mem_bits     [expr {$cfg_ecc ? 39 : 32}]
set num_runs     [get_env FI_NUM_RUNS    100]
set base_seed    [get_env FI_SEED        42]
set targets_file [get_env FI_TARGETS     "../fi_targets/targets_tmr${cfg_tmr}_ecc${cfg_ecc}.tsv"]
set out_csv      [get_env FI_OUT_CSV     "fi_xsim_tmr${cfg_tmr}_ecc${cfg_ecc}.csv"]
# Checkpoints (P2.2): 0/1 = desactivado (ciclo 0), 2 = mitades (C/2), N = N tramos (N-1 snapshots)
# snap_table almacena una lista ordenada de pares {ciclo_real slot} generados tras el Golden Run
set num_tramos   [get_env FI_CHECKPOINTS 2]
set snap_table   {}

# Alcance de inyección en BRAM y geometría física parametrizable (escalable p. ej. a CoreMark):
# - FI_MEM_SCOPE="active": restringe IMEM/DMEM a secciones ALLOC del ELF + rango real de pila
# - FI_MEM_SCOPE="full":   cubre todas las palabras físicas de IMEM y DMEM
set mem_scope        [get_env FI_MEM_SCOPE     "active"]
set mem_ranges_file  [get_env FI_MEM_RANGES    "../fi_targets/mem_ranges.tsv"]
set imem_total_words [get_env FI_IMEM_WORDS    8192]
set dmem_total_words [get_env FI_DMEM_WORDS    2048]
set dmem_base        [get_env FI_DMEM_BASE     [expr {$imem_total_words * 4}]]
set dmem_end         [expr {$dmem_base + ($dmem_total_words * 4)}]
set golden_max_us    [get_env FI_GOLDEN_MAX_US 100000]

if {![file exists $mem_ranges_file]} {
    puts "ERROR: No existe $mem_ranges_file (necesario para el oráculo RESULT en DMEM y FI_MEM_SCOPE=active)."
    exit 1
}

# Localizar la fila RESULT (fi_result) generada por gen_mem_ranges.py
set res_sym     ""
set res_w_start -1
set res_w_end   -1
set rfp [open $mem_ranges_file r]
while {[gets $rfp rline] >= 0} {
    if {$rline eq ""} continue
    set rcols [split $rline "\t"]
    if {[lindex $rcols 0] eq "RESULT"} {
        set res_sym     [lindex $rcols 1]
        set res_w_start [lindex $rcols 4]
        set res_w_end   [lindex $rcols 5]
        break
    }
}
close $rfp
if {$res_w_start < 0 || $res_w_end < $res_w_start} {
    puts "ERROR: No se encontró fila RESULT en $mem_ranges_file. Regenera con gen_mem_ranges.py."
    exit 1
}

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

proc arm_detect_trigger {} {
    add_condition -notrace -name stop_detect {/tb_fi_soc/uut/cpu/tmr_pc_err == 1 || /tb_fi_soc/uut/cpu/tmr_ctrl_err == 1 || /tb_fi_soc/uut/cpu/reg_sbe_event == 1 || /tb_fi_soc/uut/cpu/reg_dbe_event == 1 || /tb_fi_soc/uut/imem_sbe == 1 || /tb_fi_soc/uut/imem_dbe == 1 || /tb_fi_soc/uut/dmem_sbe == 1 || /tb_fi_soc/uut/dmem_dbe == 1} {stop}
}

proc check_detect_src {} {
    if {[get_value -radix bin /tb_fi_soc/uut/cpu/tmr_pc_err]    eq "1"} { return "tmr_pc" }
    if {[get_value -radix bin /tb_fi_soc/uut/cpu/tmr_ctrl_err]  eq "1"} { return "tmr_ctrl" }
    if {[get_value -radix bin /tb_fi_soc/uut/cpu/reg_sbe_event] eq "1"} { return "reg_sbe" }
    if {[get_value -radix bin /tb_fi_soc/uut/cpu/reg_dbe_event] eq "1"} { return "reg_dbe" }
    if {[get_value -radix bin /tb_fi_soc/uut/imem_sbe]          eq "1"} { return "imem_sbe" }
    if {[get_value -radix bin /tb_fi_soc/uut/imem_dbe]          eq "1"} { return "imem_dbe" }
    if {[get_value -radix bin /tb_fi_soc/uut/dmem_sbe]          eq "1"} { return "dmem_sbe" }
    if {[get_value -radix bin /tb_fi_soc/uut/dmem_dbe]          eq "1"} { return "dmem_dbe" }
    return "none"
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

# Dispara save_snapshot(slot) en tb_fi_soc (asume estar parado 3 ns tras posedge clk)
proc save_snap_slot {slot} {
    set_value -radix unsigned /tb_fi_soc/snap_slot $slot
    set_value -radix bin      /tb_fi_soc/snap_save_trig 1
    run 1 ps
    set_value -radix bin      /tb_fi_soc/snap_save_trig 0
    if {[get_value -radix bin /tb_fi_soc/snap_ok] ne "1"} {
        puts "ERROR: save_snapshot fallo en slot=$slot"
        exit 1
    }
}

# Reinicia, pasa el reset inicial (50 ns) y restaura snapshot en t=57..58 ns (misma fase que goto_cycle).
# setup_stop_triggers se arma al final para evitar disparos espurios durante los deltas de carga.
proc load_snap_slot {slot} {
    restart
    catch {remove_conditions -all}
    run 57 ns
    set_value -radix unsigned /tb_fi_soc/snap_slot $slot
    set_value -radix bin      /tb_fi_soc/snap_load_trig 1
    run 1 ns
    set_value -radix bin      /tb_fi_soc/snap_load_trig 0
    if {[get_value -radix bin /tb_fi_soc/snap_ok] ne "1"} {
        puts "ERROR: load_snapshot fallo en slot=$slot"
        exit 1
    }
    setup_stop_triggers
}

# Salta a target_cycle cargando el snapshot mas cercano <= target_cycle (o desde ciclo 0).
# Devuelve el índice best_slot usado (-1 si arrancó desde ciclo 0).
proc goto_cycle {target_cycle} {
    global snap_table
    set best_slot -1
    foreach entry $snap_table {
        if {[lindex $entry 0] <= $target_cycle} {
            set best_slot [lindex $entry 1]
        }
    }
    if {$best_slot >= 0} {
        load_snap_slot $best_slot
    } else {
        restart
        setup_stop_triggers
        run 58 ns
    }
    set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    if {$target_cycle > $cur_c} {
        run [expr {($target_cycle - $cur_c) * 10}] ns
    }
    return $best_slot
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

# Matriz de paridad Hsiao SEC-DED (39,32) — idéntica a rtl/core/ecc_secded.v
set HSIAO_MASKS {0x00003fff 0x00ffc00f 0x1f03c0f1 0xe31c4712 0x6d649924 0xb6a92a40 0xd8d23488}

# Paridad XOR de bits (1 si el número de unos es impar, 0 si es par)
proc bit_parity {x} {
    set p 0
    while {$x != 0} {
        set x [expr {$x & ($x - 1)}]
        set p [expr {$p ^ 1}]
    }
    return $p
}

# Decodifica una palabra física de 39b (hex) con Hsiao SEC-DED.
# Devuelve {dato_32b estado} donde estado es: "ok", "sbe", "dbe", "mbe" o "err_x".
proc hsiao_decode {raw_hex} {
    global HSIAO_MASKS
    set raw_hex [string trim $raw_hex]
    if {![string is xdigit -strict $raw_hex]} {
        return [list 0 "err_x"]
    }
    scan $raw_hex %llx word
    set data_rx [expr {$word & 0xffffffff}]
    set ecc_rx  [expr {($word >> 32) & 0x7f}]

    # Recalcula los 7 bits de paridad y el síndrome
    set ecc_calc 0
    for {set p 0} {$p < 7} {incr p} {
        if {[bit_parity [expr {$data_rx & [lindex $HSIAO_MASKS $p]}]]} {
            set ecc_calc [expr {$ecc_calc | (1 << $p)}]
        }
    }
    set syn [expr {$ecc_rx ^ $ecc_calc}]

    if {$syn == 0} {
        return [list $data_rx "ok"]
    }
    if {[bit_parity $syn] == 0} {
        # Peso par != 0 -> error doble incorregible (DBE)
        return [list $data_rx "dbe"]
    }
    if {($syn & ($syn - 1)) == 0} {
        # Peso 1 -> SBE en un bit de paridad [38:32]; los 32b de datos están intactos
        return [list $data_rx "sbe"]
    }
    # Peso impar -> busca la columna de datos [0..31] cuyo síndrome coincida
    for {set i 0} {$i < 32} {incr i} {
        set col 0
        for {set p 0} {$p < 7} {incr p} {
            if {([lindex $HSIAO_MASKS $p] >> $i) & 1} {
                set col [expr {$col | (1 << $p)}]
            }
        }
        if {$syn == $col} {
            return [list [expr {$data_rx ^ (1 << $i)}] "sbe"]
        }
    }
    # Error de 3+ bits con síndrome impar no perteneciente a ninguna columna
    return [list $data_rx "mbe"]
}

# Lee el rango [w_start..w_end] de DMEM y devuelve lista de pares {dato_32b estado}
proc capture_mem_result {w_start w_end use_ecc} {
    set vals {}
    for {set w $w_start} {$w <= $w_end} {incr w} {
        set raw [string trim [get_value -radix hex "/tb_fi_soc/uut/dmem/u_bram/mem\[$w\]"]]
        if {$use_ecc} {
            lappend vals [hsiao_decode $raw]
        } else {
            if {![string is xdigit -strict $raw]} {
                lappend vals [list 0 "err_x"]
            } else {
                scan $raw %llx word
                lappend vals [list [expr {$word & 0xffffffff}] "ok"]
            }
        }
    }
    return $vals
}

# Helper: imprime estadisticas de una lista de valores numericos
proc print_stat {label vals unit} {
    set n [llength $vals]
    if {$n == 0} {
        puts [format {  %-22s n=  0 (sin eventos)} $label]
        return
    }
    set sum 0.0
    set vmin [lindex $vals 0]
    set vmax [lindex $vals 0]
    foreach v $vals {
        set sum [expr {$sum + $v}]
        if {$v < $vmin} { set vmin $v }
        if {$v > $vmax} { set vmax $v }
    }
    set avg [expr {$sum / $n}]
    puts [format {  %-22s n=%3d | avg=%8.2f %-3s | min=%g | max=%g} $label $n $avg $unit $vmin $vmax]
}

# 3. Golden Run

# Preparamos triggers de parada y medimos t_ej (Golden Run wall-clock en us)
set t_campaign_start [clock milliseconds]
setup_stop_triggers
set t_golden_start [clock microseconds]
run $golden_max_us us
set g_ej_us [expr {[clock microseconds] - $t_golden_start}]
set g_ej_ms [expr {$g_ej_us / 1000.0}]

# g(olden)_var: oráculo funcional, uso real de pila (sp_min) y perfilado de cpuregs (x1..x31)
# Nota: reg_used_mask solo perfila la ocupación de registros; no recorta el catálogo CPU_SOC
set g_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
set g_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
set g_warmup [get_value -radix unsigned /tb_fi_soc/warmup_cycle]
set g_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
set g_ulen   [get_value -radix unsigned /tb_fi_soc/uart_len]
set g_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]
set g_sp_min [get_value -radix unsigned /tb_fi_soc/sp_min]
set g_reg_mask_bin [string trim [get_value -radix bin /tb_fi_soc/reg_used_mask]]
set g_reg_mask_hex [string trim [get_value -radix hex /tb_fi_soc/reg_used_mask]]
set g_regs_used    [llength [regexp -all -inline {1} $g_reg_mask_bin]]
set g_regs_pct     [expr {100.0 * $g_regs_used / 31.0}]
set g_stack_bytes [expr {$dmem_end - $g_sp_min}]
set g_stack_words 0
set g_arch   [capture_arch_state]
set g_pc     [lindex $g_arch 0]
set g_regs   [lindex $g_arch 1]

if {$g_done != 1 || $g_trap != 0} {
    puts "ERROR: Golden Run fallo (done=$g_done trap=$g_trap)."
    exit 1
}

# Captura el oráculo funcional en DMEM (fi_result) y verifica integridad en Golden Run
set g_mem_res [capture_mem_result $res_w_start $res_w_end $cfg_ecc]
set g_mem_res_hex {}
foreach pair $g_mem_res {
    if {[lindex $pair 1] ne "ok"} {
        puts "ERROR: Golden Run produjo estado inválido en $res_sym: $pair"
        exit 1
    }
    lappend g_mem_res_hex [format "0x%08x" [lindex $pair 0]]
}

set win_len        [expr {$g_cycles - $g_warmup}]
set timeout_cycles [expr {$g_cycles * 3}]

# Generar N-1 snapshots limpios en una sola pasada continua desde ciclo 0.
# Se guarda el valor real leído de cycle_cnt ($real_c) para garantizar coincidencia exacta al restaurar.
set t_snap_gen_ms 0.0
if {$num_tramos >= 2} {
    file mkdir snaps
    set t_sg0 [clock microseconds]
    restart
    setup_stop_triggers
    run 58 ns
    for {set k 1} {$k < $num_tramos} {incr k} {
        set slot [expr {$k - 1}]
        set c_cut [expr {$g_warmup + ($win_len * $k) / $num_tramos}]
        set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
        if {$c_cut > $cur_c} {
            run [expr {($c_cut - $cur_c) * 10}] ns
        }
        set real_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
        save_snap_slot $slot
        lappend snap_table [list $real_c $slot]
    }
    set t_snap_gen_ms [expr {([clock microseconds] - $t_sg0) / 1000.0}]
}

# Construir listas planas de palabras válidas en IMEM y DMEM:
# usamos arrays asociativos (imem_seen/dmem_seen) para deduplicar posibles solapes entre
# secciones estáticas y pila dinámica, garantizando muestreo uniforme sobre la lista ordenada
array set imem_seen {}
array set dmem_seen {}
if {$mem_scope eq "full"} {
    for {set w 0} {$w < $imem_total_words} {incr w} { set imem_seen($w) 1 }
    for {set w 0} {$w < $dmem_total_words} {incr w} { set dmem_seen($w) 1 }
} else {
    set mfp [open $mem_ranges_file r]
    while {[gets $mfp mline] >= 0} {
        if {$mline eq ""} continue
        set mcols [split $mline "\t"]
        set mmem  [lindex $mcols 0]
        set ws    [lindex $mcols 4]
        set we    [lindex $mcols 5]
        for {set w $ws} {$w <= $we} {incr w} {
            if {$mmem eq "IMEM"} { set imem_seen($w) 1 }
            if {$mmem eq "DMEM"} { set dmem_seen($w) 1 }
        }
    }
    close $mfp
    # Añadir rango dinámico real de pila [sp_min .. dmem_end)
    if {$g_sp_min >= $dmem_base && $g_sp_min < $dmem_end} {
        set w_sp_start [expr {($g_sp_min - $dmem_base) >> 2}]
        set w_sp_end   [expr {$dmem_total_words - 1}]
        set g_stack_words [expr {$w_sp_end - $w_sp_start + 1}]
        for {set w $w_sp_start} {$w <= $w_sp_end} {incr w} {
            set dmem_seen($w) 1
        }
    }
}
set imem_active_words [lsort -integer [array names imem_seen]]
set dmem_active_words [lsort -integer [array names dmem_seen]]
set num_imem_words [llength $imem_active_words]
set num_dmem_words [llength $dmem_active_words]
if {$num_imem_words == 0 || $num_dmem_words == 0} {
    puts "ERROR: Lista de palabras activas vacía (IMEM=$num_imem_words DMEM=$num_dmem_words)."
    exit 1
}

set imem_pct [expr {100.0 * $num_imem_words / $imem_total_words}]
set dmem_pct [expr {100.0 * $num_dmem_words / $dmem_total_words}]
puts "=== FI XSim (TMR=$cfg_tmr ECC=$cfg_ecc | N=$num_runs | seed=$base_seed | mem=$mem_scope) ==="
puts [format {  Golden OK: warmup=%d cycles=%d timeout=%d uart_len=%d sp_min=0x%08x (stack=%d B, %d w) | t_ej=%.2f ms} \
    $g_warmup $g_cycles $timeout_cycles $g_ulen $g_sp_min $g_stack_bytes $g_stack_words $g_ej_ms]
puts [format {  Objetivos: CPU_SOC=%d bits (cpuregs activos=%d/31 [%.1f%%] mask=0x%s) | IMEM=%d/%d (%.1f%%)x%db | DMEM=%d/%d (%.1f%%)x%db} \
    $num_cpu_targets $g_regs_used $g_regs_pct $g_reg_mask_hex \
    $num_imem_words $imem_total_words $imem_pct $mem_bits \
    $num_dmem_words $dmem_total_words $dmem_pct $mem_bits]
puts [format {  Oraculo:   DMEM %s[%d..%d] (%d w) = %s} \
    $res_sym $res_w_start $res_w_end [llength $g_mem_res] [join $g_mem_res_hex " "]]
puts "  CSV:       $out_csv"
if {[llength $snap_table] > 0} {
    puts [format {  Checkpts:  %d tramos (%d snapshots generados en %.2f ms): %s} \
        $num_tramos [llength $snap_table] $t_snap_gen_ms $snap_table]
} else {
    puts "  Checkpts:  desactivados (arranque desde ciclo 0)"
}

# 4. Abrir CSV (30 columnas: P0/P1 + mem_res_match + snap_slot al final) e inicializar contadores de resumen
set csv_fp [open $out_csv w]
puts $csv_fp "run_id,tmr,ecc,seed,block,domain,target,bit,inj_cycle,outcome,mem_res_match,uart_match,regs_phys_match,pc_match,trap_cause,scrubbed,detect_src,final_cycles,delta_cycles,detect_latency,trap_latency,wall_ms,golden_us,t_pre_inj_us,t_inj_us,t_post_inj_us,t_ej_faulty_us,golden_cycles,overhead_us,snap_slot"
# 5. Bucle principal de 1-SEU (sorteo independiente de 1/3 por ejecuccion)
# cnt -> resultados globales por categoria; btot/bcat/bscrub -> desglose por bloque (CPU_SOC, IMEM, DMEM)
array set cnt {No_Effect 0 Latent 0 Wrong_Result 0 Timed_Out 0 Exception 0}
array set det_cnt {}
foreach b {CPU_SOC IMEM DMEM} {
    set btot($b) 0
    set bscrub($b) 0
    foreach c {No_Effect Latent Wrong_Result Timed_Out Exception} {
        set bcat($b,$c) 0
    }
}
# Listas de tiempos/latencias de resumen (P1: wall_ms + desglose t_pre_inj/t_inj/t_post_inj/overhead)
set list_wall   {}
set list_dcyc   {}
set list_detect {}
set list_trap   {}

set list_t_faulty_ms {}
set list_t_pre_ms    {}
set list_t_inj_us    {}
set list_t_post_ms   {}
set list_t_over_ms   {}

for {set r 0} {$r < $num_runs} {incr r} {
    set t_run_start [clock milliseconds]
    set run_id [expr {$r + 1}]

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
        # Objetivo IMEM: sorteo uniforme sobre palabras activas y bit (0..38)
        set block  "IMEM"
        set widx   [lindex $imem_active_words [expr {int(rand() * $num_imem_words)}]]
        set wpath  "/tb_fi_soc/uut/imem/u_bram/mem\[$widx\]"
        set tlabel "imem.mem\[$widx\]"
        set bit    [expr {int(rand() * $mem_bits)}]
        set domain "imem"
    } else {
        # Objetivo DMEM: sorteo uniforme sobre palabras activas (.data/.bss + pila) y bit (0..38)
        set block  "DMEM"
        set widx   [lindex $dmem_active_words [expr {int(rand() * $num_dmem_words)}]]
        set wpath  "/tb_fi_soc/uut/dmem/u_bram/mem\[$widx\]"
        set tlabel "dmem.mem\[$widx\]"
        set bit    [expr {int(rand() * $mem_bits)}]
        set domain "dmem"
    }
    incr btot($block)

    # Ciclo de inyeccion aleatorio dentro de la ventana de ejecucion (warmup..done)
    set inj_cycle [expr {$g_warmup + int(rand() * $win_len)}]

    # Vamos al ciclo de inyeccion (desde snapshot mas cercano <= inj_cycle o desde 0) e inyectamos el SEU.
    # Marcas de tiempo P1 (us): t_pre_start (restart/load->inj_cycle), t_inj_start (Tcl), t_post_start (reanudacion)
    set t_pre_start [clock microseconds]
    set used_snap   [goto_cycle $inj_cycle]
    set t_inj_start [clock microseconds]
    inject_seu $wpath $bit
    set val_inj ""
    if {$block eq "IMEM" || $block eq "DMEM"} {
        set val_inj [get_value -radix hex $wpath]
    }
    set t_post_start [clock microseconds]

    # Medicion de latencia hasta primer evento de deteccion/correccion HW
    set detect_latency -1
    set det_src [check_detect_src]
    if {$det_src ne "none"} {
        set detect_latency 0
    } else {
        set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
        if {[get_value -radix unsigned /tb_fi_soc/done_flag] == 0 &&
            [get_value -radix unsigned /tb_fi_soc/trap_flag] == 0 &&
            $timeout_cycles > $cur_c} {
            arm_detect_trigger
            run [expr {($timeout_cycles - $cur_c) * 10}] ns
            set det_src [check_detect_src]
            if {$det_src ne "none"} {
                set detect_latency [expr {[get_value -radix unsigned /tb_fi_soc/cycle_cnt] - $inj_cycle}]
            }
            setup_stop_triggers
        }
    }

    # Dejamos correr hasta el final (done_flag=1 o trap_flag=1) o hasta timeout
    set cur_c [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    if {[get_value -radix unsigned /tb_fi_soc/done_flag] == 0 &&
        [get_value -radix unsigned /tb_fi_soc/trap_flag] == 0 &&
        $timeout_cycles > $cur_c} {
        run [expr {($timeout_cycles - $cur_c) * 10}] ns
    }

    # Desglose temporal P1 en us: t_ej_faulty = t_pre_inj + t_inj + t_post_inj; overhead = t_ej_faulty - t_ej
    set t_post_end     [clock microseconds]
    set t_pre_inj_us   [expr {$t_inj_start  - $t_pre_start}]
    set t_inj_us       [expr {$t_post_start - $t_inj_start}]
    set t_post_inj_us  [expr {$t_post_end   - $t_post_start}]
    set t_ej_faulty_us [expr {$t_post_end   - $t_pre_start}]
    set overhead_us    [expr {$t_ej_faulty_us - $g_ej_us}]

    # Oraculos finales; f(inal)_var
    set f_done   [get_value -radix unsigned /tb_fi_soc/done_flag]
    set f_trap   [get_value -radix unsigned /tb_fi_soc/trap_flag]
    set f_cause  [get_value -radix unsigned /tb_fi_soc/uut/cpu/trap_cause]
    set f_cycles [get_value -radix unsigned /tb_fi_soc/cycle_cnt]
    set f_ulen   [get_value -radix unsigned /tb_fi_soc/uart_len]
    set f_ubytes [get_value -radix hex      /tb_fi_soc/uart_bytes]
    set uart_match [expr {$f_ulen == $g_ulen && $f_ubytes eq $g_ubytes ? 1 : 0}]
    
    # Oráculo oficial en DMEM (ECC-aware si cfg_ecc=1): válido si estado es ok/sbe y dato 32b coincide
    set f_mem_res [capture_mem_result $res_w_start $res_w_end $cfg_ecc]
    set mem_res_match 1
    set n_res [llength $g_mem_res]
    for {set i 0} {$i < $n_res} {incr i} {
        set g_data [lindex [lindex $g_mem_res $i] 0]
        set f_pair [lindex $f_mem_res $i]
        set f_data [lindex $f_pair 0]
        set f_stat [lindex $f_pair 1]
        if {($f_stat ne "ok" && $f_stat ne "sbe") || $f_data != $g_data} {
            set mem_res_match 0
            break
        }
    }

    set delta_cycles [expr {$f_cycles - $g_cycles}]
    set trap_latency [expr {$f_trap == 1 ? ($f_cycles - $inj_cycle) : -1}]

    set f_arch   [capture_arch_state]
    set pc_match [expr {[lindex $f_arch 0] eq $g_pc ? 1 : 0}]
    set f_regs   [lindex $f_arch 1]
    set regs_phys_match 1
    for {set i 0} {$i < 31} {incr i} {
        if {[lindex $f_regs $i] ne [lindex $g_regs $i]} {
            set regs_phys_match 0
            break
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
        if {$scrubbed == 1} { incr bscrub($block) }
    }

    # Clasificacion Travessini (5 categorias):
    # - Wrong_Result usa el oráculo en DMEM (mem_res_match, ECC-aware)
    # - Si mem_res_match=1 pero uart_match=0 (ej. SEU en uart.cfg_divider), pasa a Latent
    if {$f_trap == 1} {
        set outcome "Exception"
    } elseif {$f_done == 0} {
        set outcome "Timed_Out"
    } elseif {$mem_res_match == 0} {
        set outcome "Wrong_Result"
    } elseif {$regs_phys_match == 1 && $pc_match == 1 && $mem_clean == 1 && $uart_match == 1} {
        set outcome "No_Effect"
    } else {
        set outcome "Latent"
    }
    incr cnt($outcome)
    incr bcat($block,$outcome)

    set wall_ms [expr {[clock milliseconds] - $t_run_start}]
    lappend list_wall $wall_ms
    lappend list_t_faulty_ms [expr {$t_ej_faulty_us / 1000.0}]
    lappend list_t_pre_ms    [expr {$t_pre_inj_us / 1000.0}]
    lappend list_t_inj_us    $t_inj_us
    lappend list_t_post_ms   [expr {$t_post_inj_us / 1000.0}]
    lappend list_t_over_ms   [expr {$overhead_us / 1000.0}]
    if {$f_done == 1 && $f_trap == 0} { lappend list_dcyc $delta_cycles }
    if {$detect_latency >= 0} {
        lappend list_detect $detect_latency
        if {[info exists det_cnt($det_src)]} { incr det_cnt($det_src) } else { set det_cnt($det_src) 1 }
    }
    if {$trap_latency >= 0} { lappend list_trap $trap_latency }

    puts $csv_fp [join [list \
        $run_id $cfg_tmr $cfg_ecc $base_seed $block $domain $tlabel $bit $inj_cycle \
        $outcome $mem_res_match $uart_match $regs_phys_match $pc_match $f_cause $scrubbed $det_src \
        $f_cycles $delta_cycles $detect_latency $trap_latency $wall_ms \
        $g_ej_us $t_pre_inj_us $t_inj_us $t_post_inj_us $t_ej_faulty_us \
        $g_cycles $overhead_us $used_snap] ","]
    flush $csv_fp

    puts [format {  [%3d/%3d] %-7s %-18s b=%2d @%5d (s=%2d) -> %-12s det=%-8s(%5d) dCyc=%+4d trap=%5d %4dms} \
        $run_id $num_runs $block $tlabel $bit $inj_cycle $used_snap $outcome $det_src $detect_latency $delta_cycles $trap_latency $wall_ms]
}

close $csv_fp
set total_s [expr {([clock milliseconds] - $t_campaign_start) / 1000.0}]

# 6. Resumen estadistico final
puts "\n=========================================================================="
puts [format {RESUMEN FINAL XSim (TMR=%d ECC=%d | N=%d | seed=%d | tiempo=%.2f s)} \
    $cfg_tmr $cfg_ecc $num_runs $base_seed $total_s]
puts "=========================================================================="
puts "Travessini global:"
foreach c {No_Effect Latent Wrong_Result Timed_Out Exception} {
    puts [format {  %-14s %3d (%5.1f%%)} $c $cnt($c) [expr {100.0 * $cnt($c) / $num_runs}]]
}

puts "\nDesglose por bloque:"
foreach b {CPU_SOC IMEM DMEM} {
    set extra ""
    if {$b eq "IMEM" || $b eq "DMEM"} { set extra " | scrubbed=$bscrub($b)" }
    puts [format {  %-7s (n=%3d): NoEff=%2d Lat=%2d Wrong=%2d Tout=%2d Exc=%2d%s} \
        $b $btot($b) $bcat($b,No_Effect) $bcat($b,Latent) $bcat($b,Wrong_Result) \
        $bcat($b,Timed_Out) $bcat($b,Exception) $extra]
}

puts "\nDetectores HW disparados:"
if {[array size det_cnt] == 0} {
    puts "  (ninguno)"
} else {
    foreach k [lsort [array names det_cnt]] {
        puts [format {  %-12s %3d} $k $det_cnt($k)]
    }
}

puts "\nMetricas temporales:"
puts [format {  %-22s        %8.2f ms  (Golden Run sin inyeccion)} "t_ej (Golden)" $g_ej_ms]
if {[llength $snap_table] > 0} {
    # Coste único de generación de checkpoints al inicio, amortizable entre las N corridas
    puts [format {  %-22s        %8.2f ms  (%d snapshots, coste unico)} "t_snap_gen" $t_snap_gen_ms [llength $snap_table]]
}
print_stat "t_ej_faulty"            $list_t_faulty_ms "ms"
print_stat "  |- t_pre_inj"         $list_t_pre_ms    "ms"
print_stat "  |- t_inj (Tcl)"       $list_t_inj_us    "us"
print_stat "  |- t_post_inj"        $list_t_post_ms   "ms"
print_stat "overhead (faulty-ej)"   $list_t_over_ms   "ms"
print_stat "wall_ms (corrida)"      $list_wall        "ms"
print_stat "delta_cycles (done=1)"  $list_dcyc        "cyc"
print_stat "detect_latency"         $list_detect      "cyc"
print_stat "trap_latency"           $list_trap        "cyc"
puts "CSV guardado en: $out_csv"

exit 0