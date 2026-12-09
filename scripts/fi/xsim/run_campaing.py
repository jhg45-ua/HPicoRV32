"""Lanzador parametrizable de la matriz de ablación 1-SEU en Vivado XSim (HPicoRV32).

Uso:
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42
  python3 scripts/fi/xsim/run_campaing.py --runs 5 --configs 0,0 1,1
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42 --mem-scope active|full
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42 --checkpoints 2 -o results/xsim/ablation_n100
"""

import argparse
import csv
import os
import shutil
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
XSIM_DIR = REPO_ROOT / "build" / "xsim"
TCL_SCRIPT = REPO_ROOT / "scripts" / "fi" / "xsim" / "run_xsim_fi.tcl"
CATEGORIES = ("No_Effect", "Latent", "Wrong_Result", "Timed_Out", "Exception")

def run_cmd(cmd, cwd=REPO_ROOT):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    subprocess.run([str(c) for c in cmd], cwd=cwd, check=True)

def run_xsim(snap: str, env: dict, log_path: Path):
    """Lanza xsim pasando source -notrace por stdin y guarda copia del log en vivo."""
    with log_path.open("w", encoding="utf-8") as log_fp:
        proc = subprocess.Popen(
            ["xsim", snap],
            cwd=XSIM_DIR,
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        proc.stdin.write(f"source -notrace {TCL_SCRIPT}\n")
        proc.stdin.close()
        for line in proc.stdout:
            sys.stdout.write(line)
            log_fp.write(line)
        rc = proc.wait()
    if rc != 0:
        raise SystemExit(f"ERROR: xsim ({snap}) terminó con código {rc}")

def parse_configs(raw_configs):
    pairs = []
    for item in raw_configs:
        parts = item.split(",")
        if len(parts) != 2 or parts[0] not in ("0", "1") or parts[1] not in ("0", "1"):
            raise SystemExit(f"ERROR: configuración inválida '{item}' (usa formato 0,0 / 1,1)")
        pairs.append((int(parts[0]), int(parts[1])))
    return pairs

def print_summary(results):
    """Imprime tabla comparativa Travessini y métricas temporales P1 (t_ej vs t_flt)."""
    print("\n" + "=" * 108)
    print("TABLA COMPARATIVA DE ABLACIÓN (Travessini — 1-SEU XSim)")
    print("=" * 108)
    hdr = (f"{'Config':<11} {'N':>4} {'No_Effect':>10} {'Latent':>10} {'Wrong_Res':>10} "
           f"{'Timed_Out':>10} {'Exception':>10} {'Det(cyc)':>9} {'t_ej(ms)':>9} {'t_flt(ms)':>10}")
    print(hdr)
    print("-" * 108)
    for tmr, ecc, csv_path in results:
        counts = {c: 0 for c in CATEGORIES}
        det_vals, flt_vals = [], []
        golden_ms = None
        with csv_path.open("r", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        n = len(rows)
        for r in rows:
            counts[r["outcome"]] = counts.get(r["outcome"], 0) + 1
            d = int(r["detect_latency"])
            if d >= 0:
                det_vals.append(d)
            # Usa t_ej_faulty_us (P1) si está presente; respaldo en wall_ms para CSV anteriores
            if r.get("t_ej_faulty_us"):
                flt_vals.append(int(r["t_ej_faulty_us"]) / 1000.0)
            else:
                flt_vals.append(float(r["wall_ms"]))
            # golden_us es constante en todas las filas de la misma configuración
            if golden_ms is None and r.get("golden_us"):
                golden_ms = int(r["golden_us"]) / 1000.0
        det_str = f"{sum(det_vals)/len(det_vals):.1f}" if det_vals else "-"
        ej_str  = f"{golden_ms:.1f}" if golden_ms is not None else "-"
        flt_str = f"{sum(flt_vals)/len(flt_vals):.1f}" if flt_vals else "-"
        pct = lambda c: f"{counts[c]:2d}({100*counts[c]/n:4.1f}%)" if n else "-"
        print(
            f"TMR={tmr} ECC={ecc} {n:>4d} "
            f"{pct('No_Effect'):>10} {pct('Latent'):>10} {pct('Wrong_Result'):>10} "
            f"{pct('Timed_Out'):>10} {pct('Exception'):>10} {det_str:>9} {ej_str:>9} {flt_str:>10}"
        )
    print("=" * 108)

def main():
    # Argumentos de línea de comandos
    ap = argparse.ArgumentParser(description="Matriz de ablación 1-SEU en Vivado XSim")
    ap.add_argument("-n", "--runs", type=int, default=100, help="Corridas por configuración (def: 100)")
    ap.add_argument("-s", "--seed", type=int, default=42, help="Semilla aleatoria reproducible (def: 42)")
    ap.add_argument("-a", "--app", default="vec_sum", help="Aplicación en sw/apps/ (def: vec_sum)")
    ap.add_argument("--sim-fast", type=int, choices=(0, 1), default=1, help="SIM_FAST=1|0 (def: 1)")
    ap.add_argument("-c", "--configs", nargs="+", default=["0,0", "1,0", "0,1", "1,1"],
                    help="Pares TMR,ECC a ejecutar (def: 0,0 1,0 0,1 1,1)")
    ap.add_argument("-o", "--out-dir", default="build/xsim/ablation", help="Carpeta de salida para CSV/logs")
    ap.add_argument("--skip-build", action="store_true", help="Reutiliza xvlog/xelab si ya existen")
    ap.add_argument("--mem-scope", choices=("active", "full"), default="active",
                    help="Ventana de inyección en BRAM: active (.elf + pila) o full (toda la BRAM) (def: active)")
    ap.add_argument("-k", "--checkpoints", type=int, default=2,
                    help="Tramos de checkpoint: 0/1=off, 2=mitades (C/2), N=N tramos (def: 2)")
    ap.add_argument("--imem-words", type=int, default=8192, help="Palabras de 32b en IMEM (def: 8192 = 32 KB)")
    ap.add_argument("--dmem-words", type=int, default=2048, help="Palabras de 32b en DMEM (def: 2048 = 8 KB)")
    ap.add_argument("--golden-max-us", type=int, default=100000,
                    help="Timeout máximo del Golden Run en us (def: 100000 = 100 ms)")
    args = ap.parse_args()

    configs = parse_configs(args.configs)
    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = REPO_ROOT / out_dir
    XSIM_DIR.mkdir(parents=True, exist_ok=True)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"=== HPicoRV32 XSim Ablation | APP={args.app} | N={args.runs} | seed={args.seed} | "
          f"mem={args.mem_scope} ({args.imem_words}w/{args.dmem_words}w) | ckpt={args.checkpoints} | configs={configs} ===")
    print(f"    Salida: {out_dir}\n")

    # 1. Generar los 4 catálogos TSV (CPU/SoC)
    run_cmd([
        sys.executable, REPO_ROOT / "scripts/fi/gen_targets.py", "--all",
        "--imem-words", str(args.imem_words),
        "--dmem-words", str(args.dmem_words),
    ])

    # 2. Compilar RTL + tb_fi_soc una sola vez con xvlog
    if not args.skip_build:
        rtl_files = []
        for sub in ("core", "mem", "periph", "top"):
            rtl_files.extend(sorted((REPO_ROOT / "rtl" / sub).glob("*.v")))
        run_cmd(["xvlog", "-d", "VIVADO_MEM_INIT", *rtl_files], cwd=XSIM_DIR)

    # 3. Recorrer la matriz de ablación
    results = []
    for tmr, ecc in configs:
        snap = f"sim_tmr{tmr}_ecc{ecc}"
        csv_path = out_dir / f"fi_xsim_tmr{tmr}_ecc{ecc}.csv"
        log_path = out_dir / f"fi_xsim_tmr{tmr}_ecc{ecc}.log"
        targets_path = REPO_ROOT / "build/fi_targets" / f"targets_tmr{tmr}_ecc{ecc}.tsv"

        print(f"\n--- [CFG] TMR={tmr}, ECC={ecc} (REG+MEM) | N={args.runs} | seed={args.seed} ---")

        # Firmware del ancho adecuado (32b si ecc=0, 39b si ecc=1) copiado a build/xsim/
        run_cmd([
            "make", "sw", f"APP={args.app}", f"SIM_FAST={args.sim_fast}", f"ECC={ecc}",
            f"IMEM_WORDS={args.imem_words}", f"DMEM_WORDS={args.dmem_words}",
        ])
        shutil.copyfile(REPO_ROOT / "build/firmware.hex", XSIM_DIR / "firmware.hex")

        # Extraer rangos estáticos activos de IMEM/DMEM desde el .elf (se genera siempre para consultar uso)
        mem_ranges_path = REPO_ROOT / "build/fi_targets" / f"mem_ranges_{args.app}.tsv"
        run_cmd([
            sys.executable, REPO_ROOT / "scripts/fi/gen_mem_ranges.py",
            "--elf", REPO_ROOT / "build" / f"{args.app}.elf",
            "--out", mem_ranges_path,
            "--imem-words", str(args.imem_words),
            "--dmem-words", str(args.dmem_words),
        ])

        # Elaborar snapshot para esta combinación de parámetros
        if not args.skip_build or not (XSIM_DIR / "xsim.dir" / snap).exists():
            run_cmd([
                "xvlog", "-d", "VIVADO_MEM_INIT",
                "-d", f"DEF_IMEM_WORDS={args.imem_words}",
                "-d", f"DEF_DMEM_WORDS={args.dmem_words}",
                "-d", f"DEF_ENABLE_TMR={tmr}",
                "-d", f"DEF_ENABLE_REG_ECC={ecc}",
                "-d", f"DEF_ENABLE_MEM_ECC={ecc}",
                REPO_ROOT / "tb/tb_fi_soc.v",
            ], cwd=XSIM_DIR)
            run_cmd(["xelab", "-debug", "all", "tb_fi_soc", "-s", snap], cwd=XSIM_DIR)

        # Ejecutar campaña 1-SEU en XSim
        env = os.environ.copy()
        env.update({
            "FI_TMR": str(tmr),
            "FI_ECC": str(ecc),
            "FI_NUM_RUNS": str(args.runs),
            "FI_SEED": str(args.seed),
            "FI_TARGETS": str(targets_path),
            "FI_OUT_CSV": str(csv_path),
            # Controla la ventana de muestreo en BRAM (active = .elf + pila; full = toda la BRAM)
            "FI_MEM_SCOPE": args.mem_scope,
            "FI_MEM_RANGES": str(mem_ranges_path),
            "FI_IMEM_WORDS": str(args.imem_words),
            "FI_DMEM_WORDS": str(args.dmem_words),
            "FI_DMEM_BASE": hex(args.imem_words * 4),
            "FI_GOLDEN_MAX_US": str(args.golden_max_us),
            # P2.2: número de tramos para snapshots previos a inj_cycle (0/1=off)
            "FI_CHECKPOINTS": str(args.checkpoints),
        })
        if csv_path.exists():
            csv_path.unlink()
        run_xsim(snap, env, log_path)
        if not csv_path.exists():
            raise SystemExit(f"ERROR: xsim ({snap}) no generó {csv_path}. Revisa {log_path}")
        results.append((tmr, ecc, csv_path))

    print_summary(results)


if __name__ == "__main__":
    main()