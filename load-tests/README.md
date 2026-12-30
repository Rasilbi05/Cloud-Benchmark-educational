# Pruebas de carga con k6

Un solo script (`pruebas.js`) para las dos nubes: solo cambia `URL`. `ejecutar.sh` lo lanza y guarda los datos con el nombre acordado. Se ejecuta **siempre desde la VM generadora de esa nube**, nunca desde un portátil.

> Calibrado en las dos nubes el 30 dic 2026. Ese mismo día se hizo el primer ensayo en Azure, con los cuatro escenarios. Falta el de AWS.

## Escenarios

Las tasas son un porcentaje de la capacidad: las peticiones por segundo que saturan 2 VMs.

| Escenario | AWS | Azure | Referencia |
| --- | --- | --- | --- |
| `linea-base` | 2,7/s | 2,7/s | La capacidad menor: misma carga |
| `fallo` | 4,0/s | 4,0/s | La capacidad menor: misma carga |
| `rampa` | De 1,3 a 20,1/s | De 2,6 a 39,2/s | La de cada nube: misma saturación |
| `pico` | De 2,7 a 17,4/s | De 5,2 a 33,9/s | La de cada nube: misma saturación |

`ejecutar.sh` elige la referencia y la guarda en `.meta.txt`.

| Escenario | Carga | Duración | Qué se mide |
| --- | --- | --- | --- |
| `calibracion` | 8 usuarios sin pausa | 4 min | Peticiones/s que saturan 2 VMs |
| `linea-base` | 20 % constante | 5 min | Latencia sin saturación ni escalado |
| `rampa` | Del 10 al 150 % en 15 min y 10 min al 150 % | 25 min | Punto de saturación y momento en que entra la tercera VM |
| `pico` | 2 min al 20 %, salto al 130 % en 10 s, 15 min, y 3 min al 20 % | unos 20 min | Reacción del autoescalado y errores en la subida |
| `fallo` | 30 % constante; se apaga una VM en el minuto 3 y se enciende en el 6 | 12 min | Detección de la caída y recuperación |

Por qué estos valores:
- **Dos referencias.** Con el mismo `N`, Azure aguanta casi el doble que AWS (26,1 frente a 13,4 peticiones/s). Con la misma carga en todo, o Azure no llega a escalar o AWS sigue saturado incluso con 3 VMs. Por eso `rampa` y `pico` van según la capacidad de cada nube.
- **Qué se puede comparar.** En `linea-base` y `fallo`, latencias y errores directamente. En `rampa` y `pico`, los tiempos de reacción y la evolución; sus peticiones/s y latencias se publican siempre junto a la carga enviada. La diferencia de potencia se ve en la calibración.
- **Tasa fija, no usuarios fijos.** Con usuarios fijos, una nube más lenta recibiría menos peticiones y parecería que aguanta mejor.
- **Pico al 130 %:** satura 2 VMs, pero 3 lo aguantan (su capacidad es del 150 %). Así se ve la recuperación cuando entra la tercera.
- **Fallo al 30 %:** la VM que queda sola se pone al 60 % de CPU, por debajo del 70 % que dispara el autoescalado.
- **Más de 10 min de carga alta:** la regla usa la media de CPU de 5 min y en Azure la tercera VM tardó unos 6 min en entrar.
- **Rampa hasta el 150 %:** es justo la capacidad de 3 VMs. Al entrar la tercera, la cola deja de crecer pero no se vacía, y el p95 sigue en unos 15 s hasta el final (medido en Azure). Se mantiene de momento: la rampa busca el punto de saturación y la recuperación se mide en `pico`. Si se cambia, hay que repetir las rampas ya hechas.
- **Menos de 30 min seguidos de carga alta**, por los créditos de CPU (INC-10).

## 1. Calibrar (una vez, en las dos nubes)

Hecho el 30 dic 2026 con una ejecución por nube:

| | AWS | Azure |
| --- | --- | --- |
| Peticiones/s con 2 VMs saturadas | 13,4 | 26,1 |
| Tiempo de una petición sin carga | unos 140 ms | unos 83 ms |

Si hay que repetirlo: comprobar que las dos VMs responden y que su CPU llega cerca del 100 %, apuntar las cifras en `capacidad.env` y no cambiarlas durante la campaña. `N` es siempre el mismo en las dos nubes.

```bash
export URL=http://<DNS del ALB o IP del Application Gateway>
./ejecutar.sh aws calibracion 1
```

## 2. Lanzar una repetición

En el generador, dentro de `tmux` para que la prueba siga si se corta el SSH:

```bash
git clone https://github.com/Rasilbi05/Cloud-Benchmark-educational.git
cd Cloud-Benchmark-educational/load-tests
tmux
./ejecutar.sh aws linea-base 1
./ejecutar.sh aws fallo 1
./ejecutar.sh aws rampa 1
./ejecutar.sh aws pico 1
```

Usar siempre este orden en las dos nubes: `linea-base` y `fallo` no hacen entrar la tercera VM, así que solo hay que esperar a que se retire una vez, entre `rampa` y `pico`.

Antes de **cada** escenario, comprobar:
- [ ] El grupo tiene exactamente 2 VMs sanas. Después de `rampa` y `pico` hay que esperar a que se retire la tercera (unos 10 min en el primer ensayo de Azure).
- [ ] Los créditos de CPU de las VMs de Azure (*CPU Credits Remaining*) son 40 o más. Si llegan a 0 durante la prueba, esa repetición se descarta (INC-10).

En `fallo`, desde el portátil: `infra/<nube>/prueba-fallo.sh parar` en el minuto 3 y `arrancar <id>` en el minuto 6. Guardar las horas que muestra el script en un `.notas.txt` junto a los datos ([formato](../results/analysis/README.md#qué-hay-que-apuntar-a-mano)).

## 3. Recoger los datos

Cada ejecución deja estos ficheros en `results/raw/<nube>/<escenario>/<AAAAMMDD-HHMM>_rep<N>`:

| Fichero | Contenido |
| --- | --- |
| `.csv.gz` | Todas las peticiones, con hora en milisegundos (UTC) |
| `.json` | Resumen: peticiones/s, mediana, p95, p99 y errores |
| `.meta.txt` | Inicio, fin, `N`, `CAPACIDAD`, versión de k6 y commit (sale `desconocido` si no se ha clonado el repo) |
| `.notas.txt` | Se escribe a mano. En `fallo`, las horas de apagado y arranque; en cualquier escenario, `descartada=<motivo>` si la repetición no vale |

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
| CPU y número de VMs | CloudWatch y Azure Monitor, entre `inicio` y `fin`. En Azure, con `infra/azure/exportar-metricas.sh` **antes de destruir** |
| Coste | Cost Explorer y Cost Management, un día después |

## Probar cambios en el script

`MINUTO` acorta cada «minuto». Los datos van a `/tmp/ensayo-k6`, nunca a `results/`:

```bash
URL=http://127.0.0.1:8000 MINUTO=2 ./ejecutar.sh aws pico 1
```

## Referencias

- [Modelos abierto y cerrado en k6](https://grafana.com/docs/k6/latest/using-k6/scenarios/concepts/open-vs-closed/)
- [Salida CSV de k6](https://grafana.com/docs/k6/latest/results-output/real-time/csv/)
