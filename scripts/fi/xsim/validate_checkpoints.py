#!/usr/bin/env python3
"""Valida P2.2: compara resultados de campaña XSim desde ciclo 0 vs. checkpoints.

Ejecuta dos campañas idénticas (misma semilla, N y configs):
  - Base: --checkpoints 0 (todas las corridas desde ciclo 0)
  - Ckpt: --checkpoints K (segunda mitad / tramos desde snapshot)
y verifica coincidencia exacta en todas las columnas deterministas del CSV,
asegurando al menos 10 casos arrancados desde snapshot.

Uso:
  python3 scripts/fi/xsim/validate_checkpoints.py --runs 25 --seed 42 --configs 1,1 0,0 --checkpoints 2
"""

import argparse
import csv
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
LAUNCHER = REPO_ROOT / "scripts" / "fi" / "xsim" / "run_campaing.py"
VAL_DIR = REPO_ROOT / "build" / "xsim" / "val_ckpt"

# Columnas deterministas que deben coincidir 100 % entre ciclo 0 y snapshot
CHECK_COLS = (
    "block", "domain", "target", "bit", "inj_cycle",
    "outcome", "uart_match", "regs_phys_match", "pc_match",
    "trap_cause", "scrubbed", "detect_src",
    "final_cycles", "delta_cycles", "detect_latency", "trap_latency",
)


def run_launcher(runs, seed, app, configs, checkpoints, out_dir, skip_build,
                 imem_words, dmem_words, golden_max_us):
    """Ejecuta run_campaing.py con el modo de checkpoints y carpeta indicados."""
    cmd = [
        sys.executable, str(LAUNCHER),
        "--runs", str(runs),
        "--seed", str(seed),
        "--app", app,
        "--checkpoints", str(checkpoints),
        "--out-dir", str(out_dir),
        "--imem-words", str(imem_words),
        "--dmem-words", str(dmem_words),
        "--golden-max-us", str(golden_max_us),
        "--configs", *configs,
    ]
    if skip_build:
        cmd.append("--skip-build")
    print("+", " ".join(cmd), flush=True)
    subprocess.run(cmd, cwd=REPO_ROOT, check=True)


def load_csv(path: Path):
    """Carga todas las filas de un CSV de campaña como lista de diccionarios."""
    with path.open("r", encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def compare_pair(cfg: str, base_csv: Path, ckpt_csv: Path, min_cases: int):
    """Compara bit a bit la campaña base (ciclo 0) frente a checkpoints y reporta speedup."""
    base_rows = load_csv(base_csv)
    ckpt_rows = load_csv(ckpt_csv)
    if len(base_rows) != len(ckpt_rows):
        print(f"FAIL [{cfg}]: distinto número de filas ({len(base_rows)} vs {len(ckpt_rows)})")
        return False

    diffs = 0
    ckpt_cases = []
    base_all_ms, ckpt_all_ms = [], []
    base_c_ms, ckpt_c_ms = [], []

    for b, c in zip(base_rows, ckpt_rows):
        b_ms = int(b["t_ej_faulty_us"]) / 1000.0
        c_ms = int(c["t_ej_faulty_us"]) / 1000.0
        base_all_ms.append(b_ms)
        ckpt_all_ms.append(c_ms)

        row_diffs = [(col, b[col], c[col]) for col in CHECK_COLS if b[col] != c[col]]
        if row_diffs:
            diffs += 1
            print(f"  DIFF [{cfg}] run={b['run_id']} (snap={c['snap_slot']}): {row_diffs}")

        if int(c["snap_slot"]) >= 0:
            base_c_ms.append(b_ms)
            ckpt_c_ms.append(c_ms)
            ckpt_cases.append((b, c, b_ms, c_ms, len(row_diffs) == 0))

    print(f"\n=== VALIDACIÓN P2.2 [{cfg}] | Total={len(base_rows)} | Desde snapshot={len(ckpt_cases)} ===")
    print(f"  {'Run':>3} {'Blk':<7} {'Target':<18} {'Bit':>3} {'@Cycle':>7} {'Slot':>4} "
          f"{'Outcome':<12} {'Det(cyc)':>12} {'Base(ms)':>9} {'Ckpt(ms)':>9} {'OK':>4}")
    print("  " + "-" * 97)
    for b, c, b_ms, c_ms, ok in ckpt_cases:
        det_str = f"{c['detect_src']}({c['detect_latency']})"
        print(f"  {int(c['run_id']):>3d} {c['block']:<7} {c['target']:<18} {int(c['bit']):>3d} "
              f"{int(c['inj_cycle']):>7d} {int(c['snap_slot']):>4d} {c['outcome']:<12} "
              f"{det_str:>12} {b_ms:>9.1f} {c_ms:>9.1f} {'PASS' if ok else 'FAIL':>4}")

    if ckpt_cases:
        avg_b = sum(base_c_ms) / len(base_c_ms)
        avg_c = sum(ckpt_c_ms) / len(ckpt_c_ms)
        avg_ba = sum(base_all_ms) / len(base_all_ms)
        avg_ca = sum(ckpt_all_ms) / len(ckpt_all_ms)
        print(f"  Speedup en corridas con snapshot: {avg_b:.1f} ms -> {avg_c:.1f} ms ({avg_b/avg_c:.2f}x)")
        print(f"  Speedup medio global (N={len(base_rows)}):      {avg_ba:.1f} ms -> {avg_ca:.1f} ms ({avg_ba/avg_ca:.2f}x)")

    ok_count = len(ckpt_cases) >= min_cases
    if not ok_count:
        print(f"  AVISO [{cfg}]: solo {len(ckpt_cases)} casos usaron snapshot (mínimo pedido: {min_cases}). Sube --runs.")
    passed = (diffs == 0) and ok_count
    print(f"  RESULTADO [{cfg}]: {'PASS' if passed else 'FAIL'} (diferencias={diffs})")
    return passed


def main():
    ap = argparse.ArgumentParser(description="Validación bit a bit P2.2 (ciclo 0 vs checkpoints)")
    ap.add_argument("-n", "--runs", type=int, default=25, help="Corridas totales (def: 25 -> ~12 en 2ª mitad)")
    ap.add_argument("-s", "--seed", type=int, default=42, help="Semilla reproducible (def: 42)")
    ap.add_argument("-a", "--app", default="vec_sum", help="Aplicación (def: vec_sum)")
    ap.add_argument("-c", "--configs", nargs="+", default=["1,1", "0,0"], help="Configs a validar (def: 1,1 0,0)")
    ap.add_argument("-k", "--checkpoints", type=int, default=2, help="Número de tramos a validar (def: 2)")
    ap.add_argument("--min-cases", type=int, default=10, help="Mínimo de casos desde snapshot (def: 10)")
    ap.add_argument("--imem-words", type=int, default=8192, help="Palabras IMEM (def: 8192)")
    ap.add_argument("--dmem-words", type=int, default=2048, help="Palabras DMEM (def: 2048)")
    ap.add_argument("--golden-max-us", type=int, default=100000, help="Timeout Golden Run en us (def: 100000)")
    ap.add_argument("--skip-build", action="store_true", help="Reutiliza xelab en la 1ª pasada")
    args = ap.parse_args()

    base_dir = VAL_DIR / "base"
    ckpt_dir = VAL_DIR / f"ckpt{args.checkpoints}"

    # El RNG de Tcl (srand(seed)) no depende de FI_CHECKPOINTS, por lo que ambas
    # pasadas sortean exactamente los mismos (block, target, bit, inj_cycle)
    run_launcher(args.runs, args.seed, args.app, args.configs, 0, base_dir, args.skip_build,
                 args.imem_words, args.dmem_words, args.golden_max_us)
    # La 2ª pasada siempre reutiliza los binarios ya elaborados en la 1ª
    run_launcher(args.runs, args.seed, args.app, args.configs, args.checkpoints, ckpt_dir, True,
                 args.imem_words, args.dmem_words, args.golden_max_us)

    all_ok = True
    for cfg in args.configs:
        tmr, ecc = cfg.split(",")
        fname = f"fi_xsim_tmr{tmr}_ecc{ecc}.csv"
        all_ok &= compare_pair(cfg, base_dir / fname, ckpt_dir / fname, args.min_cases)

    sys.exit(0 if all_ok else 1)


if __name__ == "__main__":
    main()