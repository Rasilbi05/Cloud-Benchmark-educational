#!/usr/bin/env python3
"""Analiza los datos de k6 de results/raw/ y genera las tablas y gráficas comparativas.

Uso:  python analizar.py                       datos del repo -> results/analysis/salida/
      python analizar.py --raw DIR --salida DIR   datos de prueba (las gráficas lo indican)

El mismo tratamiento para las dos nubes. Qué significa cada métrica: README.md de esta carpeta.
"""
import argparse
import json
import sys
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from matplotlib.ticker import FuncFormatter, MaxNLocator

RAIZ = Path(__file__).resolve().parents[1]
RAW_REPO = RAIZ / "raw"

# --- Parámetros del análisis (a revisar por el grupo) -------------------------------------
VENTANA = 30          # s; tamaño de los tramos en que se agrupan las peticiones
SEGUIDAS = 3          # ventanas seguidas que debe durar un cambio para darlo por bueno
FACTOR_LATENCIA = 2   # degradado: mediana de la ventana > 2 veces la del inicio de la prueba...
MAX_PERDIDAS = 0.05   # ...o más del 5 % de peticiones con error o no enviadas
P95_LENTO_MS = 1000   # cola vaciada: el p95 de la ventana baja de este valor
REFERENCIA_MIN = 2    # minutos iniciales que se usan como latencia de referencia
REPETICIONES = 3

# --- Escenarios: deben coincidir con load-tests/pruebas.js ---------------------------------
DURACION_MIN = {"calibracion": 4, "linea-base": 5, "rampa": 25, "pico": 2 + 1 / 6 + 15 + 1 / 6 + 3, "fallo": 12}
PICO_SUBIDA_MIN = 2
PICO_BAJADA_MIN = 2 + 1 / 6 + 15
MISMA_CARGA = ("linea-base", "fallo")

NUBES = {"aws": "AWS", "azure": "Azure"}
COLOR = {"aws": "#f47230", "azure": "#257de0"}
TITULO = {"calibracion": "Calibración", "linea-base": "Línea base", "rampa": "Rampa", "pico": "Pico", "fallo": "Fallo"}
TINTA, TINTA2, REJILLA = "#191919", "#666666", "#e4e4e4"

METRICAS = {
    "enviadas_s": ("Carga enviada (peticiones/s)", 1),
    "peticiones_s": ("Peticiones/s terminadas (incluye errores)", 1),
    "p50_ms": ("Latencia mediana (ms)", 0),
    "p95_ms": ("Latencia p95 (ms)", 0),
    "p99_ms": ("Latencia p99 (ms)", 0),
    "errores_pct": ("Errores (%)", 2),
    "no_enviadas_pct": ("Peticiones no enviadas (%)", 2),
    "saturacion_s": ("Saturación: segundos desde el inicio", 0),
    "saturacion_pct": ("Saturación: carga (% de la capacidad)", 0),
    "saturacion_rps": ("Saturación: carga (peticiones/s)", 1),
    "reaccion_s": ("Reacción del autoescalado (s)", 0),
    "reaccion_carga_pct": ("Carga al entrar la 3.ª VM (% de la capacidad)", 0),
    "recuperacion_pico_s": ("Servicio normalizado tras la subida: mediana y pérdidas (s)", 0),
    "cola_vacia_s": ("Servicio normalizado tras la subida: p95 por debajo de 1 s (s)", 0),
    "deteccion_s": ("Detección del fallo: último error recibido (s)", 0),
    "deteccion_envio_s": ("Detección del fallo: último envío fallido (s)", 0),
    "recuperacion_s": ("Recuperación de la VM (s)", 0),
}

EJE = FuncFormatter(lambda y, _: f"{y:g}".replace(".", ","))  # coma decimal
avisos: list[str] = []


def avisar(texto):
    avisos.append(texto)
    print(f"AVISO: {texto}", file=sys.stderr)


def num(x, dec=1):
    return "–" if x is None or pd.isna(x) else f"{x:.{dec}f}".replace(".", ",")


def leer_clave_valor(ruta):
    lineas = (l.split("#")[0].strip() for l in ruta.read_text(encoding="utf-8").splitlines())
    return {k.strip(): v.strip() for k, v in (l.split("=", 1) for l in lineas if "=" in l)}


# --- Lectura -------------------------------------------------------------------------------
def leer_csv(ruta):
    """Devuelve (peticiones, respuestas por host, no enviadas). Tiempos en segundos Unix.

    k6 anota cada petición cuando TERMINA; el envío se obtiene restando la duración.
    """
    d = pd.read_csv(ruta, usecols=["metric_name", "timestamp", "metric_value", "status", "extra_tags"],
                    dtype={"metric_name": "category", "status": "str", "extra_tags": "str"})
    d["t"] = d["timestamp"] / 1000
    p = d[d.metric_name == "http_req_duration"]
    p = pd.DataFrame({"fin": p.t, "ms": p.metric_value, "ok": p.status == "200"})
    p["envio"] = p.fin - p.ms / 1000
    h = d[d.metric_name == "peticiones_por_host"]
    h = pd.DataFrame({"t": h.t, "host": h.extra_tags.str.extract(r"host=([^&]+)")[0]}).sort_values("t")
    n = d[d.metric_name == "dropped_iterations"]
    n = pd.DataFrame({"t": n.t, "n": n.metric_value})
    return p.sort_values("envio").reset_index(drop=True), h.reset_index(drop=True), n


def cargar(raw):
    pruebas = []
    for ruta_meta in sorted(raw.glob("*/*/*.meta.txt")):
        base = ruta_meta.name.removesuffix(".meta.txt")
        ruta = lambda ext: ruta_meta.with_name(base + ext)
        meta = leer_clave_valor(ruta_meta)
        nube, esc = meta["nube"], meta["escenario"]
        nombre = f"{nube}/{esc}/{base}"
        notas = leer_clave_valor(ruta(".notas.txt")) if ruta(".notas.txt").exists() else {}
        if notas.get("descartada"):
            avisar(f"{nombre}: descartada ({notas['descartada']}). No entra en el análisis.")
            continue
        if not ruta(".csv.gz").exists() or not ruta(".json").exists():
            avisar(f"{nombre}: falta el .csv.gz o el .json. No entra en el análisis.")
            continue
        pet, hosts, perdidas = leer_csv(ruta(".csv.gz"))
        if pet.empty:
            avisar(f"{nombre}: no hay peticiones. No entra en el análisis.")
            continue
        pruebas.append({
            "nombre": nombre, "nube": nube, "escenario": esc, "rep": int(meta["repeticion"]),
            "meta": meta, "notas": notas, "minuto": float(meta.get("minuto", 60)),
            "capacidad": float(meta["capacidad"]) if meta.get("capacidad") else np.nan,
            "resumen": json.loads(ruta(".json").read_text(encoding="utf-8"))["metrics"],
            "pet": pet, "hosts": hosts, "perdidas": perdidas, "t0": pet.envio.min(),
        })
    return pruebas


def comprobar(p):
    """Avisa de lo que haría que una repetición no fuera comparable."""
    if p["meta"].get("codigo_salida", "0") != "0":
        avisar(f"{p['nombre']}: k6 terminó con código {p['meta']['codigo_salida']}.")
    duracion = p["pet"].envio.max() - p["t0"]
    prevista = DURACION_MIN[p["escenario"]] * p["minuto"]
    if duracion < 0.95 * prevista:
        avisar(f"{p['nombre']}: duró {duracion:.0f} s de los {prevista:.0f} previstos.")
    total = p["resumen"]["http_reqs"]["values"]["count"]
    if total != len(p["pet"]):
        avisar(f"{p['nombre']}: el .json tiene {total:.0f} peticiones y el .csv.gz {len(p['pet'])}.")
    iniciales = p["hosts"][p["hosts"].t < p["t0"] + p["minuto"]].host.nunique()
    if iniciales != 2:
        avisar(f"{p['nombre']}: empezó con {iniciales} VMs respondiendo, no con 2.")
    if p["escenario"] in ("linea-base", "calibracion") and p["hosts"].host.nunique() > 2:
        avisar(f"{p['nombre']}: entró una tercera VM y no debía.")


def comprobar_conjunto(pruebas):
    clave = pd.DataFrame([{**{k: p[k] for k in ("nube", "escenario", "rep")},
                           "n": p["meta"]["n"], "cap": p["meta"].get("capacidad", "")} for p in pruebas])
    if clave.n.nunique() > 1:
        avisar(f"Hay pruebas con distinto N ({', '.join(sorted(clave.n.unique()))}): no son comparables.")
    for esc in [e for e in DURACION_MIN if e != "calibracion"]:
        for nube in NUBES:
            g = clave[(clave.nube == nube) & (clave.escenario == esc)]
            if g.rep.nunique() != REPETICIONES:
                avisar(f"{nube}/{esc}: hay {g.rep.nunique()} repeticiones de {REPETICIONES}.")
            if g.rep.duplicated().any():
                avisar(f"{nube}/{esc}: número de repetición duplicado. Marca la que sobra como descartada.")
            if g.cap.nunique() > 1:
                avisar(f"{nube}/{esc}: las repeticiones usan distinta CAPACIDAD.")
        if esc in MISMA_CARGA and clave[clave.escenario == esc].cap.nunique() > 1:
            avisar(f"{esc}: la carga debería ser la misma en las dos nubes y no lo es.")


# --- Métricas ------------------------------------------------------------------------------
def por_ventanas(p):
    """Serie temporal por ventanas, según la hora de ENVÍO de cada petición."""
    ancho = VENTANA * p["minuto"] / 60
    total = int(np.ceil(round(DURACION_MIN[p["escenario"]] * p["minuto"] / ancho, 6)))
    tramo = lambda t: ((t - p["t0"]) // ancho).astype(int)
    pet, per, h = p["pet"], p["perdidas"], p["hosts"]
    g = pet.groupby(tramo(pet.envio))
    v = pd.DataFrame({"enviadas": g.size(), "errores": g.ok.apply(lambda s: (~s).sum()),
                      "p50": g.ms.median(), "p95": g.ms.quantile(0.95)}).reindex(range(total))
    v["completadas"] = pet[pet.ok].groupby(tramo(pet[pet.ok].fin)).size()
    v["no_enviadas"] = per.groupby(tramo(per.t)).n.sum() if len(per) else 0.0
    v["vms"] = h.groupby(tramo(h.t)).host.nunique()
    contar = ["enviadas", "errores", "completadas", "no_enviadas", "vms"]
    v[contar] = v[contar].fillna(0)
    v["pedidas"] = v.enviadas + v.no_enviadas
    v["perdidas_pct"] = 100 * (v.errores + v.no_enviadas) / v.pedidas.where(v.pedidas > 0)
    for c in ("pedidas", "completadas"):
        v[c + "_s"] = v[c] / ancho
    v["t"] = v.index * ancho
    ref = pet.ms[(pet.envio < p["t0"] + REFERENCIA_MIN * p["minuto"]) & pet.ok].median()
    v["lenta"] = v.p95 > P95_LENTO_MS
    v["degradada"] = (v.p50 > FACTOR_LATENCIA * ref) | (v.perdidas_pct > 100 * MAX_PERDIDAS)
    return v


def primer_cambio(v, valor, desde=0.0, hasta=np.inf, columna="degradada"):
    """Segundo en que empieza la primera racha de SEGUIDAS ventanas con columna == valor."""
    s = v[(v.t >= desde) & (v.t < hasta)]
    racha = (s[columna] == valor).astype(int)
    seguidas = racha[::-1].rolling(SEGUIDAS).sum()[::-1]
    buenas = s.t[seguidas == SEGUIDAS]
    return buenas.iloc[0] if len(buenas) else np.nan


def entrada_tercera_vm(p):
    primeras = p["hosts"].groupby("host").t.min().sort_values()
    return primeras.iloc[2] - p["t0"] if len(primeras) > 2 else np.nan


def metricas_fallo(p):
    r = {}
    horas = {}
    for k in ("apagado", "arranque"):
        try:
            horas[k] = pd.Timestamp(p["notas"][k]).timestamp()
        except (KeyError, ValueError):
            avisar(f"{p['nombre']}: falta la hora de «{k}» en su .notas.txt. Sin ella no hay detección ni recuperación.")
            return r
    apagado, arranque = horas["apagado"], horas["arranque"]
    if not p["t0"] < apagado < arranque < p["pet"].fin.max():
        avisar(f"{p['nombre']}: las horas de apagado y arranque no caen dentro de la prueba. ¿Están en UTC?")
        return r
    p["marcas"] = {"VM apagada": apagado - p["t0"], "Arranque": arranque - p["t0"]}
    pet, h = p["pet"], p["hosts"]
    malas = pet[~pet.ok & (pet.fin >= apagado) & (pet.envio < arranque)]
    if len(malas):
        r["deteccion_s"] = malas.fin.max() - apagado
        r["deteccion_envio_s"] = max(0.0, malas.envio.max() - apagado)
    else:
        avisar(f"{p['nombre']}: ninguna petición falló tras el apagado; no se puede medir la detección.")
    # La VM caída es la que más tiempo lleva callada cuando se pide el arranque.
    ultima = h[h.t < arranque].groupby("host").t.max().sort_values()
    if arranque - ultima.iloc[0] < 30 * p["minuto"] / 60:
        avisar(f"{p['nombre']}: todas las VMs respondían justo antes del arranque; no se identifica la caída.")
        return r
    vuelta = h[(h.host == ultima.index[0]) & (h.t >= arranque)].t
    if len(vuelta):
        r["recuperacion_s"] = vuelta.iloc[0] - arranque
        p["marcas"]["VM de vuelta"] = vuelta.iloc[0] - p["t0"]
    else:
        avisar(f"{p['nombre']}: la VM caída no volvió a responder antes de acabar la prueba.")
    return r


def metricas(p):
    m, esc = p["resumen"], p["escenario"]
    valor = lambda metrica, campo: m.get(metrica, {}).get("values", {}).get(campo, 0)
    peticiones, perdidas = valor("http_reqs", "count"), valor("dropped_iterations", "count")
    dur = m["http_req_duration"]["values"]
    r = {"nube": p["nube"], "escenario": esc, "rep": p["rep"], "prueba": p["nombre"],
         "enviadas_s": (peticiones + perdidas) / (DURACION_MIN[esc] * p["minuto"]),
         "peticiones_s": valor("http_reqs", "rate"),
         "p50_ms": dur["med"], "p95_ms": dur["p(95)"], "p99_ms": dur["p(99)"],
         "errores_pct": 100 * valor("http_req_failed", "rate"),
         "no_enviadas_pct": 100 * perdidas / (peticiones + perdidas)}
    v = p["ventanas"] = por_ventanas(p)
    p["marcas"] = {}
    ancho = VENTANA * p["minuto"] / 60

    def carga_en(t):
        return v.pedidas_s[(v.t <= t) & (v.t + ancho > t)].iloc[0]

    if esc in ("rampa", "pico"):
        subida = PICO_SUBIDA_MIN * p["minuto"] if esc == "pico" else 0.0
        tercera = entrada_tercera_vm(p)
        if pd.isna(tercera):
            avisar(f"{p['nombre']}: no entró una tercera VM.")
        elif tercera < subida:
            avisar(f"{p['nombre']}: la tercera VM ya estaba antes de la subida; la reacción no es válida.")
        else:
            r["reaccion_s"] = tercera - subida
            r["reaccion_carga_pct"] = 100 * carga_en(tercera) / p["capacidad"]
            p["marcas"]["Entra la 3.ª VM"] = tercera
        if esc == "rampa":
            sat = primer_cambio(v, True)
            if pd.notna(sat):
                r.update(saturacion_s=sat, saturacion_rps=carga_en(sat),
                         saturacion_pct=100 * carga_en(sat) / p["capacidad"])
        else:
            mala = primer_cambio(v, True, subida)
            if pd.notna(mala):
                buena = primer_cambio(v, False, mala, PICO_BAJADA_MIN * p["minuto"])
                r["recuperacion_pico_s"] = buena - subida
                if pd.isna(buena):
                    avisar(f"{p['nombre']}: el servicio no volvió a la normalidad mientras duró el pico.")
            # La mediana no ve la cola que queda en una parte de las VMs; el p95, sí.
            lenta = primer_cambio(v, True, subida, columna="lenta")
            if pd.notna(lenta):
                r["cola_vacia_s"] = primer_cambio(v, False, lenta, PICO_BAJADA_MIN * p["minuto"], "lenta") - subida
                if pd.isna(r["cola_vacia_s"]):
                    avisar(f"{p['nombre']}: el p95 no bajó de {P95_LENTO_MS} ms mientras duró el pico.")
    elif esc == "fallo":
        r.update(metricas_fallo(p))
    return r


def fases(p):
    """Latencia y errores por fases: el resumen global mezcla antes, durante y después."""
    fin = DURACION_MIN[p["escenario"]] * p["minuto"]
    k = p["marcas"]
    if p["escenario"] == "pico":
        sub, baj = PICO_SUBIDA_MIN * p["minuto"], PICO_BAJADA_MIN * p["minuto"]
        tercera = k.get("Entra la 3.ª VM")
        if tercera and tercera < baj:
            cortes = [("Antes de la subida", 0, sub), ("Pico con 2 VMs", sub, tercera),
                      ("Pico con 3 VMs", tercera, baj), ("Después del pico", baj, fin)]
        else:
            cortes = [("Antes de la subida", 0, sub), ("Pico con 2 VMs", sub, baj), ("Después del pico", baj, fin)]
    elif p["escenario"] == "fallo" and "VM de vuelta" in k:
        cortes = [("Antes del fallo", 0, k["VM apagada"]), ("VM apagada", k["VM apagada"], k["Arranque"]),
                  ("VM arrancando", k["Arranque"], k["VM de vuelta"]), ("VM recuperada", k["VM de vuelta"], fin)]
    else:
        return []
    filas = []
    for i, (nombre, a, b) in enumerate(cortes):
        s = p["pet"][(p["pet"].envio >= p["t0"] + a) & (p["pet"].envio < p["t0"] + b)]
        t = p["perdidas"].t - p["t0"]
        perdidas = p["perdidas"].n[(t >= a) & (t < b)].sum()
        if s.empty:
            continue
        filas.append({"nube": p["nube"], "escenario": p["escenario"], "rep": p["rep"], "orden": i, "fase": nombre,
                      "duracion_s": b - a, "enviadas_s": (len(s) + perdidas) / (b - a),
                      "p50_ms": s.ms.median(), "p95_ms": s.ms.quantile(0.95), "p99_ms": s.ms.quantile(0.99),
                      "errores_pct": 100 * (~s.ok).mean(),
                      "no_enviadas_pct": 100 * perdidas / (len(s) + perdidas)})
    return filas


# --- Gráficas ------------------------------------------------------------------------------
def estilo():
    plt.rcParams.update({
        "font.size": 10, "text.color": TINTA, "axes.labelcolor": TINTA2, "axes.edgecolor": REJILLA,
        "xtick.color": TINTA2, "ytick.color": TINTA2, "axes.spines.top": False, "axes.spines.right": False,
        "axes.grid": True, "axes.axisbelow": True, "grid.color": REJILLA, "grid.linewidth": 0.8,
        "axes.titlesize": 11, "axes.titleweight": "bold", "axes.titlelocation": "left",
        "lines.linewidth": 2, "lines.solid_capstyle": "round", "legend.frameon": False,
        "figure.facecolor": "white", "savefig.dpi": 200})


def guardar(fig, args, nombre, titulo, nota=""):
    alto = fig.get_figheight()
    fig.suptitle(titulo, x=0.01, y=1 - 0.08 / alto, ha="left", va="top", fontsize=13, fontweight="bold").set_in_layout(False)
    if args.prueba:
        nota = "DATOS DE PRUEBA, NO SON RESULTADOS. " + nota
    fig.text(0.01, 0.08 / alto, nota, ha="left", va="bottom", fontsize=8.5, color=TINTA2)
    fig.tight_layout(rect=(0, 0.3 / alto, 1, 1 - 0.4 / alto))
    fig.savefig(args.salida / f"{nombre}.png")
    plt.close(fig)


def comparar(ax, datos, columnas, etiquetas, dec=0):
    """Barra = media de las repeticiones; punto = cada repetición."""
    ancho = 0.3
    for i, nube in enumerate(NUBES):
        g = datos[datos.nube == nube]
        for j, c in enumerate(columnas):
            vals = g[c].dropna() if c in g else pd.Series(dtype=float)
            x = j + (i - 0.5) * (ancho + 0.03)
            if vals.empty:
                ax.annotate("sin datos", (x, 0), xytext=(0, 3), textcoords="offset points",
                            ha="center", fontsize=8, color=TINTA2)
                continue
            ax.bar(x, vals.mean(), ancho, color=COLOR[nube])
            if len(vals) > 1:
                ax.scatter(x + np.linspace(-0.07, 0.07, len(vals)), vals, s=34, color=TINTA,
                           edgecolor="white", linewidth=1.2, zorder=3)
            ax.annotate(num(vals.mean(), dec), (x, vals.max()), xytext=(0, 7), textcoords="offset points",
                        ha="center", fontsize=9)
    ax.set_xticks(range(len(columnas)), etiquetas)
    ax.set_xlim(-0.6, len(columnas) - 0.4)
    ax.grid(axis="x", visible=False)
    maximo = np.nanmax(datos.reindex(columns=columnas).to_numpy(dtype=float), initial=0)
    ax.set_ylim(0, 1.18 * maximo if maximo > 0 else 1)
    ax.yaxis.set_major_formatter(EJE)


def leyenda_nubes(fig):
    marcas = [plt.Rectangle((0, 0), 1, 1, color=COLOR[n]) for n in NUBES]
    fig.legend(marcas, NUBES.values(), loc="upper right", ncols=2, bbox_to_anchor=(0.995, 1))


PIE_BARRAS = "Barra y número: media. Puntos: cada repetición."


def graf_latencia(res, args):
    escs = [e for e in MISMA_CARGA if (res.escenario == e).any()]
    if not escs:
        return
    fig, ejes = plt.subplots(1, len(escs), figsize=(5.2 * len(escs), 4), squeeze=False)
    for ax, e in zip(ejes[0], escs):
        # En fallo, el p99 son las peticiones que agotan la espera: aplastaría el resto de la gráfica.
        n = 2 if e == "fallo" else 3
        comparar(ax, res[res.escenario == e], ["p50_ms", "p95_ms", "p99_ms"][:n], ["Mediana", "p95", "p99"][:n])
        ax.set(title=TITULO[e], ylabel="Latencia (ms)")
    leyenda_nubes(fig)
    guardar(fig, args, "latencia", "Latencia con la misma carga", PIE_BARRAS + " El p99 de fallo está en resumen.md.")


def graf_errores(res, args):
    escs = [e for e in DURACION_MIN if e != "calibracion" and (res.escenario == e).any()]
    if not escs:
        return
    fig, ejes = plt.subplots(2, len(escs), figsize=(max(5.2, 2.7 * len(escs)), 5.6), squeeze=False)
    for j, e in enumerate(escs):
        for i, (c, texto) in enumerate((("errores_pct", "Con error (%)"), ("no_enviadas_pct", "No enviadas (%)"))):
            comparar(ejes[i][j], res[res.escenario == e], [c], [""], 2)
            if j == 0:
                ejes[i][j].set_ylabel(texto)
        ejes[0][j].set_title(TITULO[e])
    for fila in ejes:  # misma escala en todos los escenarios
        tope = max(ax.get_ylim()[1] for ax in fila)
        for ax in fila:
            ax.set_ylim(0, tope)
    leyenda_nubes(fig)
    guardar(fig, args, "errores", "Peticiones perdidas", PIE_BARRAS + " En rampa y pico cada nube recibe una carga distinta.")


def graf_tiempos(res, args):
    grupos = [("pico", "Pico, desde la subida", ["reaccion_s", "recuperacion_pico_s", "cola_vacia_s"],
               ["Entra la\n3.ª VM", "Normalizado\n(mediana)", "Normalizado\n(p95 < 1 s)"]),
              ("fallo", "Fallo", ["deteccion_envio_s", "deteccion_s", "recuperacion_s"],
               ["Último envío\nfallido", "Último error\nrecibido", "Vuelve la VM\ntras el arranque"])]
    grupos = [g for g in grupos if res[res.escenario == g[0]].reindex(columns=g[2]).notna().any(axis=None)]
    if not grupos:
        return
    fig, ejes = plt.subplots(1, len(grupos), figsize=(5.2 * len(grupos), 4), squeeze=False)
    for ax, (e, titulo, cols, etiquetas) in zip(ejes[0], grupos):
        comparar(ax, res[res.escenario == e], cols, etiquetas)
        ax.set(title=titulo, ylabel="Segundos")
    leyenda_nubes(fig)
    guardar(fig, args, "tiempos", "Autoescalado y recuperación", PIE_BARRAS)


def graf_evolucion(pruebas, esc, args):
    ps = [p for p in pruebas if p["escenario"] == esc]
    if not ps:
        return
    filas = [("completadas_s", "Peticiones/s"), ("p95", "Latencia p95 (s)"),
             ("perdidas_pct", "Perdidas (%)"), ("vms", "VMs")]
    fig, ejes = plt.subplots(len(filas), 2, figsize=(10.5, 9), sharex=True, sharey="row",
                             gridspec_kw={"height_ratios": [1.3, 1.3, 1, 0.9]})
    for j, nube in enumerate(NUBES):
        suyas = [p for p in ps if p["nube"] == nube]
        ejes[0][j].set_title(NUBES[nube])
        if not suyas:
            ejes[0][j].text(0.5, 0.5, "sin datos", transform=ejes[0][j].transAxes, ha="center", color=TINTA2)
            continue
        largo = VENTANA / 60
        juntas = pd.concat([p["ventanas"].assign(m=p["ventanas"].index * largo) for p in suyas])
        media = juntas.groupby("m").median(numeric_only=True)
        for i, (c, _) in enumerate(filas):
            ax, f = ejes[i][j], (1000 if c == "p95" else 1)
            modo = {"drawstyle": "steps-post"} if c == "vms" else {}
            if c == "completadas_s":
                ax.plot(media.index + largo / 2, media.pedidas_s, color=TINTA2, lw=1.5, label="Pedidas")
            x0 = 0 if c == "vms" else largo / 2
            if len(suyas) > 1 and c != "vms":
                for p in suyas:
                    ax.plot(p["ventanas"].index * largo + x0, p["ventanas"][c] / f, color=COLOR[nube], lw=1, alpha=0.35)
            ax.plot(media.index + x0, media[c] / f, color=COLOR[nube], label="Completadas", **modo)
        ejes[0][j].legend(loc="upper right", ncols=2, fontsize=9, frameon=True, framealpha=1, edgecolor="none")
        # Marcas: mediana de las repeticiones
        nombres = dict.fromkeys(k for p in suyas for k in p["marcas"])
        for n, nombre in enumerate(nombres):
            t = np.median([p["marcas"][nombre] / p["minuto"] for p in suyas if nombre in p["marcas"]])
            for i in range(len(filas)):
                ejes[i][j].axvline(t, color=TINTA2, lw=1.2, ls=(0, (5, 3)))
            ejes[3][j].annotate(f"{nombre} ({num(t)} min)", (t, (0.16, 0.03, 0.29)[n % 3]), xycoords=("data", "axes fraction"),
                                xytext=(4, 0), textcoords="offset points", fontsize=8,
                                bbox={"fc": "white", "ec": "none", "pad": 0.8})
        ejes[-1][j].set_xlabel("Minutos desde el inicio")
    for i, (c, texto) in enumerate(filas):
        ejes[i][0].set_ylabel(texto)
        tope = ejes[i][0].get_ylim()[1]
        ejes[i][0].set_ylim(0, {"vms": 3.5, "perdidas_pct": max(1, tope), "completadas_s": 1.25 * tope}.get(c, tope))
        ejes[i][0].yaxis.set_major_formatter(EJE)
    ejes[-1][0].yaxis.set_major_locator(MaxNLocator(integer=True))
    ejes[-1][0].xaxis.set_major_locator(MaxNLocator(integer=True))
    guardar(fig, args, f"evolucion-{esc}", f"{TITULO[esc]}: evolución",
            f"Ventanas de {VENTANA} s. Línea gruesa: mediana de las repeticiones; finas: cada una. Perdidas: con error o no enviadas. VMs: las que responden.")


def costes(raw, args):
    ruta = raw / "costes.csv"
    if not ruta.exists():
        avisar("No existe results/raw/costes.csv: no hay análisis de coste.")
        return None
    c = pd.read_csv(ruta, comment="#")
    faltan = {"nube", "sesion", "coste", "moneda"} - set(c.columns)
    if faltan or not c.nube.isin(NUBES).all():
        sys.exit("costes.csv debe tener las columnas nube,sesion,coste,moneda y nube debe ser aws o azure.")
    if c.moneda.nunique() > 1:
        avisar("costes.csv mezcla monedas: pásalo todo a una para tener la gráfica de coste.")
        return c
    sesiones = sorted(c.sesion.astype(str).unique())
    fig, ax = plt.subplots(figsize=(max(5.2, 1.6 * len(sesiones) + 2), 4))
    ancha = c.assign(sesion=c.sesion.astype(str)).pivot_table(index="nube", columns="sesion", values="coste", aggfunc="sum")
    comparar(ax, ancha.reset_index(), sesiones, sesiones, 2)
    ax.set_ylabel(f"Coste ({c.moneda.iloc[0]})")
    leyenda_nubes(fig)
    guardar(fig, args, "coste", "Coste por sesión de pruebas")
    return c


# --- Resumen -------------------------------------------------------------------------------
def tabla(cabecera, filas):
    return ["| " + " | ".join(cabecera) + " |", "|" + " --- |" * len(cabecera),
            *("| " + " | ".join(f) + " |" for f in filas), ""]


def celda(s, dec):
    s = s.dropna()
    if s.empty:
        return "–"
    texto = num(s.mean(), dec)
    return texto + (f" ({num(s.min(), dec)} a {num(s.max(), dec)}; n={len(s)})" if len(s) > 1 else " (n=1)")


def escribir_resumen(res, fas, cos, args):
    t = ["# Resultados", ""]
    if args.prueba:
        t += ["> **DATOS DE PRUEBA. No son resultados.**", ""]
    t += ["Generado por `analizar.py`; no editar a mano. Cada celda: media (mínimo a máximo; repeticiones).", ""]
    for esc in DURACION_MIN:
        d = res[res.escenario == esc]
        if d.empty:
            continue
        t += [f"## {TITULO[esc]}", ""]
        if esc in ("rampa", "pico"):
            t += ["Cada nube recibe el mismo porcentaje de **su** capacidad. Se comparan los tiempos y la evolución, "
                  "no las peticiones/s ni las latencias (INC-15).", ""]
        elif esc in MISMA_CARGA:
            t += ["Las dos nubes reciben la misma carga: latencias y errores son comparables.", ""]
        cols = [c for c in METRICAS if c in d and d[c].notna().any() and not (esc == "calibracion" and c == "enviadas_s")]
        t += tabla(["Métrica", *NUBES.values()],
                   [[METRICAS[c][0], *(celda(d.loc[d.nube == n, c], METRICAS[c][1]) for n in NUBES)] for c in cols])
        f = fas[fas.escenario == esc] if len(fas) else fas
        if len(f):
            t += ["Por fases (media de las repeticiones):", ""]
            filas = [[fase, NUBES[n], num(g.duracion_s.mean(), 0), num(g.enviadas_s.mean()), num(g.p50_ms.mean(), 0),
                      num(g.p95_ms.mean(), 0), num(g.errores_pct.mean(), 2), num(g.no_enviadas_pct.mean(), 2)]
                     for (_, fase, n), g in f.groupby(["orden", "fase", "nube"])]
            t += tabla(["Fase", "Nube", "Duración (s)", "Enviadas/s", "Mediana (ms)", "p95 (ms)", "Errores (%)", "No enviadas (%)"], filas)
    if cos is not None:
        t += ["## Coste", ""] + tabla(["Nube", "Sesión", "Coste"],
              [[NUBES[f.nube], str(f.sesion), f"{num(f.coste, 2)} {f.moneda}"] for f in cos.itertuples()])
    t += ["## Avisos", ""] + ([f"- {a}" for a in avisos] or ["Ninguno."]) + [""]
    (args.salida / "resumen.md").write_text("\n".join(t), encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--raw", type=Path, default=RAW_REPO, help="carpeta con <nube>/<escenario>/ (por defecto, results/raw)")
    ap.add_argument("--salida", type=Path, help="carpeta de salida")
    args = ap.parse_args()
    args.prueba = args.raw.resolve() != RAW_REPO.resolve()
    if args.salida is None:
        if args.prueba:
            ap.error("con --raw indica también --salida, para no mezclar datos de prueba con resultados")
        args.salida = Path(__file__).resolve().parent / "salida"

    pruebas = cargar(args.raw)
    if not pruebas:
        sys.exit(f"No hay pruebas en {args.raw}")
    args.salida.mkdir(parents=True, exist_ok=True)
    comprobar_conjunto(pruebas)
    for p in pruebas:
        comprobar(p)
    res = pd.DataFrame([metricas(p) for p in pruebas])
    fas = pd.DataFrame([f for p in pruebas for f in fases(p)])

    res.to_csv(args.salida / "metricas.csv", index=False, float_format="%.3f")
    if len(fas):
        fas.drop(columns="orden").to_csv(args.salida / "fases.csv", index=False, float_format="%.3f")
    estilo()
    graf_latencia(res, args)
    graf_errores(res, args)
    graf_tiempos(res, args)
    for esc in ("rampa", "pico", "fallo"):
        graf_evolucion(pruebas, esc, args)
    cos = costes(args.raw, args)
    escribir_resumen(res, fas, cos, args)
    print(f"{len(pruebas)} pruebas analizadas, {len(avisos)} avisos. Salida en {args.salida}")


if __name__ == "__main__":
    main()
