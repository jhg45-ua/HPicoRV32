# ==============================================================================
# Fragmento de build específico para CoreMark (incluido por sw/Makefile)
# Compila el núcleo directamente desde el submódulo solo lectura external/coremark
# ==============================================================================

COREMARK_DIR := ../external/coremark

APP_SRCS += \
	$(COREMARK_DIR)/core_list_join.c \
	$(COREMARK_DIR)/core_main.c \
	$(COREMARK_DIR)/core_matrix.c \
	$(COREMARK_DIR)/core_state.c \
	$(COREMARK_DIR)/core_util.c

APP_HDRS += $(COREMARK_DIR)/coremark.h

# -Iapps/coremark primero para que #include "core_portme.h" resuelva nuestro port
CFLAGS += -Iapps/coremark -I$(COREMARK_DIR)