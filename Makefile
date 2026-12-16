# ==============================================================================
# Makefile raíz — HPicoRV32 (Hardened PicoRV32)
# ==============================================================================

BUILD_DIR   := build
VIVADO_DIR  := $(BUILD_DIR)/vivado
OPENXC7_DIR := $(BUILD_DIR)/openxc7
TCL_DIR     := fpga/nexys_a7
XDC_FILE    := $(TCL_DIR)/Nexys-A7-100T-Master.xdc

RTL_SRCS    := $(wildcard rtl/core/*.v rtl/debug/*.v rtl/mem/*.v rtl/periph/*.v rtl/top/*.v)
TB          ?= tb/tb_soc.v
APP         ?= counter
# Si vale 1, define -DSIM_FAST en sw/Makefile para acortar HEARTBEAT_DELAY y acelerar UART en simulación
SIM_FAST    ?= 0
DEBUG_SW    ?= 0
DEBUG       ?= 0
# Si vale 1, genera firmware.hex de 39 bits (Hsiao ECC); si vale 0, de 32 bits sin ECC
ECC         ?= 1
# Tamaño por defecto de memorias Harvard (en palabras de 32 bits): 8192 = 32 KB IMEM, 2048 = 8 KB DMEM
IMEM_WORDS  ?= 8192
DMEM_WORDS  ?= 2048
# Plusargs opcionales pasados al simulador
SIM_ARGS    ?=

SYNTH       ?= vivado
FPGA_PART   := xc7a100tcsg324-1
FPGA_DIE    := xc7a100t
FPGA_FAMILY := artix7
CHIPDB_DIR  ?= $(HOME)/.cache/openxc7
CHIPDB_BIN  := $(CHIPDB_DIR)/chipdb-$(FPGA_PART).bin
NEXTPNR_FLAGS ?=

ifeq ($(SYNTH),openxc7)
BIT_FILE := $(OPENXC7_DIR)/hpicorv32.bit
else
BIT_FILE := $(VIVADO_DIR)/hpicorv32.bit
endif

SIM         ?= iverilog
TRACE       ?= 1
TB_TOP      ?= $(basename $(notdir $(TB)))
VLT_PROCASSINIT_FLAG := $(shell verilator -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)
VLT_WARN_FLAGS := -Wno-DECLFILENAME -Wno-UNUSED -Wno-UNDRIVEN -Wno-PINCONNECTEMPTY \
	-Wno-PINMISSING -Wno-BLKSEQ -Wno-GENUNNAMED $(VLT_PROCASSINIT_FLAG) \
	-Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET

.PHONY: help sw sim wave lint synth vivado-gui prog clean

help:
	@echo "Comandos disponibles en HPicoRV32:"
	@echo "  make sw [APP=counter] [SIM_FAST=1|0] [IMEM_WORDS=8192] [DMEM_WORDS=2048] -> Compila sw/apps/<APP> y genera build/firmware.hex"
	@echo "  make sim [TB=...] [APP=...] [SIM=iverilog|verilator] [TRACE=1|0] -> Compila firmware y simula RTL"
	@echo "  make wave                                              -> Abre build/dump.vcd en Surfer"
	@echo "  make lint                                              -> Comprueba sintaxis y reglas RTL con Verilator"
	@echo "  make synth [SYNTH=vivado|openxc7]                      -> Síntesis, P&R y bitstream"
	@echo "  make vivado-gui                                        -> Genera el .xpr y abre la interfaz gráfica de Vivado"
	@echo "  make prog [SYNTH=vivado|openxc7]                       -> Programa la Nexys A7 usando openFPGALoader"
	@echo "  make clean                                             -> Elimina la carpeta build/"

sw:
	@mkdir -p $(BUILD_DIR)
	$(MAKE) -C sw APP=$(APP) SIM_FAST=$(SIM_FAST) ECC=$(ECC) DEBUG_SW=$(DEBUG_SW) IMEM_WORDS=$(IMEM_WORDS) DMEM_WORDS=$(DMEM_WORDS)

SIM_DEPS := $(if $(filter tb/tb_soc.v,$(TB)),sw,)
sim: $(SIM_DEPS)
	@mkdir -p $(BUILD_DIR)
ifeq ($(SIM), verilator)
	verilator --binary $(if $(filter 1,$(TRACE)),--trace,) -j 0 $(VLT_WARN_FLAGS) \
		-DDEF_IMEM_WORDS=$(IMEM_WORDS) -DDEF_DMEM_WORDS=$(DMEM_WORDS) \
		--Mdir $(BUILD_DIR)/vlt_$(TB_TOP) --top-module $(TB_TOP) $(TB) $(RTL_SRCS)
	./$(BUILD_DIR)/vlt_$(TB_TOP)/V$(TB_TOP) $(SIM_ARGS)
else ifeq ($(SIM), iverilog)
	iverilog -g2001 -DDEF_IMEM_WORDS=$(IMEM_WORDS) -DDEF_DMEM_WORDS=$(DMEM_WORDS) \
		-o $(BUILD_DIR)/sim.out $(TB) $(RTL_SRCS)
	vvp $(BUILD_DIR)/sim.out $(SIM_ARGS)
else
	$(error Simulador no soportado: '$(SIM)'. Usa SIM=iverilog o SIM=verilator)
endif

wave:
	surfer $(BUILD_DIR)/dump.vcd &

lint:
	verilator --lint-only -Wall $(VLT_WARN_FLAGS) \
		-GIMEM_WORDS=$(IMEM_WORDS) -GDMEM_WORDS=$(DMEM_WORDS) --top-module soc $(RTL_SRCS)

$(CHIPDB_BIN):
	@if [ -z "$$NEXTPNR_XILINX_DIR" ] || [ -z "$$PRJXRAY_DB_DIR" ]; then \
		echo "Error: carga primero el entorno con 'source /opt/openxc7/export.sh'"; exit 1; \
	fi
	@mkdir -p $(CHIPDB_DIR)
	python3 "$$NEXTPNR_XILINX_DIR/share/nextpnr/himbaechel/uarch/xilinx/gen/xilinx_gen.py" \
		--xray "$$PRJXRAY_DB_DIR/$(FPGA_FAMILY)" --device $(FPGA_DIE) \
		--bba $(CHIPDB_DIR)/chipdb-$(FPGA_DIE).bba
	bbasm -l $(CHIPDB_DIR)/chipdb-$(FPGA_DIE).bba $@.tmp
	mv $@.tmp $@
	@rm -f $(CHIPDB_DIR)/chipdb-$(FPGA_DIE).bba

ifeq ($(SYNTH),openxc7)
BSCAN_SRCS := external/hazard3/hdl/debug/dtm/hazard3_xilinx7_jtag_dtm.v \
              external/hazard3/hdl/debug/dtm/hazard3_jtag_dtm_core.v \
              external/hazard3/hdl/debug/cdc/hazard3_apb_async_bridge.v \
              external/hazard3/hdl/debug/cdc/hazard3_sync_1bit.v

ifeq ($(DEBUG),1)
OPENXC7_YOSYS_READ := read_verilog -lib +/xilinx/cells_sim.v +/xilinx/cells_xtra.v; \
                      read_verilog -DDEBUG_USE_BSCAN $(abspath $(RTL_SRCS)); \
                      read_verilog $(abspath $(BSCAN_SRCS)); \
                      chparam -set ENABLE_DEBUG 1 soc;
else
OPENXC7_YOSYS_READ := read_verilog $(abspath $(RTL_SRCS));
endif

synth: sw $(CHIPDB_BIN)
	@if [ -z "$$PRJXRAY_DB_DIR" ]; then \
		echo "Error: carga primero el entorno con 'source /opt/openxc7/export.sh'"; exit 1; \
	fi
	@mkdir -p $(OPENXC7_DIR)
	cp $(BUILD_DIR)/firmware.hex $(OPENXC7_DIR)/firmware.hex
# Propaga 'keep' desde los registros TMR (* keep *) hacia sus celdas FF antes de opt_merge
	cd $(OPENXC7_DIR) && yosys -l yosys.log -Q \
		-p '$(OPENXC7_YOSYS_READ) hierarchy -check -top soc; proc; setattr -set keep 1 a:keep %ci1 t:*dff* %i; synth_xilinx -flatten -abc9 -arch xc7 -top soc; write_json soc.json'
	nextpnr-xilinx --chipdb $(CHIPDB_BIN) \
		--xdc $(XDC_FILE) \
		--json $(OPENXC7_DIR)/soc.json \
		--fasm $(OPENXC7_DIR)/soc.fasm \
		$(NEXTPNR_FLAGS) \
		-l $(OPENXC7_DIR)/nextpnr.log
	fasm2frames --db-root "$$PRJXRAY_DB_DIR/$(FPGA_FAMILY)" \
		--part $(FPGA_PART) $(OPENXC7_DIR)/soc.fasm $(OPENXC7_DIR)/soc.frames
	xc7frames2bit --part_file "$$PRJXRAY_DB_DIR/$(FPGA_FAMILY)/$(FPGA_PART)/part.yaml" \
		--part_name $(FPGA_PART) \
		--frm_file $(OPENXC7_DIR)/soc.frames \
		--output_file $(OPENXC7_DIR)/hpicorv32.bit
else
synth: sw
	@mkdir -p $(VIVADO_DIR)
	HPICORV32_DEBUG=$(DEBUG) vivado -mode batch \
		-source $(TCL_DIR)/build.tcl \
		-log $(VIVADO_DIR)/build.log \
		-journal $(VIVADO_DIR)/build.jou
endif

vivado-gui: sw
	@mkdir -p $(VIVADO_DIR)
	HPICORV32_DEBUG=$(DEBUG) vivado -mode batch \
		-source $(TCL_DIR)/create_project.tcl \
		-log $(VIVADO_DIR)/create.log \
		-journal $(VIVADO_DIR)/create.jou
	vivado $(VIVADO_DIR)/hpicorv32.xpr \
		-log $(VIVADO_DIR)/gui.log \
		-journal $(VIVADO_DIR)/gui.jou &

prog:
	openFPGALoader -b nexys_a7_100 $(BIT_FILE)

clean:
	rm -rf $(BUILD_DIR)
