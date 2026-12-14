"""Lanzador parametrizable de la matriz de ablación 1-SEU en Vivado XSim (HPicoRV32).

Uso:
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42
  python3 scripts/fi/xsim/run_campaing.py --runs 5 --configs 0,0 1,1
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42 --mem-scope active|full
  python3 scripts/fi/xsim/run_campaing.py --runs 100 --seed 42 --checkpoints 2 -o results/xsim/ablation_n100
"""

import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
XSIM_DIR = REPO_ROOT / "build" / "xsim"
TCL_SCRIPT = REPO_ROOT / "scripts" / "fi" / "xsim" / "run_xsim_fi.tcl"
CATEGORIES = ("No_Effect", "Latent", "Wrong_Result", "Timed_Out", "Exception")

def run_cmd(cmd, cwd=REPO_ROOT):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    subprocess.run([str(c) for c in cmd], cwd=cwd, check=True)

def prepare_worker_dir(tmr: int, ecc: int, fw_src: Path) -> Path:
    """Crea un cwd aislado por configuración (firmware.hex, snaps/ y enlace a xsim.dir)."""
    work_dir = XSIM_DIR / f"work_tmr{tmr}_ecc{ecc}"
    work_dir.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(fw_src, work_dir / "firmware.hex")

    # Enlace simbólico a build/xsim/xsim.dir (cada config usa su propio snapshot sim_tmrT_eccE)
    link_xsim_dir = work_dir / "xsim.dir"
    if link_xsim_dir.is_symlink() or link_xsim_dir.exists():
        if link_xsim_dir.is_symlink():
            link_xsim_dir.unlink()
        else:
            shutil.rmtree(link_xsim_dir)
    link_xsim_dir.symlink_to(XSIM_DIR / "xsim.dir", target_is_directory=True)
    return work_dir


def run_xsim(snap: str, env: dict, log_path: Path, cwd: Path, tag: str, stream_stdout: bool) -> float:
    """Lanza xsim en cwd aislado, guarda log completo y devuelve duración en segundos."""
    t0 = time.monotonic()
    with log_path.open("w", encoding="utf-8") as log_fp:
        proc = subprocess.Popen(
            ["xsim", snap],
            cwd=cwd,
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
            log_fp.write(line)
            if stream_stdout:
                sys.stdout.write(line)
            elif "Golden OK:" in line or "Oraculo:" in line or "RESUMEN FINAL" in line:
                print(f"[{tag}] {line.rstrip()}", flush=True)
        rc = proc.wait()
    elapsed_s = time.monotonic() - t0
    if rc != 0:
        raise RuntimeError(f"xsim ({snap}) terminó con código {rc}. Revisa {log_path}")
    return elapsed_s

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
    ap.add_argument("-j", "--jobs", type=int, default=1,
                    help="Número máximo de configuraciones XSim en paralelo (def: 1; ej: 4)")
    ap.add_argument("--dated", action="store_true",
                    help="Guarda en results/xsim/YYYY-MM-DD_<app>_<scope>_n<runs>/ (ignora --out-dir)")
    args = ap.parse_args()

    configs = parse_configs(args.configs)
    if args.jobs < 1:
        raise SystemExit("ERROR: --jobs debe ser >= 1")
    workers = min(args.jobs, len(configs))

    if args.dated:
        today = date.today().isoformat()
        out_dir = REPO_ROOT / "results" / "xsim" / f"{today}_{args.app}_{args.mem_scope}_n{args.runs}"
    else:
        out_dir = Path(args.out_dir)
        if not out_dir.is_absolute():
            out_dir = REPO_ROOT / out_dir
    XSIM_DIR.mkdir(parents=True, exist_ok=True)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"=== HPicoRV32 XSim Ablation | APP={args.app} | N={args.runs} | seed={args.seed} | "
          f"mem={args.mem_scope} ({args.imem_words}w/{args.dmem_words}w) | ckpt={args.checkpoints} | "
          f"jobs={workers} | configs={configs} ===")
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

    # 3. Preparación secuencial: firmware (por ECC único), mem_ranges y elaboración xelab
    mem_ranges_path = REPO_ROOT / "build/fi_targets" / f"mem_ranges_{args.app}.tsv"
    fw_by_ecc = {}
    unique_eccs = sorted({ecc for _, ecc in configs})
    for ecc in unique_eccs:
        run_cmd([
            "make", "sw", f"APP={args.app}", f"SIM_FAST={args.sim_fast}", f"ECC={ecc}",
            f"IMEM_WORDS={args.imem_words}", f"DMEM_WORDS={args.dmem_words}",
        ])
        fw_copy = XSIM_DIR / f"firmware_ecc{ecc}.hex"
        shutil.copyfile(REPO_ROOT / "build/firmware.hex", fw_copy)
        fw_by_ecc[ecc] = fw_copy

    # Extraer rangos activos y símbolo fi_result una sola vez desde el .elf
    run_cmd([
        sys.executable, REPO_ROOT / "scripts/fi/gen_mem_ranges.py",
        "--elf", REPO_ROOT / "build" / f"{args.app}.elf",
        "--out", mem_ranges_path,
        "--imem-words", str(args.imem_words),
        "--dmem-words", str(args.dmem_words),
    ])

    jobs_spec = []
    for tmr, ecc in configs:
        snap = f"sim_tmr{tmr}_ecc{ecc}"
        csv_path = out_dir / f"fi_xsim_tmr{tmr}_ecc{ecc}.csv"
        log_path = out_dir / f"fi_xsim_tmr{tmr}_ecc{ecc}.log"
        targets_path = REPO_ROOT / "build/fi_targets" / f"targets_tmr{tmr}_ecc{ecc}.tsv"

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

        work_dir = prepare_worker_dir(tmr, ecc, fw_by_ecc[ecc])
        env = os.environ.copy()
        env.update({
            "FI_TMR": str(tmr),
            "FI_ECC": str(ecc),
            "FI_NUM_RUNS": str(args.runs),
            "FI_SEED": str(args.seed),
            "FI_TARGETS": str(targets_path),
            "FI_OUT_CSV": str(csv_path),
            "FI_MEM_SCOPE": args.mem_scope,
            "FI_MEM_RANGES": str(mem_ranges_path),
            "FI_IMEM_WORDS": str(args.imem_words),
            "FI_DMEM_WORDS": str(args.dmem_words),
            "FI_DMEM_BASE": hex(args.imem_words * 4),
            "FI_GOLDEN_MAX_US": str(args.golden_max_us),
            "FI_CHECKPOINTS": str(args.checkpoints),
        })
        if csv_path.exists():
            csv_path.unlink()
        jobs_spec.append((tmr, ecc, snap, env, csv_path, log_path, work_dir))

    # 4. Ejecución de campañas (secuencial si jobs=1, paralela si jobs>1)
    stream_stdout = (workers == 1)
    t_par_start = time.monotonic()
    elapsed_by_cfg = {}

    def _run_one(spec):
        tmr, ecc, snap, env, csv_path, log_path, work_dir = spec
        tag = f"TMR={tmr},ECC={ecc}"
        print(f"\n--- [START] {tag} | N={args.runs} | seed={args.seed} | cwd={work_dir.name} ---", flush=True)
        dt = run_xsim(snap, env, log_path, work_dir, tag, stream_stdout)
        if not csv_path.exists():
            raise RuntimeError(f"xsim ({snap}) no generó {csv_path}. Revisa {log_path}")
        print(f"--- [DONE]  {tag} en {dt:.2f} s ({dt/60.0:.2f} min) ---", flush=True)
        return (tmr, ecc, csv_path, dt)

    if workers == 1:
        for spec in jobs_spec:
            tmr, ecc, _csv, dt = _run_one(spec)
            elapsed_by_cfg[f"{tmr},{ecc}"] = dt
    else:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futs = [pool.submit(_run_one, spec) for spec in jobs_spec]
            for fut in as_completed(futs):
                tmr, ecc, _csv, dt = fut.result()
                elapsed_by_cfg[f"{tmr},{ecc}"] = dt

    wall_parallel_s = time.monotonic() - t_par_start
    sum_sequential_s = sum(elapsed_by_cfg.values())
    speedup = (sum_sequential_s / wall_parallel_s) if wall_parallel_s > 0 else 1.0

    # Conserva el orden original de configs en la tabla resumen
    results = [(tmr, ecc, csv_path) for tmr, ecc, _s, _e, csv_path, _l, _w in jobs_spec]
    print_summary(results)
    print(f"Tiempo wall-clock (jobs={workers}): {wall_parallel_s:.2f} s ({wall_parallel_s/60.0:.2f} min) | "
          f"Suma secuencial: {sum_sequential_s:.2f} s ({sum_sequential_s/60.0:.2f} min) | "
          f"Speedup real: {speedup:.2f}x")

    # Metadatos de campaña para trazabilidad y gráficas (Paso 1.5)
    meta = {
        "date": date.today().isoformat(),
        "app": args.app,
        "runs": args.runs,
        "seed": args.seed,
        "mem_scope": args.mem_scope,
        "checkpoints": args.checkpoints,
        "imem_words": args.imem_words,
        "dmem_words": args.dmem_words,
        "jobs": workers,
        "wall_parallel_s": round(wall_parallel_s, 3),
        "sum_sequential_s": round(sum_sequential_s, 3),
        "parallel_speedup": round(speedup, 4),
        "per_config_s": {k: round(v, 3) for k, v in elapsed_by_cfg.items()},
    }
    meta_path = out_dir / "campaign_meta.json"
    meta_path.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(f"Metadatos guardados en: {meta_path}")


if __name__ == "__main__":
    main()