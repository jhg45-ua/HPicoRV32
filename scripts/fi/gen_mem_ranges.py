"""Extrae los rangos de palabras activas en IMEM y DMEM desde un .elf (objdump -h).

Salida TSV (una fila por sección ALLOC con tamaño > 0):
  mem	section	vma_hex	size_bytes	w_start	w_end
"""

import argparse
import re
import subprocess
from pathlib import Path

# Captura la primera línea de cada sección en `objdump -h`:
#   Idx Name Size VMA LMA FileOff Algn
SEC_RE = re.compile(
    r"^\s*\d+\s+(\S+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+"
)

def parse_elf_sections(elf_path: Path, objdump_bin: str):
    """Ejecuta objdump -h y devuelve lista de (name, vma, lma, size, flags) con ALLOC y size > 0."""
    out = subprocess.check_output([objdump_bin, "-h", str(elf_path)], text=True)
    lines = out.splitlines()
    sections = []
    i = 0
    while i < len(lines):
        m = SEC_RE.match(lines[i])
        if m and (i + 1) < len(lines):
            name = m.group(1)
            size = int(m.group(2), 16)
            vma = int(m.group(3), 16)
            lma = int(m.group(4), 16)
            flags = {f.strip() for f in lines[i + 1].split(",")}
            # Solo secciones ALLOC con tamaño > 0 (.text/.rodata/.data/.bss), excluyendo metadatos (.comment, etc.)
            if "ALLOC" in flags and size > 0:
                sections.append((name, vma, lma, size, flags))
            i += 2
        else:
            i += 1
    return sections

def map_sections_to_words(sections, imem_base, imem_words, dmem_base, dmem_words):
    """Mapea cada sección ALLOC a índices de palabra (32b) en IMEM o DMEM según su VMA."""
    imem_end = imem_base + imem_words * 4
    dmem_end = dmem_base + dmem_words * 4
    rows = []

    for name, vma, _lma, size, _flags in sections:
        # Usa el último byte inclusivo y VMA (no LMA) para no perder bytes no alineados a 4B
        # ni contar la imagen inicial de .data en IMEM ya copiada por crt0.S antes de warmup_cycle
        end_byte = vma + size - 1
        if imem_base <= vma and end_byte < imem_end:
            mem = "IMEM"
            base = imem_base
        elif dmem_base <= vma and end_byte < dmem_end:
            mem = "DMEM"
            base = dmem_base
        else:
            raise SystemExit(
                f"ERROR: sección '{name}' [0x{vma:08x}..0x{end_byte:08x}] fuera de IMEM/DMEM"
            )
        w_start = (vma - base) // 4
        w_end = (end_byte - base) // 4
        rows.append((mem, name, vma, size, w_start, w_end))
    return rows

def main():
    # Geometría física por defecto (32 KB IMEM + 8 KB DMEM, sobreescribible al escalar)
    ap = argparse.ArgumentParser(description="Extrae rangos activos de IMEM/DMEM desde un .elf")
    ap.add_argument("--elf", required=True, type=Path, help="Ruta al ejecutable .elf")
    ap.add_argument("--out", type=Path, default=Path("build/fi_targets/mem_ranges.tsv"))
    ap.add_argument("--objdump", default="riscv64-unknown-elf-objdump")
    ap.add_argument("--imem-base", type=lambda x: int(x, 0), default=0x00000000)
    ap.add_argument("--imem-words", type=int, default=8192)
    ap.add_argument("--dmem-base", type=lambda x: int(x, 0), default=None)
    ap.add_argument("--dmem-words", type=int, default=2048)
    args = ap.parse_args()
    if args.dmem_base is None:
        args.dmem_base = args.imem_base + args.imem_words * 4

    sections = parse_elf_sections(args.elf, args.objdump)
    rows = map_sections_to_words(
        sections, args.imem_base, args.imem_words, args.dmem_base, args.dmem_words
    )

    # Escribe el TSV consumido por run_xsim_fi.tcl cuando FI_MEM_SCOPE=active
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", encoding="utf-8") as f:
        for mem, name, vma, size, ws, we in rows:
            f.write(f"{mem}\t{name}\t0x{vma:08x}\t{size}\t{ws}\t{we}\n")

    # Resumen estático deduplicado; la pila dinámica [sp_min.._estack) se suma tras el Golden Run
    imem_set = {w for m, _, _, _, ws, we in rows if m == "IMEM" for w in range(ws, we + 1)}
    dmem_set = {w for m, _, _, _, ws, we in rows if m == "DMEM" for w in range(ws, we + 1)}

    print(f"[ELF] {args.elf} -> {args.out}")
    for mem, name, vma, size, ws, we in rows:
        print(f"  {mem:4s} {name:<10s} VMA=0x{vma:08x} size={size:5d} B -> words [{ws}..{we}] ({we - ws + 1} w)")
    print(f"  Resumen estático: IMEM={len(imem_set)}/{args.imem_words} ({100*len(imem_set)/args.imem_words:.1f}%) | "
          f"DMEM={len(dmem_set)}/{args.dmem_words} ({100*len(dmem_set)/args.dmem_words:.1f}%) (+ pila dinámica)")


if __name__ == "__main__":
    main()