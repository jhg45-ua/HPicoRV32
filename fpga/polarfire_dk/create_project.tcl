# ==============================================================================
# Proyecto: HPicoRV32 (Hardened PicoRV32)
# Script:   fpga/polarfire_dk/create_project.tcl
# Propósito: Crea el proyecto Libero SoC para PolarFire SoC Discovery Kit
#           (MPFS095T-1FCSG325E), genera PF_CCC_C0 (50 -> 100 MHz) y añade RTL/.pdc/.sdc
# Uso:      libero SCRIPT:fpga/polarfire_dk/create_project.tcl
#           (o Project -> Execute Script dentro de Libero SoC Pro)
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize "$script_dir/../.."]
set proj_dir   "$repo_root/build/libero"
set proj_name  "hpicorv32_pf"

if {[file exists $proj_dir]} {
    file delete -force $proj_dir
}

# 1. Crear proyecto para PolarFire SoC Discovery Kit (MPFS095T-1FCSG325E)
new_project \
    -location $proj_dir \
    -name $proj_name \
    -project_description {HPicoRV32 en Microchip PolarFire SoC Discovery Kit} \
    -block_mode 0 \
    -standalone_peripheral_initialization 0 \
    -instantiate_in_smartdesign 0 \
    -ondemand_build_dh 1 \
    -use_relative_path 0 \
    -linked_files_root_dir_env {} \
    -hdl {VERILOG} \
    -family {PolarFireSoC} \
    -die {MPFS095T} \
    -package {FCSG325} \
    -speed {-1} \
    -die_voltage {1.0} \
    -part_range {EXT} \
    -adv_options {IO_DEFT_STD:LVCMOS 1.8V} \
    -adv_options {RESTRICTPROBEPINS:1} \
    -adv_options {RESTRICTSPIPINS:0} \
    -adv_options {SYSTEM_CONTROLLER_SUSPEND_MODE:0} \
    -adv_options {TEMPR:EXT} \
    -adv_options {VCCI_1.2_VOLTR:EXT} \
    -adv_options {VCCI_1.5_VOLTR:EXT} \
    -adv_options {VCCI_1.8_VOLTR:EXT} \
    -adv_options {VCCI_2.5_VOLTR:EXT} \
    -adv_options {VCCI_3.3_VOLTR:EXT} \
    -adv_options {VOLTR:EXT}

# 2. Generar PLL PF_CCC_C0: 50 MHz (REF_CLK_0) -> 100 MHz (OUT0_FABCLK_0)
create_and_configure_core -core_vlnv {Actel:SgCore:PF_CCC:*} -component_name {PF_CCC_C0} -params {\
    "GL0_0_FABCLK_USED:true" \
    "GL0_0_IS_USED:true" \
    "GL0_0_OUT_FREQ:100" \
    "PLL_FB_CLK_0:GL0_0" \
    "PLL_FEEDBACK_MODE_0:Post-VCO" \
    "PLL_IN_FREQ_0:50" \
    "PLL_RESET_ON_LOCK_0:true" \
    "PLL_VCO_MODE_0:MIN_JITTER" \
}

# 3. Importar RTL sintetizable y wrapper de placa (un create_links por archivo)
set rtl_files [concat \
    [glob -nocomplain "$repo_root/rtl/core/*.v"] \
    [glob -nocomplain "$repo_root/rtl/mem/*.v"] \
    [glob -nocomplain "$repo_root/rtl/periph/*.v"] \
    [glob -nocomplain "$repo_root/rtl/top/*.v"] \
    [list "$script_dir/polarfire_dk_top.v"] \
]
foreach f $rtl_files {
    create_links -hdl_source $f
}

# 4. Copiar firmware.hex a synthesis/ para que Synplify resuelva $readmemh("firmware.hex", mem)
set hex_src "$repo_root/build/firmware.hex"
if {[file exists $hex_src]} {
    file mkdir "$proj_dir/synthesis"
    file copy -force $hex_src "$proj_dir/synthesis/firmware.hex"
    puts "INFO: Copiado $hex_src -> $proj_dir/synthesis/firmware.hex"
} else {
    puts "WARNING: No existe $hex_src (ejecuta primero: make sw APP=counter)"
}

# 5. Importar restricciones físicas (.pdc) y de reloj (.sdc)
create_links -io_pdc "$script_dir/polarfire_dk.pdc"
create_links -sdc    "$script_dir/polarfire_dk.sdc"

# 6. Establecer módulo raíz y asociar restricciones al flujo de síntesis / P&R
build_design_hierarchy
set_root -module {polarfire_dk_top::work}

organize_tool_files -tool {SYNTHESIZE} \
    -file "$script_dir/polarfire_dk.sdc" \
    -module {polarfire_dk_top::work} \
    -input_type {constraint}

organize_tool_files -tool {PLACEROUTE} \
    -file "$script_dir/polarfire_dk.pdc" \
    -file "$script_dir/polarfire_dk.sdc" \
    -module {polarfire_dk_top::work} \
    -input_type {constraint}

organize_tool_files -tool {VERIFYTIMING} \
    -file "$script_dir/polarfire_dk.sdc" \
    -module {polarfire_dk_top::work} \
    -input_type {constraint}

save_project

puts "INFO: Proyecto Libero generado en $proj_dir/$proj_name.prjx"
puts "INFO: Revisa en GUI el log de Synplify Pro para:"
puts "INFO:   1) Inferencia de cpuregs (uSRAM vs FFs) y preservacion TMR (syn_preserve)."
puts "INFO:   2) Inicializacion de IMEM (LSRAM) para carga en placa."
