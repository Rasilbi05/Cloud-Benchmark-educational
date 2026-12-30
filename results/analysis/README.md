# Análisis de resultados

`analizar.py` lee todo lo que haya en `results/raw/` y genera las tablas y gráficas de las dos nubes con el mismo tratamiento. Se puede ejecutar con la campaña a medias: avisa de lo que falta.

> Borrador del 30 dic 2026, pendiente de que lo revise Raúl. Probado con la calibración de las dos nubes y con el primer ensayo de Azure.

## Uso

Desde la raíz del repo, con Python 3.12 o posterior:

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r results/analysis/requirements.txt
python results/analysis/analizar.py
```

Todo sale en `results/analysis/salida/`, que se reescribe en cada ejecución:

| Fichero | Contenido |
| --- | --- |
| `resumen.md` | Tablas por escenario (media, mínimo y máximo) y lista de avisos |
| `metricas.csv`, `fases.csv` | Una fila por repetición, y por fase en pico y fallo |
| `latencia.png`, `errores.png`, `tiempos.png`, `coste.png` | Comparación entre nubes |
| `evolucion-<escenario>.png` | Peticiones/s, latencia, pérdidas y VMs a lo largo de la prueba |

Para probar el script con otros datos: `--raw DIR --salida DIR`. Las gráficas y el resumen indican que son datos de prueba.

## Qué hay que apuntar a mano

**1. Horas de la prueba de fallo.** Junto a los ficheros de cada repetición de `fallo`, un `<AAAAMMDD-HHMM>_rep<N>.notas.txt` con las horas UTC que muestra `prueba-fallo.sh`:

```
apagado=2026-12-31T10:03:02Z
arranque=2026-12-31T10:06:01Z
```

`apagado` es «Fallo provocado» y `arranque`, «Arranque pedido». Sin ellas no hay detección ni recuperación.

**2. Repeticiones que no valen.** Si los créditos de CPU llegan a 0 o algo sale mal, no se borran los datos. Se añade al `.notas.txt` de esa repetición, de cualquier escenario:

```
descartada=créditos de CPU agotados
```

**3. Coste.** `results/raw/costes.csv`, un día después de cada sesión y todo en la misma moneda:

```
nube,sesion,coste,moneda
```

## Cómo se calcula cada métrica

| Métrica | Cálculo |
| --- | --- |
| Peticiones/s, latencias, errores y no enviadas | Del `.json` de k6. Las latencias incluyen las peticiones con error |
| Saturación (rampa) | Primer momento en que el servicio está degradado |
| Reacción del autoescalado | Hasta la primera respuesta de un tercer `host`. En pico se cuenta desde la subida (minuto 2); en rampa, desde el inicio |
| Servicio normalizado (pico): mediana y pérdidas | Desde la subida hasta que el servicio deja de estar degradado, antes de que baje la carga |
| Servicio normalizado (pico): p95 | Desde la subida hasta que el p95 baja de 1 s durante 3 ventanas seguidas |
| Detección: último error recibido | Desde el apagado hasta que llega el último error. Es la definición de `load-tests/README.md` |
| Detección: último envío fallido | Desde el apagado hasta que se envía la última petición que falla |
| Recuperación de la VM | Desde el arranque hasta que el `host` caído vuelve a responder |

**Servicio degradado:** durante 3 ventanas seguidas de 30 s, la latencia mediana supera el doble de la de los 2 primeros minutos, o se pierde más del 5 % de las peticiones. La precisión de estos tiempos es, por tanto, de 30 s.

**k6 anota cada petición cuando termina**, no cuando se envía. El script resta la duración para saber cuándo salió.

## Para decidir en la revisión

- **Qué detección se publica.** Una petición enviada a la VM apagada puede esperar hasta 60 s antes de fallar. El último error recibido puede incluir esa espera; el último envío fallido, no, y refleja mejor cuándo el balanceador deja de usar la VM. Se calculan los dos. En el primer ensayo de Azure: 92 s y 32 s.
- **Los umbrales de «degradado»** (doble de la mediana, 5 %, 3 ventanas) son una propuesta. Están al principio de `analizar.py`. Conviene fijarlos con el ensayo y no cambiarlos después. En la rampa de Azure dan la saturación a 26,4 peticiones/s, muy cerca de las 26,1 de la calibración.
- **Cuándo se da el pico por superado.** La mediana no ve la cola que queda en una parte de las VMs. En el primer ensayo de Azure se normaliza a los 480 s, justo cuando entra la tercera VM, pero en ese momento una de cada tres peticiones tardaba todavía hasta 15 s. Con el p95 son 630 s. Se calculan los dos.

## Limitaciones

- La CPU de CloudWatch y Azure Monitor no se analiza. La de Azure se guarda en `results/raw/azure/metricas/`; falta la de AWS y acordar un formato.
- Las horas del fallo son del reloj del portátil y las peticiones, del reloj del generador. Los dos deben estar sincronizados por NTP.
- `DURACION_MIN` y los tiempos del pico repiten los de `load-tests/pruebas.js`: si cambian allí, hay que cambiarlos aquí.
- Con 3 repeticiones se publican la media y el rango, sin pruebas estadísticas.
