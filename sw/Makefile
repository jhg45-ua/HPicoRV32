# ==============================================================================
# Makefile de Firmware — HPicoRV32 (Hardened PicoRV32)
# Compila sw/boot/crt0.S y sw/apps/$(APP)/, generando ../build/firmware.hex
# ==============================================================================

TOOLCHAIN ?= riscv64-unknown-elf-
BUILD_DIR := ../build
IMEM_WORDS ?= 8192
DMEM_WORDS ?= 2048

# Aplicación en sw/apps/$(APP)/ y flag de simulación rápida
APP       ?= counter
SIM_FAST  ?= 0
ECC       ?= 1
DEBUG_SW  ?= 0
MAKEHEX_FLAGS := $(if $(filter 1,$(ECC)),--ecc,)

CFLAGS    := -Os -mabi=ilp32 -march=rv32i -ffreestanding -nostdlib --std=gnu99
ifeq ($(SIM_FAST),1)
CFLAGS    += -DSIM_FAST
endif
ifeq ($(DEBUG_SW),1)
CFLAGS    += -g
endif

LDS_GEN   := $(BUILD_DIR)/sections.ld
LDFLAGS   := -Wl,-Bstatic,-T,$(LDS_GEN)$(if $(filter 1,$(DEBUG_SW)),,--strip-debug)
LIBS      := -lgcc

CRT0        := boot/crt0.S
LDS         := boot/sections.ld
COMMON_HDRS := $(wildcard common/*.h)
APP_SRCS    := $(wildcard apps/$(APP)/*.c)
APP_HDRS    := $(wildcard apps/$(APP)/*.h)
APP_MK      := $(wildcard apps/$(APP)/app.mk)
-include $(APP_MK)
MAKEHEX     := common/makehex.py

ifeq ($(APP_SRCS),)
$(error No se encontraron fuentes .c en sw/apps/$(APP)/)
endif

.PHONY: all clean force_cfg

all: $(BUILD_DIR)/firmware.hex

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

# Registra configuración activa para recompilar automáticamente si cambia algún parámetro
CFG_FILE := $(BUILD_DIR)/.sw_cfg
$(CFG_FILE): force_cfg | $(BUILD_DIR)
	@echo "APP=$(APP) SIM_FAST=$(SIM_FAST) ECC=$(ECC) DEBUG_SW=$(DEBUG_SW) IMEM_WORDS=$(IMEM_WORDS) DMEM_WORDS=$(DMEM_WORDS)" > $@.tmp
	@cmp -s $@.tmp $@ 2>/dev/null || mv $@.tmp $@
	@rm -f $@.tmp

# Preprocesa sections.ld con el tamaño actual de IMEM/DMEM
$(LDS_GEN): $(LDS) $(CFG_FILE) | $(BUILD_DIR)
	$(TOOLCHAIN)gcc -E -P -x c -DIMEM_WORDS=$(IMEM_WORDS) -DDMEM_WORDS=$(DMEM_WORDS) $(LDS) -o $@

# Firmware autónomo Harvard (código + .rodata en IMEM, datos + pila en DMEM)
$(BUILD_DIR)/$(APP).elf: $(CRT0) $(APP_SRCS) $(APP_HDRS) $(APP_MK) $(COMMON_HDRS) $(LDS_GEN) $(CFG_FILE) | $(BUILD_DIR)
	$(TOOLCHAIN)gcc $(CFLAGS) $(CRT0) $(APP_SRCS) \
		$(LDFLAGS),-Map,$(BUILD_DIR)/$(APP).map $(LIBS) -o $@
	@$(TOOLCHAIN)size $@

$(BUILD_DIR)/$(APP).bin: $(BUILD_DIR)/$(APP).elf
	$(TOOLCHAIN)objcopy -O binary $< $@

$(BUILD_DIR)/firmware.hex: $(BUILD_DIR)/$(APP).bin $(MAKEHEX) $(CFG_FILE)
	python3 $(MAKEHEX) $< $(IMEM_WORDS) $(MAKEHEX_FLAGS) > $@

clean:
	rm -f $(BUILD_DIR)/*.elf $(BUILD_DIR)/*.bin $(BUILD_DIR)/*.hex $(BUILD_DIR)/*.map $(BUILD_DIR)/*.ld