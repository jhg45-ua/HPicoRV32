# ==============================================================================
# Proyecto: HPicoRV32 (Hardened PicoRV32)
# Script:   fpga/polarfire_dk/sim_questa.tcl
# Propósito: Compila y simula el RTL y un testbench en Questa (desde la raíz)
# Uso:      make sw APP=counter SIM_FAST=1
#           vsim -c -do fpga/polarfire_dk/sim_questa.tcl
# Variables de entorno opcionales:
#   TB_TOP=tb_soc | IMEM_WORDS=8192 | DMEM_WORDS=2048 | PLUSARGS=""
#   GUI=1 (si vale 1 no hace quit -f al final)
# ==============================================================================

onbreak {resume}
onerror {quit -f -code 1}

proc get_env {name default_val} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return $default_val
}

# En Questa 'vsim -do', [info script] suele devolver "" (y apunta a /mtitcl/vsim),
# por lo que usamos [pwd] validando que sea la raíz del repositorio.
set repo_root [file normalize [pwd]]
if {![file exists "$repo_root/rtl/top/soc.v"]} {
    puts "ERROR: Ejecuta este script desde la raíz del repo HPicoRV32 (directorio actual: $repo_root)"
    quit -f -code 1
}

set work_dir   "$repo_root/build/questa/work"
set tb_top     [get_env TB_TOP     "tb_soc"]
set imem_words [get_env IMEM_WORDS 8192]
set dmem_words [get_env DMEM_WORDS 2048]
set plusargs   [get_env PLUSARGS   ""]
set gui_mode   [get_env GUI        0]

set tb_file "$repo_root/tb/${tb_top}.v"
if {![file exists $tb_file]} {
    puts "ERROR: No se encontró el testbench $tb_file"
    quit -f -code 1
}

set hex_file "$repo_root/build/firmware.hex"
if {$tb_top eq "tb_soc" && ![file exists $hex_file]} {
    puts "ERROR: Falta $hex_file. Ejecuta primero: make sw APP=counter SIM_FAST=1"
    quit -f -code 1
}

# 1. Crear biblioteca de trabajo limpia en build/questa/work
file mkdir "$repo_root/build/questa"
if {[file exists $work_dir]} {
    file delete -force $work_dir
}
vlib $work_dir
vmap work $work_dir

# 2. Recopilar RTL sintetizable (mismo conjunto que Makefile / Vivado)
set rtl_files [concat \
    [glob -nocomplain "$repo_root/rtl/core/*.v"] \
    [glob -nocomplain "$repo_root/rtl/mem/*.v"] \
    [glob -nocomplain "$repo_root/rtl/periph/*.v"] \
    [glob -nocomplain "$repo_root/rtl/top/*.v"] \
]

puts "=== HPicoRV32 Questa Sim ==="
puts "Top:        $tb_top"
puts "IMEM_WORDS: $imem_words | DMEM_WORDS: $dmem_words"
puts "Firmware:   $hex_file"

# 3. Compilar RTL + testbench (Verilog-2001)
set vlog_cmd [list vlog -quiet -work work -vlog01compat \
    "+define+DEF_IMEM_WORDS=$imem_words" \
    "+define+DEF_DMEM_WORDS=$dmem_words"]
foreach f $rtl_files {
    lappend vlog_cmd $f
}
lappend vlog_cmd $tb_file
eval $vlog_cmd

# 4. Elaborar y simular
set vsim_cmd [list vsim -lib work -voptargs=+acc]
if {$gui_mode != 1} {
    lappend vsim_cmd -c
}
lappend vsim_cmd $tb_top
if {$plusargs ne ""} {
    foreach arg $plusargs {
        lappend vsim_cmd $arg
    }
}
eval $vsim_cmd

run -all

if {$gui_mode != 1} {
    quit -f
}
