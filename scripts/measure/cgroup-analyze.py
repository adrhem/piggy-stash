#!/usr/bin/env python3
# Thesis instrument, kept verbatim in Spanish: the thesis (Annex C) cites its output and CSV columns.
"""Resume la memoria y el CPU de los componentes de gestión a partir del CSV de cgroup-sample.py.

Análisis del apartado 7.2.1 de la tesis (Tabla 7.1 y su figura). Toma las últimas --horas de cada
archivo. Si el archivo trae filas anteriores a la ventana válida, se indica su inicio con ruta@hora_utc;
para cortar también el final, ruta@inicio@fin (inicio puede ir vacío: ruta@@fin).

Uso:
    python3 scripts/measure/cgroup-analyze.py recursos-2026-11-07.csv recursos-2026-10-28.csv@2026-10-29T00:22:33
    python3 scripts/measure/cgroup-analyze.py recursos-2026-11-23b.csv@@2026-11-24T15:03:59
    python3 scripts/measure/cgroup-analyze.py --self-test
Figura (requiere matplotlib, solo para esta opción):
    python3 scripts/measure/cgroup-analyze.py A.csv B.csv --figura salida.png
Memoria de trabajo = memory_current - inactive_file. Umbral: 10⁹ bytes (lectura más exigente de 1 GB).
"""

import argparse
import csv
from collections import defaultdict
from datetime import datetime, timedelta
import io

# Planos de gestión y exposición de la Tabla 5.2. AppArmor y WireGuard no tienen proceso propio en system.slice.
GESTION = {"docker", "containerd", "docker-socket-proxy", "fail2ban", "crowdsec", "homepage", "dockerevents",
           "dockerevents-socat", "smtp-to-telegram", "diun", "nginx-proxy-manager", "cloudflared", "adguardhome",
           # Desde el 23 nov (bloqueo de CrowdSec en Cloudflare, 6.5); no existen en las corridas anteriores.
           "crowdsec-cloudflare-worker-bouncer", "crowdsec-cloudflare-fail-open"}
# Se reportan aparte: syslog-ng es temporal; cron ejecuta los respaldos junto con tareas ajenas a la gestión.
APARTE = ("syslog-ng", "cron")
UMBRAL = 10**9
MIB = 2**20


def load(fh, horas, desde="", hasta=""):
    """Devuelve [(hora, {nombre: (memory_current, trabajo, usage_usec, swap)})] de las últimas `horas` entre
    `desde` y `hasta`. Los CSV anteriores al 23 nov no traen memory_swap_current: cuenta como 0."""
    rows = defaultdict(dict)
    for r in csv.DictReader(fh):
        if r["hora_utc"] < desde or (hasta and r["hora_utc"] > hasta):
            continue
        cur = int(r["memory_current"])
        rows[r["hora_utc"]][r["nombre"]] = (cur, cur - int(r["inactive_file"]), int(r["cpu_usage_usec"]),
                                            int(r.get("memory_swap_current") or 0))
    fin = datetime.fromisoformat(max(rows))
    return [(h, rows[h]) for h in sorted(rows) if datetime.fromisoformat(h) > fin - timedelta(hours=horas)]


def memoria(muestras, nombres, i=1):
    """Serie de la suma de memoria (i=1 trabajo, i=0 total, i=3 swap) de `nombres` por muestra."""
    return [sum(v[i] for n, v in m.items() if n in nombres) for _, m in muestras]


def cpu(muestras, nombres):
    """Media y pico por intervalo, en % de un núcleo. Un contador que baja (contenedor recreado) no suma ese intervalo."""
    pct = []
    for (h0, a), (h1, b) in zip(muestras, muestras[1:]):
        seg = (datetime.fromisoformat(h1) - datetime.fromisoformat(h0)).total_seconds()
        usec = sum(max(0, b[n][2] - a[n][2]) for n in nombres if n in a and n in b)
        pct.append(usec / (seg * 1e6) * 100)
    return sum(pct) / len(pct), max(pct)


def reporte(ruta, muestras):
    print(f"{ruta}: {len(muestras)} muestras, {muestras[0][0]} -> {muestras[-1][0]}")
    todos = {n for _, m in muestras for n in m}
    grupos = [("Gestión", GESTION), ("Gestión + syslog-ng", GESTION | {"syslog-ng"}),
              ("Gestión + syslog-ng + cron", GESTION | set(APARTE)), ("Resto (apps y sistema)", todos - GESTION - set(APARTE))]
    for etiqueta, nombres in grupos:
        t = memoria(muestras, nombres)
        media, pico = cpu(muestras, nombres)
        print(f"  {etiqueta:27} trabajo máx {max(t)/1e9:.3f}e9 B ({max(t)/MIB:,.0f} MiB) a las "
              f"{muestras[t.index(max(t))][0]}, media {sum(t)/len(t)/MIB:,.0f} MiB, mín {min(t)/1e9:.3f}e9 B; "
              f"total máx {max(memoria(muestras, nombres, 0))/MIB:,.0f} MiB; CPU media {media:.1f} %, pico {pico:.1f} %")
    t = memoria(muestras, GESTION)
    print(f"  Muestras de la gestión por encima de 10⁹ B: {sum(x > UMBRAL for x in t)} de {len(t)}")
    sg, st = memoria(muestras, GESTION, 3), memoria(muestras, todos, 3)
    if max(st):
        print(f"  Swap: gestión máx {max(sg)/MIB:,.0f} MiB (mín {min(sg)/MIB:,.0f}), "
              f"todos los cgroups máx {max(st)/MIB:,.0f} MiB (mín {min(st)/MIB:,.0f})")
    print("  Por componente (trabajo máx / media / total máx, MiB):")
    for n in sorted(GESTION | set(APARTE), key=lambda n: -max(memoria(muestras, {n}))):
        s = memoria(muestras, {n})
        print(f"    {n:22} {max(s)/MIB:6,.0f} {sum(s)/len(s)/MIB:6,.0f} {max(memoria(muestras, {n}, 0))/MIB:6,.0f}")


def figura(corridas, salida):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    colores = ["#2a78d6", "#eb6834"]  # paleta categórica de referencia, ranuras 1 y 2, en orden fijo
    fig, ax = plt.subplots(figsize=(8, 4), dpi=200)
    for (ruta, muestras), color in zip(sorted(corridas, reverse=True), colores):
        t0 = datetime.fromisoformat(muestras[0][0])
        x = [(datetime.fromisoformat(h) - t0).total_seconds() / 3600 for h, _ in muestras]
        y = [v / 1e9 for v in memoria(muestras, GESTION)]
        etiqueta = f"Corrida del {t0.astimezone():%d-%m-%Y}"  # fecha en la hora local del servidor, como en la tesis
        ax.plot(x, y, color=color, linewidth=1.5, label=etiqueta)
    ax.axhline(UMBRAL / 1e9, color="#52514e", linewidth=1, linestyle="--")
    ax.text(24, UMBRAL / 1e9, "Umbral: 1 GB (10⁹ bytes)", ha="right", va="bottom", fontsize=8, color="#52514e")
    ax.set_xlim(0, 24)
    ax.set_xticks(range(0, 25, 4))
    ax.set_xlabel("Horas desde el inicio de la corrida")
    ax.set_ylabel("Memoria de trabajo (GB)")
    ax.grid(axis="y", color="#e4e3df", linewidth=0.6)
    ax.spines[["top", "right"]].set_visible(False)
    ax.legend(frameon=False, fontsize=8, loc="lower right")
    fig.tight_layout()
    fig.savefig(salida)
    print(f"Figura: {salida}")


def self_test():
    # Dos muestras a 60 s. "nginx-proxy-manager" se recrea (su contador baja) y no debe restar CPU.
    datos = io.StringIO(
        "hora_utc,tipo,nombre,memory_current,inactive_file,cpu_usage_usec\n"
        "2026-01-01T00:00:00+00:00,servicio,docker,900,300,0\n"
        "2026-01-01T00:00:00+00:00,contenedor,nginx-proxy-manager,500,100,9000000\n"
        "2026-01-01T00:00:00+00:00,contenedor,vaultwarden,700,0,0\n"
        "2026-01-01T00:01:00+00:00,servicio,docker,800,100,30000000\n"
        "2026-01-01T00:01:00+00:00,contenedor,nginx-proxy-manager,400,0,1000\n"
        "2026-01-01T00:01:00+00:00,contenedor,vaultwarden,700,0,60000000\n")
    m = load(datos, 24)
    assert memoria(m, GESTION) == [1000, 1100], memoria(m, GESTION)
    assert memoria(m, GESTION, 0) == [1400, 1200]
    assert cpu(m, GESTION) == (50.0, 50.0), cpu(m, GESTION)  # 30 s de CPU de docker en 60 s
    assert cpu(m, {"vaultwarden"}) == (100.0, 100.0)
    assert len(load(io.StringIO(datos.getvalue()), 0.01)) == 1  # ventana de 36 s: solo la última muestra
    assert len(load(io.StringIO(datos.getvalue()), 24, "2026-01-01T00:00:30")) == 1  # filas previas descartadas
    assert len(load(io.StringIO(datos.getvalue()), 24, "", "2026-01-01T00:00:30")) == 1  # filas posteriores descartadas
    assert memoria(m, GESTION, 3) == [0, 0]  # CSV sin columna de swap
    s = load(io.StringIO("hora_utc,tipo,nombre,memory_current,inactive_file,cpu_usage_usec,memory_swap_current\n"
                         "2026-01-01T00:00:00+00:00,servicio,docker,900,300,0,42\n"), 24)
    assert memoria(s, GESTION, 3) == [42]
    print("self-test OK")


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("csv", nargs="*", help="CSV de cgroup-sample.py, uno por corrida, con @inicio_utc opcional")
parser.add_argument("--horas", type=float, default=24, help="ventana al final de cada archivo (24 por defecto)")
parser.add_argument("--figura", help="PNG con la serie de memoria de la gestión de cada corrida")
parser.add_argument("--self-test", action="store_true", help="comprueba los cálculos con datos simulados")
args = parser.parse_args()

if args.self_test:
    self_test()
    raise SystemExit
if not args.csv or args.horas <= 0:
    parser.error("se requiere al menos un CSV y --horas positivo")
corridas = []
for arg in args.csv:
    ruta, _, rango = arg.partition("@")
    desde, _, hasta = rango.partition("@")
    with open(ruta, newline="") as fh:
        corridas.append((ruta, load(fh, args.horas, desde, hasta)))
    reporte(*corridas[-1])
if args.figura:
    figura(corridas, args.figura)
