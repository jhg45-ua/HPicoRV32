#ifndef IMEM_WORDS
#define IMEM_WORDS 8192
#endif
#ifndef DMEM_WORDS
#define DMEM_WORDS 2048
#endif

MEMORY {
    IMEM (rx) : ORIGIN = 0x00000000,       LENGTH = (IMEM_WORDS * 4)
    DMEM (rw) : ORIGIN = (IMEM_WORDS * 4), LENGTH = (DMEM_WORDS * 4)
}

SECTIONS {
    .text : {
        *(.init)
        *(.text*)
        *(.rodata*)
        *(.srodata*)
        . = ALIGN(4);
        _etext = .;
    } > IMEM

    .data : AT(_etext) {
        . = ALIGN(4);
        _sdata = .;
        *(.data*)
        *(.sdata*)
        . = ALIGN(4);
        _edata = .;
    } > DMEM

    .bss (NOLOAD) : {
        . = ALIGN(4);
        _sbss = .;
        *(.bss*)
        *(.sbss*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > DMEM

    _estack = ORIGIN(DMEM) + LENGTH(DMEM);
}