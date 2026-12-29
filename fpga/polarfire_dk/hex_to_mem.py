#!/usr/bin/env python3
"""Convierte build/firmware.hex ($readmemh, 39b en hex) a formato binario .mem de Libero.

Libero (MSCBIN001) exige que cada línea tenga un número de bits múltiplo de 8 (bytes),
por lo que una palabra de 39 bits se rellena con '0' en el MSB hasta 40 bits (5 bytes).

Uso:
    python3 fpga/polarfire_dk/hex_to_mem.py [build/firmware.hex] [build/libero/firmware.mem] [width=39]
"""
import sys
from pathlib import Path


def main() -> int:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "build/firmware.hex")
    dst = Path(sys.argv[2] if len(sys.argv) > 2 else "build/libero/firmware.mem")
    width = int(sys.argv[3] if len(sys.argv) > 3 else 39)
    padded_width = ((width + 7) // 8) * 8

    if not src.exists():
        print(f"ERROR: No existe {src}", file=sys.stderr)
        return 1

    lines = []
    for lineno, raw in enumerate(src.read_text().splitlines(), start=1):
        word = raw.strip()
        if not word:
            continue
        val = int(word, 16)
        if val >= (1 << width):
            print(f"ERROR: Línea {lineno} excede {width} bits: {word}", file=sys.stderr)
            return 1
        lines.append(format(val, f"0{padded_width}b"))

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text("\n".join(lines) + "\n")
    print(f"OK: {len(lines)} palabras ({width}b -> {padded_width}b, {padded_width // 8} bytes/línea) -> {dst}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
