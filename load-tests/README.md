# Pruebas de carga con k6

Un solo script (`pruebas.js`) para las dos nubes: solo cambia `URL`. `ejecutar.sh` lo lanza y guarda los datos con el nombre acordado. Se ejecuta **siempre desde la VM generadora de esa nube**, nunca desde un portátil.

> Propuesta del 30 dic 2026, pendiente de revisar por Raúl. Los tiempos y porcentajes se confirman en la prueba piloto. El script está probado en local; falta probarlo en las nubes.

## Escenarios

Las tasas son un porcentaje de `CAPACIDAD`: las peticiones por segundo que saturan 2 VMs.

| Escenario | Carga | Duración | Qué se mide |
| --- | --- | --- | --- |
| `calibracion` | 8 usuarios sin pausa | 4 min | `CAPACIDAD` (no cuenta como resultado) |
| `linea-base` | 20 % constante | 5 min | Latencia sin saturación ni escalado |
| `rampa` | Del 10 al 150 % en 15 min y 10 min al 150 % | 25 min | Punto de saturación y momento en que entra la tercera VM |
| `pico` | 2 min al 20 %, salto al 130 % en 10 s, 15 min, y 3 min al 20 % | unos 20 min | Reacción del autoescalado y errores en la subida |
| `fallo` | 30 % constante; se apaga una VM en el minuto 3 y se enciende en el 6 | 12 min | Detección de la caída y recuperación |

Por qué estos valores:
- **Tasa fija, no usuarios fijos.** Con usuarios fijos, una nube más lenta recibiría menos peticiones y parecería que aguanta mejor.
- **Pico al 130 %:** satura 2 VMs, pero 3 lo aguantan (su capacidad es del 150 %). Así se ve la recuperación cuando entra la tercera.
- **Fallo al 30 %:** la VM que queda sola se pone al 60 % de CPU, por debajo del 70 % que dispara el autoescalado.
- **Más de 10 min de carga alta:** la regla usa la media de CPU de 5 min y en Azure la tercera VM tardó unos 6 min en entrar.
- **Menos de 30 min seguidos de carga alta**, por los créditos de CPU (INC-10).

## 1. Calibrar (una vez, en las dos nubes)

1. Con el entorno recién desplegado, comprobar cuánto tarda una petición: `curl "$URL/work?n=200000"`. El campo `ms` debe rondar los 100 ms. Elegir **un único `N`** para las dos nubes.
2. Lanzar `calibracion` en cada nube y apuntar las peticiones por segundo.
3. `CAPACIDAD` es **la menor de las dos**, y se usa la misma en AWS y en Azure. Si cada nube usara la suya, recibirían cargas distintas y no se podrían comparar.
4. Apuntar `N` y `CAPACIDAD` en este fichero y no cambiarlos durante la campaña.

```bash
export URL=http://<DNS del ALB o IP del Application Gateway>
export N=200000
./ejecutar.sh aws calibracion 1
export CAPACIDAD=<la menor de las dos>
```

## 2. Lanzar una repetición

En el generador, dentro de `tmux` para que la prueba siga si se corta el SSH:

```bash
git clone https://github.com/Rasilbi05/Cloud-Benchmark-educational.git
cd Cloud-Benchmark-educational/load-tests
tmux
./ejecutar.sh aws linea-base 1
./ejecutar.sh aws rampa 1
./ejecutar.sh aws pico 1
./ejecutar.sh aws fallo 1
```

Antes de **cada** escenario, comprobar:
- [ ] El grupo tiene exactamente 2 VMs sanas. Después de `rampa` y `pico` hay que esperar a que se retire la tercera (15 min o más).
- [ ] Los créditos de CPU de las VMs de Azure (*CPU Credits Remaining*) son 40 o más. Si llegan a 0 durante la prueba, esa repetición se descarta (INC-10).

En `fallo`, desde el portátil: `infra/<nube>/prueba-fallo.sh parar` en el minuto 3 y `arrancar <id>` en el minuto 6. Guardar las horas que muestra el script.

## 3. Recoger los datos

Cada ejecución deja tres ficheros en `results/raw/<nube>/<escenario>/<AAAAMMDD-HHMM>_rep<N>`:

| Fichero | Contenido |
| --- | --- |
| `.csv.gz` | Todas las peticiones, con hora en milisegundos (UTC) |
| `.json` | Resumen: peticiones/s, mediana, p95, p99 y errores |
| `.meta.txt` | Inicio, fin, `N`, `CAPACIDAD`, versión de k6 y commit |

Copiarlos al repo **antes de destruir el entorno**, desde el portátil y en la raíz del repo:

```bash
scp -r -i <clave> <usuario>@<IP del generador>:Cloud-Benchmark-educational/results/raw results/
```

De dónde sale cada métrica:

| Métrica | Origen |
| --- | --- |
| Peticiones/s, latencias y errores | `.json` (`http_reqs`, `http_req_duration`, `http_req_failed`) |
| Peticiones no enviadas | `.json` (`dropped_iterations`). El generador llegó a sus 200 peticiones simultáneas: el servidor no daba abasto. Se publican junto a los errores |
| Reacción del autoescalado | `.csv.gz`: desde que empieza la subida hasta la primera fila `peticiones_por_host` con un tercer `host` |
| Detección del fallo | `.csv.gz`: desde la hora del apagado hasta el último error |
| Recuperación | `.csv.gz`: desde la hora del arranque hasta que el `host` caído vuelve a responder |
| CPU y número de VMs | CloudWatch y Azure Monitor, entre `inicio` y `fin` |
| Coste | Cost Explorer y Cost Management, un día después |

## Probar cambios en el script

`MINUTO` acorta cada «minuto». Los datos van a `/tmp/ensayo-k6`, nunca a `results/`:

```bash
URL=http://127.0.0.1:8000 N=20000 CAPACIDAD=100 MINUTO=2 ./ejecutar.sh aws pico 1
```

## Referencias

- [Modelos abierto y cerrado en k6](https://grafana.com/docs/k6/latest/using-k6/scenarios/concepts/open-vs-closed/)
- [Salida CSV de k6](https://grafana.com/docs/k6/latest/results-output/real-time/csv/)
