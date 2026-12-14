#!/usr/bin/env python3
"""Generador de gráficas de la campaña 1-SEU de CoreMark y checkpoints (HPicoRV32).

Lee directamente los CSV y logs generados por Vivado XSim en `results/xsim/` y produce
5 figuras listas para presentación o memoria técnica:
  1. `01_mem_active_vs_full`:   comparativa `vec_sum (full)` -> `vec_sum (active)` -> `CoreMark (active)`.
  2. `02_coremark_ablation_ci`: matriz de ablación `4 x 100` con IC 95 % de Wilson y tasa ponderada por bits.
  3. `03_checkpoints_savings_amdahl`: tiempos reales `K=0/2/8` (`N=25`) y curva de Amdahl (`K=1..32`).
  4. `04_detect_latency_exposure`: latencias de detección HW en `(1,1)` en ciclos y ms @ 100 MHz.
  5. `05_p4_roadmap_leo_parallel`: riesgo Poisson de DBE en órbita LEO (1 año) y escalado paralelo.

Uso:
  python3 scripts/fi/plot_fi_results.py
  python3 scripts/fi/plot_fi_results.py --check-data
  python3 scripts/fi/plot_fi_results.py --fmt svg -o results/xsim/coremark_active_n100/plots
"""

import argparse
import csv
import json
import math
import os
import re
import statistics
from pathlib import Path

# ---------------------------------------------------------------------------
# Constantes del proyecto y trazabilidad con el repositorio
# ---------------------------------------------------------------------------

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CAMPAIGN_DIR = REPO_ROOT / "results" / "xsim" / "coremark_active_n100"
DEFAULT_VAL_DIR = REPO_ROOT / "results" / "xsim" / "val_ckpt_coremark"
DEFAULT_OUT_DIR = DEFAULT_CAMPAIGN_DIR / "plots"

# Configuraciones de ablación (TMR, ECC) y nombres de archivo estándar en XSim
CONFIGS = [
    ("0,0", "Base\n(0,0)", "fi_xsim_tmr0_ecc0"),
    ("1,0", "Solo TMR\n(1,0)", "fi_xsim_tmr1_ecc0"),
    ("0,1", "Solo ECC\n(0,1)", "fi_xsim_tmr0_ecc1"),
    ("1,1", "TMR+ECC\n(1,1)", "fi_xsim_tmr1_ecc1"),
]

# Taxonomía Travessini de 5 categorías y paleta apta para daltonismo
CATS_5 = ("No_Effect", "Latent", "Wrong_Result", "Timed_Out", "Exception")
HARMFUL_CATS = {"Wrong_Result", "Timed_Out", "Exception"}
CAT_LABELS = {
    "No_Effect": "No_Effect (limpio)",
    "Latent": "Latent (estado residual)",
    "Wrong_Result": "Wrong_Result (SDC UART)",
    "Timed_Out": "Timed_Out (cuelgue)",
    "Exception": "Exception (trap)",
}
# Paleta IBM Carbon Design System (alta legibilidad, sobria y apta para daltonismo)
CARBON_TEXT = "#161616"       # Gray 100 — texto principal
CARBON_MUTED = "#525252"      # Gray 70 — subtítulos y notas
CARBON_AXIS = "#8D8D8D"       # Gray 50 — ejes limpios
CARBON_GRID = "#E0E0E0"       # Gray 20 — rejilla sutil
CARBON_SURFACE = "#F4F4F4"    # Gray 10 — tarjetas de anotación
CARBON_BORDER = "#C6C6C6"     # Gray 30 — borde de tarjetas
CARBON_BLUE = "#0F62FE"       # Blue 60
CARBON_CYAN = "#1192E8"       # Cyan 50
CARBON_TEAL = "#009D9A"       # Teal 50
CARBON_GREEN = "#198038"      # Green 60
CARBON_YELLOW = "#F1C21B"     # Yellow 30
CARBON_ORANGE = "#FF832B"     # Orange 40
CARBON_RED = "#DA1E28"        # Red 60
CARBON_PURPLE = "#8A3FFC"     # Purple 60
CARBON_GRAY80 = "#393939"     # Gray 80
CARBON_GRAY60 = "#6F6F6F"     # Gray 60

CAT_COLORS = {
    "No_Effect": CARBON_GREEN,
    "Latent": CARBON_YELLOW,
    "Wrong_Result": CARBON_RED,
    "Timed_Out": CARBON_PURPLE,
    "Exception": CARBON_GRAY80,
}

# Tamaños del catálogo CPU/SoC generados por `scripts/fi/gen_targets.py` (ver command.log líneas 5-12)
CPU_SOC_BITS = {
    "0,0": 1867,
    "1,0": 2089,
    "0,1": 2455,
    "1,1": 2677,
}

# Palabras activas en CoreMark medidas con `gen_mem_ranges.py` + `sp_min` (command.log línea 105)
COREMARK_ACTIVE_IMEM_WORDS = 2535  # 10,140 B (.text + .rodata) sobre 8,192 palabras (30.9 %)
COREMARK_ACTIVE_DMEM_WORDS = 643   # 511 w (.data + .bss) + 132 w (pila 528 B) sobre 2,048 w (31.4 %)
TOTAL_BRAM_WORDS_40KB = 8192 + 2048  # 10,240 palabras físicas totales (32 KB IMEM + 8 KB DMEM)
SYS_CLK_HZ = 100_000_000.0  # Reloj físico objetivo en Nexys A7-100T (10 ns/ciclo)

# Datos de referencia de `vec_sum` (N=100, seed=42) registrados en docs/logbook.md (líneas 611-616).
# Los CSVs de vec_sum no están versionados en results/xsim/, por eso se fijan aquí con su origen exacto.
VEC_SUM_REF = {
    ("vec_sum\n(full)", "0,0"): {
        "No_Effect": 15, "Latent": 77, "Wrong_Result": 7, "Timed_Out": 1, "Exception": 0, "scrubs": 0
    },
    ("vec_sum\n(full)", "1,1"): {
        "No_Effect": 28, "Latent": 72, "Wrong_Result": 0, "Timed_Out": 0, "Exception": 0, "scrubs": 6
    },
    ("vec_sum\n(active)", "0,0"): {
        "No_Effect": 16, "Latent": 58, "Wrong_Result": 19, "Timed_Out": 2, "Exception": 5, "scrubs": 0
    },
    ("vec_sum\n(active)", "1,1"): {
        "No_Effect": 48, "Latent": 52, "Wrong_Result": 0, "Timed_Out": 0, "Exception": 0, "scrubs": 25
    },
}


# ---------------------------------------------------------------------------
# Funciones de lectura y parsing de CSV y logs de Vivado XSim
# ---------------------------------------------------------------------------

def load_csv(csv_path: Path):
    """Carga un CSV de campaña como lista de diccionarios (una fila por corrida)."""
    with csv_path.open("r", encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def parse_log_summary(log_path: Path):
    """Extrae del .log los metadatos de Golden Run, tabla de snapshots y duración total."""
    text = log_path.read_text(encoding="utf-8")

    # Ejemplo en log: Golden OK: warmup=12149 cycles=5183465 ... | t_ej=132602.09 ms
    m_golden = re.search(
        r"Golden OK:\s+warmup=(\d+)\s+cycles=(\d+)\s+timeout=(\d+)\s+uart_len=(\d+)\s+"
        r"sp_min=(0x[0-9a-fA-F]+)\s+\(stack=(\d+)\s+B,\s+(\d+)\s+w\)\s+\|\s+t_ej=([\d.]+)\s+ms",
        text,
    )
    if not m_golden:
        raise ValueError(f"No se encontró la línea 'Golden OK' en {log_path}")

    # Ejemplo en log: Checkpts: 8 tramos (7 snapshots generados en 121003.64 ms): {658563 0} ...
    m_snap = re.search(
        r"Checkpts:\s+(\d+)\s+tramos\s+\((\d+)\s+snapshots generados en\s+([\d.]+)\s+ms\):\s+(.*)",
        text,
    )
    snaps_by_slot = {}
    t_snap_gen_ms = 0.0
    if m_snap:
        t_snap_gen_ms = float(m_snap.group(3))
        for cyc_str, slot_str in re.findall(r"\{(\d+)\s+(\d+)\}", m_snap.group(4)):
            snaps_by_slot[int(slot_str)] = int(cyc_str)

    # Ejemplo en log: RESUMEN FINAL XSim (... | tiempo=8372.16 s)
    m_total = re.search(r"RESUMEN FINAL XSim\s+\([^)]*tiempo=([\d.]+)\s+s\)", text)
    if not m_total:
        raise ValueError(f"No se encontró 'RESUMEN FINAL XSim' en {log_path}")

    # Ejemplo en log: Objetivos: CPU_SOC=2677 bits (...) | IMEM=2557/8192 (...) | DMEM=648/2048 (...)
    m_obj = re.search(
        r"Objetivos:\s+CPU_SOC=(\d+)\s+bits.*?IMEM=(\d+)/\d+.*?DMEM=(\d+)/\d+",
        text,
    )
    cpu_bits = int(m_obj.group(1)) if m_obj else None
    imem_active_w = int(m_obj.group(2)) if m_obj else COREMARK_ACTIVE_IMEM_WORDS
    dmem_active_w = int(m_obj.group(3)) if m_obj else COREMARK_ACTIVE_DMEM_WORDS

    return {
        "warmup": int(m_golden.group(1)),
        "golden_cycles": int(m_golden.group(2)),
        "t_ej_ms": float(m_golden.group(8)),
        "t_snap_gen_ms": t_snap_gen_ms,
        "snaps_by_slot": snaps_by_slot,
        "total_s": float(m_total.group(1)),
        "cpu_bits": cpu_bits,
        "imem_active_w": imem_active_w,
        "dmem_active_w": dmem_active_w,
    }


def load_campaign_data(campaign_dir: Path):
    """Carga los 4 pares CSV + log (y campaign_meta.json si existe) de la matriz CoreMark."""
    campaign = {}
    has_mem_oracle = False
    for cfg_key, _label, stem in CONFIGS:
        csv_path = campaign_dir / f"{stem}.csv"
        log_path = campaign_dir / f"{stem}.log"
        if not csv_path.exists() or not log_path.exists():
            raise FileNotFoundError(f"Falta {csv_path} o {log_path}")
        rows = load_csv(csv_path)
        if rows and "mem_res_match" in rows[0]:
            has_mem_oracle = True
        campaign[cfg_key] = {
            "rows": rows,
            "log": parse_log_summary(log_path),
        }
    CAT_LABELS["Wrong_Result"] = (
        "Wrong_Result (SDC DMEM)" if has_mem_oracle else "Wrong_Result (SDC UART)"
    )
    meta_path = campaign_dir / "campaign_meta.json"
    campaign["_meta"] = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else None
    return campaign


# ---------------------------------------------------------------------------
# Cálculos estadísticos, de exposición física y de ahorro temporal
# ---------------------------------------------------------------------------

def wilson_ci(k: int, n: int, z: float = 1.959963984540054):
    """Calcula el intervalo de confianza bilateral al 95 % de Wilson (fracciones en [0, 1]).

    Evita que el margen colapse a [0, 0] cuando k=0 o n es pequeño (como CPU_SOC n=24).
    """
    if n <= 0:
        return 0.0, 0.0
    p = k / n
    z2_n = (z * z) / n
    denom = 1.0 + z2_n
    center = (p + z2_n / 2.0) / denom
    half = (z * math.sqrt((p * (1.0 - p) + z2_n / 4.0) / n)) / denom
    return max(0.0, center - half), min(1.0, center + half)


def clopper_pearson_upper_zero(n: int, alpha: float = 0.05) -> float:
    """Cota superior exacta unilateral al (1 - alpha) cuando se observan 0 fallos en n ensayos."""
    return 1.0 - (alpha ** (1.0 / n))


def post_stratified_harmful(rows, cfg_key: str, log: dict = None) -> float:
    """Calcula la tasa dañina ponderada por bits físicos activos (AVF bajo flujo uniforme)."""
    mem_bits = 39 if cfg_key.endswith(",1") else 32
    cpu_b = (log.get("cpu_bits") if log else None) or CPU_SOC_BITS[cfg_key]
    imem_w = (log.get("imem_active_w") if log else None) or COREMARK_ACTIVE_IMEM_WORDS
    dmem_w = (log.get("dmem_active_w") if log else None) or COREMARK_ACTIVE_DMEM_WORDS
    bits_by_block = {
        "CPU_SOC": cpu_b,
        "IMEM": imem_w * mem_bits,
        "DMEM": dmem_w * mem_bits,
    }
    total_bits = sum(bits_by_block.values())

    weighted_rate = 0.0
    for block, bits in bits_by_block.items():
        sub = [r for r in rows if r["block"] == block]
        harm = sum(1 for r in sub if r["outcome"] in HARMFUL_CATS)
        rate_block = harm / len(sub)
        weighted_rate += (bits / total_bits) * rate_block
    return weighted_rate


def poisson_ge2_in_word(mu: float) -> float:
    """Probabilidad P(X >= 2) en una Poisson(mu) sin cancelación numérica para mu pequeño."""
    if mu < 1e-3:
        return (mu * mu) / 2.0 - (mu ** 3) / 3.0 + (mu ** 4) / 8.0
    return 1.0 - math.exp(-mu) * (1.0 + mu)


def leo_dbe_probability(r_upsets_per_bit_day: float, days: float, words: int,
                        scrub_interval_days: float = None, word_bits: int = 39) -> float:
    """Calcula P(>= 1 DBE en 'words' palabras de 39 bits durante 'days' días) en %."""
    if scrub_interval_days is None:
        # Sin scrubber: todo el periodo de misión actúa como ventana continua de acumulación
        mu = word_bits * r_upsets_per_bit_day * days
        p_word = poisson_ge2_in_word(mu)
        return (1.0 - (1.0 - p_word) ** words) * 100.0

    # Con scrubber periódico cada scrub_interval_days: se reinicia la exposición tras cada barrido
    mu_step = word_bits * r_upsets_per_bit_day * scrub_interval_days
    p_word_step = poisson_ge2_in_word(mu_step)
    n_sweeps = days / scrub_interval_days
    # Aproximación exacta por independencia entre intervalos: 1 - exp(-words * n_sweeps * p_word_step)
    return (1.0 - math.exp(-words * n_sweeps * p_word_step)) * 100.0


def compute_campaign_savings(campaign):
    """Calcula ciclos RTL exactos (con/sin checkpoints) y ahorro wall-clock validado."""
    per_cfg = {}
    tot_cyc_no_ckpt = 0
    tot_cyc_with_ckpt = 0
    tot_t_actual = 0.0
    tot_t_est_no_ckpt = 0.0

    for cfg_key, _label, _stem in CONFIGS:
        rows = campaign[cfg_key]["rows"]
        log = campaign[cfg_key]["log"]
        snaps = log["snaps_by_slot"]

        g_cyc = log["golden_cycles"]
        g_us = int(rows[0]["golden_us"])
        # Tasa unitaria normal (us/ciclo) medida en el Golden Run limpio de esta configuración
        rate_gold_us_cyc = g_us / g_cyc

        # Ciclos exactos ahorrados en las corridas que arrancaron desde un snapshot (slot >= 0)
        saved_runs_cyc = sum(snaps[int(r["snap_slot"])] for r in rows if int(r["snap_slot"]) >= 0)
        snap_gen_cyc = snaps[max(snaps.keys())] if snaps else 0
        runs_cyc_no_ckpt = sum(int(r["final_cycles"]) for r in rows)

        cyc_no = g_cyc + runs_cyc_no_ckpt
        cyc_with = cyc_no - saved_runs_cyc + snap_gen_cyc

        # Tiempo estimado sin checkpoints = tiempo real - coste de generar snapshots + ciclos omitidos * r_gold
        t_actual_s = log["total_s"]
        t_snap_gen_s = log["t_snap_gen_ms"] / 1000.0
        t_est_no_s = t_actual_s - t_snap_gen_s + (saved_runs_cyc * rate_gold_us_cyc) / 1e6

        per_cfg[cfg_key] = {
            "cyc_no_ckpt": cyc_no,
            "cyc_with_ckpt": cyc_with,
            "t_actual_s": t_actual_s,
            "t_est_no_s": t_est_no_s,
            "t_ej_s": g_us / 1e6,
            "t_snap_gen_s": t_snap_gen_s,
            "t_flt_avg_s": statistics.mean(int(r["t_ej_faulty_us"]) for r in rows) / 1e6,
        }
        tot_cyc_no_ckpt += cyc_no
        tot_cyc_with_ckpt += cyc_with
        tot_t_actual += t_actual_s
        tot_t_est_no_ckpt += t_est_no_s

    return {
        "per_cfg": per_cfg,
        "tot_cyc_no_ckpt": tot_cyc_no_ckpt,
        "tot_cyc_with_ckpt": tot_cyc_with_ckpt,
        "tot_cyc_saved": tot_cyc_no_ckpt - tot_cyc_with_ckpt,
        "tot_t_actual_s": tot_t_actual,
        "tot_t_est_no_s": tot_t_est_no_ckpt,
        "tot_t_saved_s": tot_t_est_no_ckpt - tot_t_actual,
    }


def amdahl_campaign_curve(t_ej_s: float, g_warmup: int, g_cycles: int, n_runs: int, k_vals, t_dump_s: float = 0.5):
    """Calcula reducción porcentual y tiempo total T_tot(N, K) bajo muestreo uniforme.

    Refleja la generación de (K - 1) snapshots en una sola pasada continua y el techo de Amdahl
    impuesto por la fracción post-inyección irreductible (~49.9 % en ejecución normal sin timeouts).
    """
    win_len = g_cycles - g_warmup
    f_pre0 = (g_warmup + win_len / 2.0) / g_cycles
    f_post = 1.0 - f_pre0
    t_k1 = (1.0 + n_runs) * t_ej_s

    results = []
    for k in k_vals:
        if k <= 1:
            t_sg = 0.0
            t_pre = n_runs * f_pre0 * t_ej_s
        else:
            t_sg = ((g_warmup + ((k - 1.0) / k) * win_len) / g_cycles) * t_ej_s + (k - 1) * t_dump_s
            t_pre = n_runs * (f_pre0 / k) * t_ej_s
        t_post = n_runs * f_post * t_ej_s
        t_tot = t_ej_s + t_sg + t_pre + t_post
        red_pct = 100.0 * (t_k1 - t_tot) / t_k1
        results.append((k, t_tot, red_pct, t_k1 / t_tot))

    # Techo asintótico teórico (K -> inf, t_dump = 0)
    s_max = (1.0 + n_runs) / (2.0 + n_runs * f_post)
    red_max_pct = 100.0 * (1.0 - 1.0 / s_max)
    return results, red_max_pct, s_max


def load_val_ckpt_breakdown(val_dir: Path):
    """Lee tiempos medios reales medidos en `val_ckpt_coremark` (N=25, K=0, 2, 8)."""
    out = {}
    for mode in ("base", "ckpt2", "ckpt8"):
        for cfg_key, _label, stem in (("0,0", "", "fi_xsim_tmr0_ecc0"), ("1,1", "", "fi_xsim_tmr1_ecc1")):
            rows = load_csv(val_dir / mode / f"{stem}.csv")
            log = parse_log_summary(val_dir / mode / f"{stem}.log")
            n = len(rows)
            out[(mode, cfg_key)] = {
                "t_pre_s": sum(int(r["t_pre_inj_us"]) for r in rows) / (n * 1e6),
                "t_post_s": sum(int(r["t_post_inj_us"]) for r in rows) / (n * 1e6),
                "t_snap_amort_s": (log["t_snap_gen_ms"] / 1000.0) / n,
                "t_flt_s": sum(int(r["t_ej_faulty_us"]) for r in rows) / (n * 1e6),
                "total_s": log["total_s"],
            }
    return out


# ---------------------------------------------------------------------------
# Generación de las 5 gráficas con Matplotlib
# ---------------------------------------------------------------------------

def style_axes(ax):
    """Aplica estilo limpio IBM Carbon (ejes limpios, sin bordes sup./der. y rejilla sólida sutil)."""
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.spines["left"].set_color(CARBON_AXIS)
    ax.spines["bottom"].set_color(CARBON_AXIS)
    ax.spines["left"].set_linewidth(0.9)
    ax.spines["bottom"].set_linewidth(0.9)
    ax.tick_params(colors=CARBON_MUTED, length=4, width=0.8)
    ax.grid(axis="y", linestyle="-", linewidth=0.7, color=CARBON_GRID, zorder=0)
    ax.set_axisbelow(True)


def plot_01_mem_active_vs_full(plt, campaign, out_path: Path, dpi: int):
    """Figura 1: Evolución Travessini de vec_sum (full/active) a CoreMark (active)."""
    # Construimos las 6 barras en 3 pares: vec_sum full, vec_sum active y CoreMark active
    entries = [
        ("vec_sum\n(full)", "0,0", VEC_SUM_REF[("vec_sum\n(full)", "0,0")]),
        ("vec_sum\n(full)", "1,1", VEC_SUM_REF[("vec_sum\n(full)", "1,1")]),
        ("vec_sum\n(active)", "0,0", VEC_SUM_REF[("vec_sum\n(active)", "0,0")]),
        ("vec_sum\n(active)", "1,1", VEC_SUM_REF[("vec_sum\n(active)", "1,1")]),
    ]
    for cfg_key in ("0,0", "1,1"):
        rows = campaign[cfg_key]["rows"]
        counts = {c: sum(1 for r in rows if r["outcome"] == c) for c in CATS_5}
        counts["scrubs"] = sum(1 for r in rows if r["scrubbed"] == "1")
        entries.append(("CoreMark\n(active, K=8)", cfg_key, counts))

    fig, ax = plt.subplots(figsize=(10.5, 5.4))
    style_axes(ax)

    # Posiciones agrupadas por par (full, active, CoreMark) con separación clara entre pares
    x_pos = [0.0, 0.92, 2.35, 3.27, 4.70, 5.62]
    bar_w = 0.62

    bottoms = [0.0] * len(entries)
    for cat in CATS_5:
        vals = [e[2][cat] for e in entries]
        ax.bar(
            x_pos, vals, width=bar_w, bottom=bottoms,
            color=CAT_COLORS[cat], edgecolor="white", linewidth=0.9,
            label=CAT_LABELS[cat], zorder=3,
        )
        # Escribir el porcentaje dentro de cada segmento suficientemente alto (>= 7 %)
        for x, b, v in zip(x_pos, bottoms, vals):
            if v >= 7:
                txt_color = "white" if cat != "Latent" else CARBON_TEXT
                ax.text(x, b + v / 2.0, f"{v}%", ha="center", va="center",
                        fontsize=9.5, fontweight="bold", family="monospace", color=txt_color, zorder=4)
        bottoms = [b + v for b, v in zip(bottoms, vals)]

    # Anotaciones clave encima de cada barra: tasa dañina en (0,0) y scrubs BRAM en (1,1)
    for x, (_grp, cfg_key, d) in zip(x_pos, entries):
        harm = d["Wrong_Result"] + d["Timed_Out"] + d["Exception"]
        if cfg_key == "0,0":
            ax.text(x, 102.0, f"Dañinos: {harm}%", ha="center", va="bottom",
                    fontsize=8.8, fontweight="bold", color=CARBON_RED)
        else:
            ax.text(x, 102.0, f"0% dañinos\n({d['scrubs']} scrubs)",
                    ha="center", va="bottom", fontsize=8.4, fontweight="bold", color=CARBON_GREEN)

    # Etiquetas de eje X limpias (solo nombre del escenario debajo de cada par, sin datos extra)
    ax.set_xticks(x_pos)
    ax.set_xticklabels(["(0,0)\nBase", "(1,1)\nEndur."] * 3, fontsize=9, color=CARBON_TEXT)
    for gx, gtitle in [(0.46, "vec_sum (BRAM full)"),
                       (2.81, "vec_sum (active)"),
                       (5.16, "CoreMark (active)")]:
        ax.text(gx, -19.5, gtitle, ha="center", va="top", fontsize=9.8, fontweight="bold", color=CARBON_TEXT)

    # Flecha destacando la caída de Latent en (1,1): 72 % -> 52 % -> 33 % por encima sin cruzar textos
    # ax.annotate(
    #     "Latent en (1,1): 72% → 52% → 33%",
    #     xy=(5.62, 113.0), xytext=(2.81, 121.0),
    #     ha="center", va="center", fontsize=9.2, fontweight="bold", color="#6E4E00",
    #     bbox=dict(boxstyle="round,pad=0.35", facecolor="#FFF8E1", edgecolor=CARBON_YELLOW, lw=1.1),
    #     arrowprops=dict(arrowstyle="->", color="#6E4E00", lw=1.4, connectionstyle="arc3,rad=-0.10"),
    # )

    ax.set_ylim(0, 118)
    ax.set_yticks([0, 20, 40, 60, 80, 100])
    ax.set_ylabel("Porcentaje de ejecuciones (%)", fontsize=10.2, color=CARBON_TEXT)
    ax.set_title("Impacto del acotado activo de memoria y salto a CoreMark",
                 loc="left", fontsize=12.5, fontweight="bold", color=CARBON_TEXT, pad=22)
    ax.text(0.0, 1.02, "Distribución Travessini (N=100 por configuración, seed=42, Vivado XSim)",
            transform=ax.transAxes, ha="left", va="bottom", fontsize=9.2, color=CARBON_MUTED)
    ax.legend(loc="upper center", bbox_to_anchor=(0.5, -0.24), ncol=5, frameon=False, fontsize=8.5)

    fig.subplots_adjust(bottom=0.26, top=0.86)
    fig.savefig(out_path, dpi=dpi, bbox_inches="tight")
    plt.close(fig)


def plot_02_coremark_ablation_ci(plt, campaign, out_path: Path, dpi: int):
    """Figura 2: Matriz de ablación CoreMark (4x100) + IC 95 % Wilson y tasa ponderada."""
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13.2, 5.4), gridspec_kw={"width_ratios": [1.08, 1.0]})
    style_axes(ax1)
    style_axes(ax2)

    xs = list(range(len(CONFIGS)))
    labels = [c[1] for c in CONFIGS]

    # --- Panel A: Barras apiladas 100 % Travessini ---
    bottoms = [0.0] * len(CONFIGS)
    for cat in CATS_5:
        vals = [sum(1 for r in campaign[c[0]]["rows"] if r["outcome"] == cat) for c in CONFIGS]
        ax1.bar(xs, vals, width=0.58, bottom=bottoms, color=CAT_COLORS[cat],
                edgecolor="white", linewidth=0.9, label=CAT_LABELS[cat], zorder=3)
        for x, b, v in zip(xs, bottoms, vals):
            if v >= 6:
                txt_color = "white" if cat != "Latent" else CARBON_TEXT
                ax1.text(x, b + v / 2.0, f"{v}%", ha="center", va="center",
                         fontsize=9.5, fontweight="bold", family="monospace", color=txt_color, zorder=4)
        bottoms = [b + v for b, v in zip(bottoms, vals)]

    # Etiquetar segmentos diminutos (0 < v < 6 %) encima de su barra con código de color
    for x, c_item in zip(xs, CONFIGS):
        rows = campaign[c_item[0]]["rows"]
        tiny = [
            (cat, sum(1 for r in rows if r["outcome"] == cat))
            for cat in CATS_5
        ]
        tiny = [(cat, cnt) for cat, cnt in tiny if 0 < cnt < 6]
        if tiny:
            ax1.annotate(
                "", xy=(x, 100.2), xytext=(x, 103.3),
                arrowprops=dict(arrowstyle="-|>", color=CARBON_MUTED, lw=0.9, mutation_scale=8),
                zorder=4,
            )
            short_names = {"Wrong_Result": "Wrong", "Timed_Out": "Tout", "Exception": "Exc"}
            for i, (cat, cnt) in enumerate(tiny):
                ax1.text(
                    x, 104.2 + i * 4.4, f"{cnt}% {short_names.get(cat, cat)}",
                    ha="center", va="bottom", fontsize=8.2, fontweight="bold",
                    family="monospace", color=CAT_COLORS[cat], zorder=5,
                )

    ax1.set_xticks(xs)
    ax1.set_xticklabels(labels, fontsize=9.5, color=CARBON_TEXT)
    ax1.set_ylim(0, 115)
    ax1.set_yticks([0, 20, 40, 60, 80, 100])
    ax1.set_ylabel("Porcentaje de ejecuciones (%)", fontsize=10.2, color=CARBON_TEXT)
    ax1.set_title("A. Taxonomía Travessini en CoreMark (N=100)", loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT)
    ax1.legend(loc="upper center", bbox_to_anchor=(0.5, -0.14), ncol=2, frameon=False, fontsize=8.5)

    # --- Panel B: Dañinos crudos + IC 95 % Wilson + ponderación física por bits activos ---
    raw_k, raw_n, raw_pct, err_lo, err_hi, weighted_pct = [], [], [], [], [], []
    for cfg_key, _lbl, _stem in CONFIGS:
        rows = campaign[cfg_key]["rows"]
        k = sum(1 for r in rows if r["outcome"] in HARMFUL_CATS)
        n = len(rows)
        lo, hi = wilson_ci(k, n)
        p = k / n
        raw_k.append(k)
        raw_n.append(n)
        raw_pct.append(p * 100.0)
        err_lo.append(max(0.0, (p - lo) * 100.0))
        err_hi.append(max(0.0, (hi - p) * 100.0))
        weighted_pct.append(post_stratified_harmful(rows, cfg_key, campaign[cfg_key]["log"]) * 100.0)

    ax2.bar(xs, raw_pct, width=0.48, color=[CARBON_RED, CARBON_ORANGE, CARBON_BLUE, CARBON_GREEN],
            alpha=0.88, edgecolor=CARBON_TEXT, linewidth=0.7,
            label="Tasa cruda (muestreo 1/3) + margen IC 95% Wilson", zorder=3)
    ax2.errorbar(xs, raw_pct, yerr=[err_lo, err_hi], fmt="none", ecolor=CARBON_TEXT,
                 elinewidth=1.6, capsize=6, capthick=1.4, zorder=4)
    ax2.scatter(xs, weighted_pct, marker="D", s=68, color="#002D9C", edgecolor="white",
                linewidth=1.1, zorder=5, label="Tasa ponderada por tamaño real en bits")

    # Etiquetas numéricas claras junto a cada barra y rombo
    for x, k_val, n_val, r_val, hi_e, w_val in zip(xs, raw_k, raw_n, raw_pct, err_hi, weighted_pct):
        if r_val > 5:
            ax2.text(x, r_val + hi_e + 1.5, f"Cruda: {r_val:.0f}%\nPond.: {w_val:.1f}%",
                     ha="center", va="bottom", fontsize=8.8, fontweight="bold", family="monospace", color=CARBON_TEXT)
        elif r_val > 0:
            ax2.text(x, r_val + hi_e + 1.8, f"Cruda: {r_val:.0f}% ({k_val}/{n_val})\nPond.: {w_val:.2f}%",
                     ha="center", va="bottom", fontsize=8.8, fontweight="bold", family="monospace", color="#0043CE")
        else:
            cp_one_sided = clopper_pearson_upper_zero(n_val) * 100.0
            ax2.text(x, hi_e + 1.8,
                     f"0/{n_val} (0.0%)\nIC Wilson ≤ {hi_e:.2f}%\n(unilat. 95% ≤ {cp_one_sided:.2f}%)",
                     ha="center", va="bottom", fontsize=8.4, fontweight="bold", family="monospace", color=CARBON_GREEN)

    ax2.set_xticks(xs)
    ax2.set_xticklabels(labels, fontsize=9.5, color=CARBON_TEXT)
    ax2.set_ylim(0, 56)
    ax2.set_ylabel("Tasa de fallos dañinos (%)", fontsize=10.2, color=CARBON_TEXT)
    ax2.set_title("B. Margen de error (Wilson 95%) vs. área real", loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT)
    ax2.legend(loc="upper center", bbox_to_anchor=(0.5, -0.14), ncol=1, frameon=False, fontsize=8.5)

    fig.suptitle("Ablación 1-SEU en CoreMark (mem=active, K=8, seed=42)",
                 x=0.04, ha="left", fontsize=12.8, fontweight="bold", color=CARBON_TEXT, y=0.98)
    fig.tight_layout(rect=[0, 0.08, 1, 0.93])
    fig.savefig(out_path, dpi=dpi, bbox_inches="tight")
    plt.close(fig)


def plot_03_checkpoints_savings_amdahl(plt, campaign, val_data, out_path: Path, dpi: int):
    """Figura 3: Tiempos reales K=0/2/8 (N=25) y escalado de Amdahl frente a K."""
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13.4, 5.4), gridspec_kw={"width_ratios": [1.0, 1.08]})
    style_axes(ax1)
    style_axes(ax2)

    # --- Panel A: Datos reales medidos N=25 (val_ckpt_coremark) ---
    items = [
        ("base", "0,0", "(0,0)\nK=0"),
        ("ckpt2", "0,0", "(0,0)\nK=2"),
        ("ckpt8", "0,0", "(0,0)\nK=8"),
        ("base", "1,1", "(1,1)\nK=0"),
        ("ckpt2", "1,1", "(1,1)\nK=2"),
        ("ckpt8", "1,1", "(1,1)\nK=8"),
    ]
    x_pos = [0.0, 0.85, 1.70, 2.85, 3.70, 4.55]
    pre_v = [val_data[(m, c)]["t_pre_s"] for m, c, _ in items]
    post_v = [val_data[(m, c)]["t_post_s"] for m, c, _ in items]
    snap_v = [val_data[(m, c)]["t_snap_amort_s"] for m, c, _ in items]

    ax1.bar(x_pos, pre_v, width=0.62, color=CARBON_ORANGE, edgecolor="white",
            label="t_pre_inj medio (fase atacada por ckpt)", zorder=3)
    ax1.bar(x_pos, post_v, width=0.62, bottom=pre_v, color=CARBON_BLUE, edgecolor="white",
            label="t_post_inj medio (irreductible)", zorder=3)
    top_pre_post = [a + b for a, b in zip(pre_v, post_v)]
    ax1.bar(x_pos, snap_v, width=0.62, bottom=top_pre_post, color=CARBON_GRAY80, edgecolor="white",
            label="Coste de crear snapshots (repartido entre 25 corridas)", zorder=3)

    # Etiquetas de speedup sobre tiempo total real (incluyendo Golden y t_snap_gen)
    base_tot_00 = val_data[("base", "0,0")]["total_s"]
    base_tot_11 = val_data[("base", "1,1")]["total_s"]
    for x, (m, cfg_key, _lbl), a, b, s in zip(x_pos, items, pre_v, post_v, snap_v):
        tot_h = a + b + s
        ref_tot = base_tot_00 if cfg_key == "0,0" else base_tot_11
        sp = ref_tot / val_data[(m, cfg_key)]["total_s"]
        if a >= 14.0:
            ax1.text(x, a / 2.0, f"{a:.1f}s", ha="center", va="center",
                     fontsize=8.5, fontweight="bold", family="monospace", color="white", zorder=4)
        ax1.text(x, a + b / 2.0, f"{b:.1f}s", ha="center", va="center",
                 fontsize=8.5, fontweight="bold", family="monospace", color="white", zorder=4)
        tag = "Base\n1.00×" if m == "base" else f"{sp:.2f}×\n(pre {pre_v[0 if cfg_key=='0,0' else 3]/a:.1f}×)"
        ax1.text(x, tot_h + 2.5, tag, ha="center", va="bottom",
                 fontsize=8.2, fontweight="bold", family="monospace", color=CARBON_TEXT)

    ax1.set_xticks(x_pos)
    ax1.set_xticklabels([it[2] for it in items], fontsize=9, color=CARBON_TEXT)
    ax1.set_ylim(0, 158)
    ax1.set_ylabel("Tiempo medio por corrida (s)", fontsize=10.2, color=CARBON_TEXT)
    ax1.set_title("A. Validación real N=25: aplastamiento de t_pre_inj",
                  loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT)
    ax1.legend(loc="upper center", bbox_to_anchor=(0.5, -0.14), ncol=1, frameon=False, fontsize=8.4)

    # --- Panel B: Curva de rendimientos decrecientes K=1..32 y techo Amdahl ---
    k_vals = [1, 2, 4, 8, 16, 32]
    log11 = campaign["1,1"]["log"]
    t_ej_11 = log11["t_ej_ms"] / 1000.0
    curve_100, red_max_100, s_max_100 = amdahl_campaign_curve(
        t_ej_11, log11["warmup"], log11["golden_cycles"], 100, k_vals, t_dump_s=0.5
    )
    curve_1000, red_max_1000, s_max_1000 = amdahl_campaign_curve(
        t_ej_11, log11["warmup"], log11["golden_cycles"], 1000, k_vals, t_dump_s=0.5
    )

    x_idx = list(range(len(k_vals)))
    y_100 = [r[2] for r in curve_100]
    y_1000 = [r[2] for r in curve_1000]

    ax2.plot(x_idx, y_1000, marker="s", linewidth=2.2, color=CARBON_BLUE, label="Modelo (1,1) N=1,000 corridas", zorder=4)
    ax2.plot(x_idx, y_100, marker="o", linewidth=2.2, color=CARBON_GREEN, label="Modelo (1,1) N=100 corridas", zorder=4)
    ax2.axhline(red_max_1000, linestyle=":", color=CARBON_BLUE, linewidth=1.3,
                label=f"Techo Amdahl N=1,000: {red_max_1000:.1f}% ({s_max_1000:.2f}×)")
    ax2.axhline(red_max_100, linestyle="--", color=CARBON_GREEN, linewidth=1.3,
                label=f"Techo Amdahl N=100: {red_max_100:.1f}% ({s_max_100:.2f}×)")

    # Destacar K=8 en N=100 (87.5 % de la reducción teórica alcanzable) con etiqueta justo debajo
    k8_idx = k_vals.index(8)
    ax2.scatter([k8_idx], [y_100[k8_idx]], s=42, color=CARBON_RED, edgecolor="white", linewidth=0.7, zorder=6)
    ax2.annotate(
        f"K=8 elegido: {y_100[k8_idx]:.1f}%\n(87.5% del techo Amdahl)",
        xy=(k8_idx, y_100[k8_idx] - 0.8), xytext=(k8_idx, 30.0),
        ha="center", va="center", fontsize=8.8, fontweight="bold", color="#A2191F",
        bbox=dict(boxstyle="round,pad=0.35", facecolor="#FFF1F1", edgecolor=CARBON_RED, lw=1.1),
        arrowprops=dict(arrowstyle="->", color="#A2191F", lw=1.2, connectionstyle="arc3,rad=0.0"),
        zorder=5,
    )

    # Caja resumen con los números reales de la campaña 4 x 100
    savings = compute_campaign_savings(campaign)
    t_no_h = savings["tot_t_est_no_s"] / 3600.0
    t_real_h = savings["tot_t_actual_s"] / 3600.0
    t_sav_h = savings["tot_t_saved_s"] / 3600.0
    cyc_sav_m = savings["tot_cyc_saved"] / 1e6
    cyc_sav_pct = 100.0 * savings["tot_cyc_saved"] / savings["tot_cyc_no_ckpt"]
    sp_camp = savings["tot_t_est_no_s"] / savings["tot_t_actual_s"]
    ax2.text(
        0.97, 0.05,
        f"Campaña real 4×100 (K=8):\n"
        f"• Ciclos: -{cyc_sav_m:.1f} M (-{cyc_sav_pct:.1f}%)\n"
        f"• Tiempo: {t_no_h:.2f} h → {t_real_h:.2f} h\n"
        f"• Ahorro: {t_sav_h:.2f} h ({sp_camp:.2f}×)",
        transform=ax2.transAxes, ha="right", va="bottom", fontsize=8.3, family="monospace", color=CARBON_TEXT,
        bbox=dict(boxstyle="round,pad=0.4", facecolor=CARBON_SURFACE, edgecolor=CARBON_BORDER, lw=1),
    )

    ax2.set_xticks(x_idx)
    ax2.set_xticklabels([f"K={k}\n({k-1} snaps)" for k in k_vals], fontsize=8.8, color=CARBON_TEXT)
    ax2.set_ylim(0, 56)
    ax2.set_ylabel("Reducción de tiempo total (%)", fontsize=10.2, color=CARBON_TEXT)
    ax2.set_title("B. Escalado con K tramos vs. techo Ley de Amdahl",
                  loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT)
    ax2.legend(loc="upper center", bbox_to_anchor=(0.5, -0.14), ncol=2, frameon=False, fontsize=8.2)

    fig.suptitle("Eficiencia de simulación con snapshots en 4 estados (Vivado XSim v2025.2)",
                 x=0.04, ha="left", fontsize=12.8, fontweight="bold", color=CARBON_TEXT, y=0.98)
    fig.tight_layout(rect=[0, 0.08, 1, 0.93])
    fig.savefig(out_path, dpi=dpi, bbox_inches="tight")
    plt.close(fig)


def plot_04_detect_latency_exposure(plt, campaign, out_path: Path, dpi: int):
    """Figura 4: Latencias de detección HW en (1,1) en escala logarítmica (ciclos y ms @ 100 MHz)."""
    rows = campaign["1,1"]["rows"]
    raw_detectors = [
        ("tmr_pc", "TMR PC", CARBON_GREEN),
        ("tmr_ctrl", "TMR Ctrl", CARBON_TEAL),
        ("reg_sbe", "cpuregs ECC", CARBON_BLUE),
        ("dmem_sbe", "DMEM ECC", CARBON_ORANGE),
        ("imem_sbe", "IMEM ECC", CARBON_RED),
    ]
    detectors = []
    for src, title_d, color in raw_detectors:
        cnt_d = sum(1 for r in rows if r["detect_src"] == src)
        if cnt_d > 0:
            detectors.append((src, f"{title_d}\n({src}, n={cnt_d})", color))
    n_det_total = sum(1 for r in rows if r["detect_src"] != "none")

    fig, ax = plt.subplots(figsize=(10.2, 5.4))
    style_axes(ax)
    ax.set_yscale("log")

    xs = list(range(1, len(detectors) + 1))
    mean_labeled = False
    # En escala log no existe el 0 exacto: representamos tmr_*=0 en y=1 con etiqueta explícita "0 cyc"
    for idx, (src, _lbl, color) in enumerate(detectors, start=1):
        vals = [int(r["detect_latency"]) for r in rows if r["detect_src"] == src]
        plot_vals = [max(v, 1) for v in vals]

        if not src.startswith("tmr_"):
            ax.boxplot(
                [plot_vals], positions=[idx], widths=0.42, showfliers=False,
                medianprops=dict(color=CARBON_TEXT, linewidth=2.2),
                boxprops=dict(color=color, linewidth=1.6),
                whiskerprops=dict(color=color, linewidth=1.3),
                capprops=dict(color=color, linewidth=1.3),
                zorder=3,
            )

        # Puntos individuales con un ligero desplazamiento determinista para ver la dispersión real
        n_v = len(plot_vals)
        offsets = [0.0 if n_v == 1 else -0.14 + 0.28 * (i / max(n_v - 1, 1)) for i in range(n_v)]
        ax.scatter([idx + off for off in offsets], plot_vals, s=28, color=color, alpha=0.82,
                   edgecolor="white", linewidth=0.5, zorder=4)

        med = statistics.median(vals)
        mean_v = statistics.mean(vals)
        if src.startswith("tmr_"):
            ax.text(idx, 2.0, "0 cyc exactos\n(0 ns, 100% comb.)", ha="center", va="bottom",
                    fontsize=9, fontweight="bold", color=color)
        else:
            # Marcar media con rombo y etiqueta clara encima del máximo
            lbl_mean = "Media aritmética" if not mean_labeled else None
            mean_labeled = True
            ax.scatter([idx], [mean_v], marker="D", s=55, color=CARBON_TEXT, zorder=5,
                       label=lbl_mean)
            top_y = max(plot_vals) * 1.45
            med_ms = (med / SYS_CLK_HZ) * 1e3
            mean_ms = (mean_v / SYS_CLK_HZ) * 1e3
            med_str = f"{med_ms*1e3:.2f} µs" if med_ms < 1.0 else f"{med_ms:.2f} ms"
            mean_str = f"{mean_ms*1e3:.1f} µs" if mean_ms < 1.0 else f"{mean_ms:.2f} ms"
            ax.text(
                idx, top_y,
                f"Mediana: {med:,.0f} cyc ({med_str})\nMedia: {mean_v:,.0f} cyc ({mean_str})",
                ha="center", va="bottom", fontsize=8.0, fontweight="bold", family="monospace", color=CARBON_TEXT,
                bbox=dict(boxstyle="round,pad=0.28", facecolor=CARBON_SURFACE, edgecolor=color, lw=1.0),
            )

    ax.set_xticks(xs)
    ax.set_xticklabels([d[1] for d in detectors], fontsize=9.5, color=CARBON_TEXT)
    ax.set_ylim(0.7, 6.0e7)
    ax.set_ylabel("Latencia de detección HW (ciclos RTL, escala log)", fontsize=10.2, color=CARBON_TEXT)
    ax.set_title(f"Brecha de latencia de saneamiento en (1,1) — {n_det_total} detecciones sobre N={len(rows)}",
                 loc="left", fontsize=12.0, fontweight="bold", color=CARBON_TEXT, pad=20)
    ax.text(0.0, 1.015, "Comparativa TMR inmediato vs. ECC oportunista (cpuregs) vs. ECC por demanda (BRAM)",
            transform=ax.transAxes, ha="left", va="bottom", fontsize=9.0, color=CARBON_MUTED)

    # Eje Y secundario a la derecha convertido directamente a tiempo físico en placa @ 100 MHz
    ax_r = ax.twinx()
    ax_r.set_yscale("log")
    y_lo, y_hi = ax.get_ylim()
    ax_r.set_ylim((y_lo / SYS_CLK_HZ) * 1e3, (y_hi / SYS_CLK_HZ) * 1e3)
    ax_r.spines["top"].set_visible(False)
    ax_r.spines["left"].set_visible(False)
    ax_r.spines["right"].set_color(CARBON_AXIS)
    ax_r.tick_params(colors=CARBON_MUTED, length=4, width=0.8)
    ax_r.set_ylabel("Tiempo físico equivalente en FPGA @ 100 MHz (ms)", fontsize=10.2, color=CARBON_TEXT)

    # Anotación compacta sobre la zona libre izquierda (sin invadir la etiqueta de DMEM)
    lat_tot = sum(1 for r in rows if r["outcome"] == "Latent")
    def _blk_lat(blk):
        sub = [r for r in rows if r["block"] == blk]
        lat_blk = sum(1 for r in sub if r["outcome"] == "Latent")
        return f"{lat_blk}/{len(sub)} ({100.0*lat_blk/len(sub):.0f}%)" if sub else "0/0"

    ax.text(
        0.02, 0.96,
        f"Además, {lat_tot}/{len(rows)} quedaron Latent:\n"
        f"• IMEM: {_blk_lat('IMEM')} | DMEM: {_blk_lat('DMEM')}\n"
        f"• CPU_SOC: {_blk_lat('CPU_SOC')}",
        transform=ax.transAxes, ha="left", va="top", fontsize=8.4, color=CARBON_TEXT,
        bbox=dict(boxstyle="round,pad=0.35", facecolor="#FFF8E1", edgecolor=CARBON_YELLOW, lw=1.1),
    )
    ax.legend(loc="lower right", frameon=True, facecolor="white", edgecolor=CARBON_BORDER, fontsize=8.8)

    fig.tight_layout()
    fig.savefig(out_path, dpi=dpi, bbox_inches="tight")
    plt.close(fig)


def plot_05_p4_roadmap_leo_parallel(plt, campaign, out_path: Path, dpi: int):
    """Figura 5 (Opcional P4): Riesgo Poisson de DBE en LEO (1 año) y escalado paralelo."""
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13.6, 5.4), gridspec_kw={"width_ratios": [1.12, 1.0]})
    style_axes(ax1)
    style_axes(ax2)

    # Estimación de palabras latentes en (1,1) a partir de la fracción Latent real en IMEM y DMEM
    rows11 = campaign["1,1"]["rows"]
    log11 = campaign["1,1"]["log"]
    imem_sub = [r for r in rows11 if r["block"] == "IMEM"]
    dmem_sub = [r for r in rows11 if r["block"] == "DMEM"]
    lat_imem_f = sum(1 for r in imem_sub if r["outcome"] == "Latent") / max(len(imem_sub), 1)
    lat_dmem_f = sum(1 for r in dmem_sub if r["outcome"] == "Latent") / max(len(dmem_sub), 1)
    lat_words = round(lat_imem_f * log11["imem_active_w"] + lat_dmem_f * log11["dmem_active_w"])

    # --- Panel A: Probabilidad de >= 1 DBE en 1 año (365 días) en órbita LEO ---
    orbits = [
        ("LEO tranquila\n($r = 10^{-7}$ /bit·día)", 1e-7),
        ("LEO polar / SSO\n($r = 10^{-6}$ /bit·día)", 1e-6),
        ("LEO severa / SAA\n($r = 10^{-5}$ /bit·día)", 1e-5),
    ]
    scenarios = [
        (f"Sin scrubber ({lat_words:,} w latentes)", lambda r: leo_dbe_probability(r, 365.0, lat_words, None), CARBON_ORANGE),
        ("Sin scrubber (40 KB = 10,240 w)", lambda r: leo_dbe_probability(r, 365.0, TOTAL_BRAM_WORDS_40KB, None), CARBON_RED),
        ("Scrubber cada 1 min (40 KB)", lambda r: leo_dbe_probability(r, 365.0, TOTAL_BRAM_WORDS_40KB, 60.0 / 86400.0), CARBON_BLUE),
        ("Scrubber cada 1 s (40 KB)", lambda r: leo_dbe_probability(r, 365.0, TOTAL_BRAM_WORDS_40KB, 1.0 / 86400.0), CARBON_GREEN),
    ]

    ax1.set_yscale("log")
    x_orb = [0.0, 1.0, 2.0]
    w = 0.19
    offsets = [-1.5 * w, -0.5 * w, 0.5 * w, 1.5 * w]
    for off, (s_lbl, fn, color) in zip(offsets, scenarios):
        vals = [fn(r) for _, r in orbits]
        xs_bar = [x + off for x in x_orb]
        ax1.bar(xs_bar, vals, width=w * 0.92, color=color, edgecolor="white", label=s_lbl, zorder=3)
        for xb, v in zip(xs_bar, vals):
            txt = f"{v:.1f}%" if v >= 1.0 else (f"{v:.2f}%" if v >= 0.01 else f"{v:.1e}%")
            ax1.text(xb, v * 1.35, txt, ha="center", va="bottom",
                     fontsize=6.9, rotation=55, fontweight="bold", family="monospace", color=CARBON_TEXT)

    ax1.set_xticks(x_orb)
    ax1.set_xticklabels([o[0] for o in orbits], fontsize=9, color=CARBON_TEXT)
    ax1.set_ylim(1e-8, 6000.0)
    ax1.set_ylabel("Probabilidad de ≥ 1 DBE en 1 año (%, log)", fontsize=10.2, color=CARBON_TEXT)
    ax1.set_title("A. Riesgo de acumulación SBE→DBE (Poisson, 365 días)",
                  loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT, pad=12)
    ax1.legend(loc="upper center", bbox_to_anchor=(0.5, -0.19), ncol=2, frameon=False, fontsize=8.0)

    # --- Panel B: Proyección de tiempo de campaña 4xN con paralelismo en 8 núcleos ---
    savings = compute_campaign_savings(campaign)["per_cfg"]
    meta = campaign.get("_meta")
    t100_seq = sum(v["t_actual_s"] for v in savings.values()) / 3600.0
    if meta and meta.get("jobs", 1) >= 4 and meta.get("wall_parallel_s"):
        t100_par4 = meta["wall_parallel_s"] / 3600.0
        par4_lbl = f"4 configs en paralelo\n({meta['jobs']} núcleos, medido)"
    else:
        t100_par4 = max(v["t_actual_s"] for v in savings.values()) / 3600.0
        par4_lbl = "4 configs en paralelo\n(4 núcleos, estimado)"
    t100_par8 = t100_seq / 8.0

    t1000_cfgs = {
        k: (v["t_ej_s"] + v["t_snap_gen_s"] + 1000.0 * v["t_flt_avg_s"]) / 3600.0
        for k, v in savings.items()
    }
    t1000_seq = sum(t1000_cfgs.values())
    t1000_par4 = max(t1000_cfgs.values())
    t1000_par8 = t1000_seq / 8.0

    modes = [
        ("Secuencial\n(1 núcleo)", [t100_seq, t1000_seq], CARBON_GRAY60),
        (par4_lbl, [t100_par4, t1000_par4], CARBON_BLUE),
        ("Sharding ideal\n(8 núcleos)", [t100_par8, t1000_par8], CARBON_GREEN),
    ]
    gx = [0.0, 1.0]
    bw = 0.24
    for off, (m_lbl, vals, color) in zip([-bw, 0.0, bw], modes):
        xb = [g + off for g in gx]
        ax2.bar(xb, vals, width=bw * 0.92, color=color, edgecolor="white", label=m_lbl, zorder=3)
        for x, v, v_seq in zip(xb, vals, [t100_seq, t1000_seq]):
            sp = v_seq / v
            lbl_v = f"{v:.2f} h" if sp < 1.05 else f"{v:.1f} h\n({sp:.1f}×)"
            ax2.text(x, v + 1.5, lbl_v, ha="center", va="bottom",
                     fontsize=8.3, fontweight="bold", family="monospace", color=CARBON_TEXT)

    ax2.set_xticks(gx)
    ax2.set_xticklabels(["Matriz 4×100\n(actual, K=8)", "Matriz 4×1,000\n(IC 95% ≤ 0.30%, K=8)"],
                        fontsize=9.5, color=CARBON_TEXT)
    ax2.set_ylim(0, 99.0)
    ax2.set_ylabel("Tiempo total wall-clock de campaña (horas)", fontsize=10.2, color=CARBON_TEXT)
    ax2.set_title("B. Escalado paralelo en host de 8 núcleos (K=8)",
                  loc="left", fontsize=11, fontweight="bold", color=CARBON_TEXT)
    ax2.legend(loc="upper center", bbox_to_anchor=(0.5, -0.19), ncol=2, frameon=False, fontsize=8.2)

    fig.suptitle("Propuestas P4: Background Scrubber (arquitectura) y paralelismo XSim (simulación)",
                 x=0.04, ha="left", fontsize=12.8, fontweight="bold", color=CARBON_TEXT, y=0.98)
    fig.tight_layout(rect=[0, 0.10, 1, 0.93])
    fig.savefig(out_path, dpi=dpi, bbox_inches="tight")
    plt.close(fig)


# ---------------------------------------------------------------------------
# Verificación numérica en consola y punto de entrada CLI
# ---------------------------------------------------------------------------

def print_data_summary(campaign, val_data):
    """Imprime un resumen de comprobación de los datos cargados (sin requerir matplotlib)."""
    print("=== Resumen de comprobación (plot_fi_results.py) ===")
    for cfg_key, _lbl, _stem in CONFIGS:
        rows = campaign[cfg_key]["rows"]
        harm = sum(1 for r in rows if r["outcome"] in HARMFUL_CATS)
        lo, hi = wilson_ci(harm, len(rows))
        w_rate = post_stratified_harmful(rows, cfg_key, campaign[cfg_key]["log"]) * 100.0
        print(f"  ({cfg_key}) N={len(rows)} | cruda={harm}% IC95=[{lo*100:.2f}%, {hi*100:.2f}%] | ponderada={w_rate:.2f}%")

    sav = compute_campaign_savings(campaign)
    print(f"  Ciclos campaña 4x100: {sav['tot_cyc_no_ckpt']:,} -> {sav['tot_cyc_with_ckpt']:,} "
          f"(ahorro={sav['tot_cyc_saved']:,} = {100*sav['tot_cyc_saved']/sav['tot_cyc_no_ckpt']:.2f}%)")
    print(f"  Tiempo campaña 4x100: {sav['tot_t_est_no_s']/3600:.2f}h -> {sav['tot_t_actual_s']/3600:.2f}h "
          f"(ahorro={sav['tot_t_saved_s']/3600:.2f}h, {sav['tot_t_est_no_s']/sav['tot_t_actual_s']:.3f}x)")
    print(f"  Validación N=25 (1,1): K=0 {val_data[('base','1,1')]['total_s']:.1f}s -> "
          f"K=2 {val_data[('ckpt2','1,1')]['total_s']:.1f}s -> K=8 {val_data[('ckpt8','1,1')]['total_s']:.1f}s")


def main():
    ap = argparse.ArgumentParser(description="Genera gráficas de resultados FI de HPicoRV32 (CoreMark + checkpoints)")
    ap.add_argument("--campaign-dir", type=Path, default=DEFAULT_CAMPAIGN_DIR,
                    help="Directorio con los 4 CSV/log de campaña (def: results/xsim/coremark_active_n100)")
    ap.add_argument("--val-dir", type=Path, default=DEFAULT_VAL_DIR,
                    help="Directorio con validación base/ckpt2/ckpt8 (def: results/xsim/val_ckpt_coremark)")
    ap.add_argument("-o", "--out-dir", type=Path, default=None,
                    help="Carpeta de salida (def: <campaign-dir>/plots)")
    ap.add_argument("--fmt", nargs="+", choices=("png", "svg", "pdf"), default=["png"],
                    help="Formatos de salida (def: png; ej: --fmt png pdf)")
    ap.add_argument("--dpi", type=int, default=300, help="Resolución en DPI para PNG (def: 300)")
    ap.add_argument("--check-data", action="store_true",
                    help="Solo verifica los cálculos leyendo CSV/logs sin generar gráficas")
    args = ap.parse_args()

    campaign = load_campaign_data(args.campaign_dir)
    val_data = load_val_ckpt_breakdown(args.val_dir)
    print_data_summary(campaign, val_data)

    if args.check_data:
        return

    # Import diferido con backend no interactivo ('Agg') para funcionar en servidores sin X11/GUI
    os.environ.setdefault("MPLCONFIGDIR", "/tmp/mpl_hpicorv32")
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    # Tipografía IBM Plex Sans + IBM Plex Mono (estilo IBM Carbon), con fallback estándar
    plt.rcParams.update({
        "font.family": "sans-serif",
        "font.sans-serif": ["IBM Plex Sans", "DejaVu Sans"],
        "font.monospace": ["IBM Plex Mono", "DejaVu Sans Mono"],
        "text.color": CARBON_TEXT,
        "axes.labelcolor": CARBON_TEXT,
        "font.size": 10,
        "axes.titlesize": 11,
        "axes.labelsize": 10.2,
        "figure.facecolor": "white",
        "axes.facecolor": "white",
    })

    out_dir = args.out_dir if args.out_dir is not None else (args.campaign_dir / "plots")
    out_dir.mkdir(parents=True, exist_ok=True)
    outputs = [
        ("01_mem_active_vs_full", lambda p: plot_01_mem_active_vs_full(plt, campaign, p, args.dpi)),
        ("02_coremark_ablation_ci", lambda p: plot_02_coremark_ablation_ci(plt, campaign, p, args.dpi)),
        ("03_checkpoints_savings_amdahl", lambda p: plot_03_checkpoints_savings_amdahl(plt, campaign, val_data, p, args.dpi)),
        ("04_detect_latency_exposure", lambda p: plot_04_detect_latency_exposure(plt, campaign, p, args.dpi)),
        ("05_p4_roadmap_leo_parallel", lambda p: plot_05_p4_roadmap_leo_parallel(plt, campaign, p, args.dpi)),
    ]

    for fmt in args.fmt:
        for stem, draw_fn in outputs:
            out_file = out_dir / f"{stem}.{fmt}"
            draw_fn(out_file)
            print(f"  [OK] {out_file}")


if __name__ == "__main__":
    main()
