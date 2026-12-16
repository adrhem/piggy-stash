#!/usr/bin/env python3
# Thesis instrument, kept verbatim in Spanish: the thesis (Annex C) cites its output and CSV columns.
"""Muestrea memoria y CPU de cada contenedor y servicio del sistema desde cgroups v2.

Instrumento del apartado 4.5 de la tesis. Registra todos los componentes; la
clasificación entre gestión y aplicaciones se aplica después, al analizar el CSV.

Uso (24 h, una muestra por minuto, en segundo plano):
    systemd-run --user --unit=muestreo python3 scripts/measure/cgroup-sample.py \
        recursos-AAAA-MM-DD.csv
Análisis: cgroup-analyze.py.
Columnas: hora UTC, tipo, nombre, memory.current, inactive_file (bytes), usage_usec de cpu.stat y
memory.swap.current (bytes; vacío si el núcleo no lo expone).
Memoria de trabajo = memory_current - inactive_file. CPU = diferencia de usage_usec entre muestras.
"""

import argparse
import csv
from datetime import datetime, timezone
from pathlib import Path
import subprocess
import tempfile
import time

CGROUP = Path("/sys/fs/cgroup")
HEADER = ["hora_utc", "tipo", "nombre", "memory_current", "inactive_file", "cpu_usage_usec", "memory_swap_current"]


def read_key(path, key):
    for line in path.read_text().splitlines():
        name, value = line.split()
        if name == key:
            return int(value)
    raise KeyError(f"{key} no está en {path}")


def docker_names():
    out = subprocess.run(["docker", "ps", "--no-trunc", "--format", "{{.ID}} {{.Names}}"],
                         capture_output=True, text=True, check=True).stdout
    return dict(line.split() for line in out.splitlines())


def sample(root, names):
    rows = []
    for unit in sorted((root / "system.slice").iterdir()):
        if unit.name.endswith(".service"):
            kind, name = "servicio", unit.name.removesuffix(".service")
        elif unit.name.startswith("docker-") and unit.name.endswith(".scope"):
            cid = unit.name.removeprefix("docker-").removesuffix(".scope")
            kind, name = "contenedor", names.get(cid, cid[:12])
        else:
            continue
        try:
            rows.append([kind, name, int((unit / "memory.current").read_text()),
                         read_key(unit / "memory.stat", "inactive_file"),
                         read_key(unit / "cpu.stat", "usage_usec"),
                         swap.read_text().strip() if (swap := unit / "memory.swap.current").exists() else ""])
        except (FileNotFoundError, ProcessLookupError):  # la unidad se detuvo o no contabiliza memoria
            continue
    return rows


def self_test():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for unit, mem in (("docker-abc123.scope", 300), ("cron.service", 100), ("init.scope", 5)):
            (root / "system.slice" / unit).mkdir(parents=True)
            (root / "system.slice" / unit / "memory.current").write_text(f"{mem}\n")
            (root / "system.slice" / unit / "memory.stat").write_text("anon 10\ninactive_file 40\n")
            (root / "system.slice" / unit / "cpu.stat").write_text("usage_usec 7\nuser_usec 5\n")
        (root / "system.slice" / "cron.service" / "memory.swap.current").write_text("8\n")
        (root / "system.slice" / "detenido.service").mkdir()  # sin contadores: se omite
        rows = sample(root, {"abc123": "vaultwarden"})
        assert rows == [["servicio", "cron", 100, 40, 7, "8"], ["contenedor", "vaultwarden", 300, 40, 7, ""]], rows
    print("self-test OK")


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("salida", nargs="?", type=Path, help="CSV de salida; si existe, se agregan filas")
parser.add_argument("--horas", type=float, default=24)
parser.add_argument("--intervalo", type=int, default=60, help="segundos entre muestras (60 por defecto)")
parser.add_argument("--self-test", action="store_true", help="comprueba la lectura con cgroups simulados")
args = parser.parse_args()

if args.self_test:
    self_test()
    raise SystemExit
if not args.salida or args.horas <= 0 or args.intervalo <= 0:
    parser.error("se requiere la ruta de salida, y --horas e --intervalo deben ser positivos")

args.salida.parent.mkdir(parents=True, exist_ok=True)
names = docker_names()
total = int(args.horas * 3600 / args.intervalo)
new_file = not args.salida.exists() or args.salida.stat().st_size == 0
start = time.monotonic()
with args.salida.open("a", newline="") as out:
    writer = csv.writer(out)
    if new_file:
        writer.writerow(HEADER)
    for i in range(total):
        # Programa cada muestra respecto al inicio para que el retraso de lectura no se acumule.
        time.sleep(max(0, start + i * args.intervalo - time.monotonic()))
        if any(u.name.removeprefix("docker-").removesuffix(".scope") not in names
               for u in (CGROUP / "system.slice").glob("docker-*.scope")):
            names = docker_names()  # contenedor nuevo o recreado; solo entonces se consulta a Docker
        now = datetime.now(timezone.utc).isoformat(timespec="seconds")
        writer.writerows([now, *row] for row in sample(CGROUP, names))
        out.flush()  # si se interrumpe, las muestras ya escritas se conservan
