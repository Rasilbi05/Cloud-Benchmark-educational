"""Aplicación web sin estado para las pruebas de carga de ACPD.

Rutas:
  GET /work?n=<iteraciones>  trabajo de CPU proporcional a n
  GET /health                «ok», solo para probar en local

En las máquinas virtuales /health lo responde Nginx directamente y esta
ruta no se usa (ver app/nginx/acpd-bench.conf).
"""

import hashlib
import os
import re
import socket
import time

from flask import Flask, jsonify, request

app = Flask(__name__)
# Mantener el orden host, n, ms en el JSON de respuesta y no escapar acentos.
app.json.sort_keys = False
app.json.ensure_ascii = False

PATRON_ENTERO = re.compile(r"[0-9]+")


def leer_n_max():
    """Devuelve N_MAX, el coste máximo por petición, leído del entorno.

    Falla al arrancar si la variable no existe o no es un entero positivo,
    para que un despliegue mal configurado se note de inmediato.
    """
    valor = os.environ.get("N_MAX")
    if valor is None:
        raise RuntimeError(
            "Falta la variable de entorno N_MAX (tope de iteraciones de /work)."
        )
    if PATRON_ENTERO.fullmatch(valor) is None or int(valor) < 1:
        raise RuntimeError(
            f"N_MAX debe ser un entero positivo; valor recibido: {valor!r}"
        )
    return int(valor)


N_MAX = leer_n_max()


def calcular(n):
    """Devuelve el resultado de n rondas de SHA-256 encadenadas."""
    digest = hashlib.sha256(b"acpd-bench").digest()
    for _ in range(n):
        digest = hashlib.sha256(digest).digest()
    return digest


def error(motivo):
    """Respuesta 400 con el motivo en JSON."""
    return jsonify(error=motivo), 400


@app.get("/health")
def health():
    """Respuesta barata para el health check (en la VM la sirve Nginx)."""
    return "ok", 200, {"Content-Type": "text/plain; charset=utf-8"}


@app.get("/work")
def work():
    """Calcula n iteraciones de SHA-256 y devuelve quién lo ha hecho."""
    valores = request.args.getlist("n")
    if not valores:
        return error("falta el parámetro n")
    if len(valores) > 1:
        return error("el parámetro n debe aparecer una sola vez")
    if PATRON_ENTERO.fullmatch(valores[0]) is None:
        return error("n debe ser un entero positivo")

    try:
        n = int(valores[0])
    except ValueError:  # cadena de dígitos desmesurada
        return error("n no es un entero válido")
    if n < 1:
        return error("n debe ser un entero positivo")
    if n > N_MAX:
        return error(f"n supera el máximo permitido ({N_MAX})")

    inicio = time.perf_counter()
    calcular(n)
    ms = (time.perf_counter() - inicio) * 1000

    return jsonify(host=socket.gethostname(), n=n, ms=round(ms, 2))


if __name__ == "__main__":
    # Solo para pruebas en local; en las VM se arranca con Gunicorn.
    app.run(host="127.0.0.1", port=8000)
