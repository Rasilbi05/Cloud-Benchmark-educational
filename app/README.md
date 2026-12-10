# Aplicación de pruebas ACPD

Aplicación web sin estado que se despliega **igual** en AWS y en Azure (Ubuntu 24.04) para medir
rendimiento y autoescalado con carga de CPU controlable. Rama: `feat/app-base`.

Componentes: **Nginx** en el puerto 80 (público) → **Gunicorn** con 2 workers síncronos en
`127.0.0.1:8000` → **Flask**.

```
balanceador (ALB / Application Gateway) → :80 Nginx ── /health → respuesta fija "ok"
                                                     └─ /work   → 127.0.0.1:8000 (Gunicorn, 2 workers)
```

## Contrato

| Ruta | Respuesta |
| --- | --- |
| `GET /health` | `200`, `text/plain`, cuerpo `ok`. **Lo responde Nginx**, sin pasar por Flask |
| `GET /work?n=<iteraciones>` | `200` JSON `{"host": "<hostname>", "n": N, "ms": <ms>}`; `host` es `socket.gethostname()` |
| `/work` con `n` ausente, no entero positivo, duplicado o `> N_MAX` | `400` JSON `{"error": "<motivo>"}` |
| Cualquier otra ruta | `404` (Nginx) |

`/work` hace `n` rondas de SHA-256 encadenadas: coste lineal y determinista, para que la misma
petición cueste lo mismo en las dos nubes. `ms` mide solo el cálculo, sin incluir la serialización.

`N_MAX` es el tope de iteraciones y **solo existe como variable de entorno** (`Environment=N_MAX=…`
en la unidad systemd). Si falta o no es un entero positivo, la app no arranca a propósito, para que
un despliegue mal configurado se detecte de inmediato. Valor inicial: **1 000 000** (se calibra en
las pruebas piloto).

## Ficheros

```
app/
├── app.py                  Flask: /work y /health (este último solo para pruebas locales)
├── requirements.txt        Flask y Gunicorn con versión exacta
├── gunicorn.conf.py        bind, 2 workers, timeout 30 s, logs con pid y tiempo
├── acpd-bench.service      Unidad systemd (arranque automático y reinicio)
├── nginx/acpd-bench.conf   Proxy a Gunicorn y /health respondido por Nginx
├── cloud-init.yaml         user-data común a AWS y Azure
└── README.md               Este documento
```

El detalle de cada decisión y de las pruebas realizadas está en
[`docs/progreso-app-08-12-2026.md`](../docs/progreso-app-08-12-2026.md).

## Levantarla en local

Requiere Python 3.12+ (en las VM, el 3.12 de Ubuntu 24.04).

```bash
# desde la raíz del repositorio
python3 -m venv .venv
.venv/bin/pip install -r app/requirements.txt

# N_MAX es obligatorio; el valor debe coincidir con el de la unidad systemd
N_MAX=1000000 .venv/bin/gunicorn -c app/gunicorn.conf.py
```

Comprobar desde otra terminal:

```bash
curl -s -w '\n' http://127.0.0.1:8000/health                 # ok
curl -s -w '\n' 'http://127.0.0.1:8000/work?n=10000'        # {"host":...,"n":10000,"ms":...}
curl -s -w '\n' 'http://127.0.0.1:8000/work?n=abc'          # {"error":"n debe ser un entero positivo"}
```

En local, `/health` lo atiende Flask (en la VM lo atiende Nginx). El log de Gunicorn muestra una
línea por petición con `pid=<worker>` y `tiempo=<s>`; con dos peticiones simultáneas se ve el reparto
entre los dos workers.

## Cómo se instala en una VM

La instalación la hace `cloud-init.yaml`, **el mismo fichero en AWS y en Azure**. Deja:

| Ruta | Contenido |
| --- | --- |
| `/opt/acpd-bench/app` | Clon del repositorio en el ref fijo |
| `/opt/acpd-bench/venv` | Entorno virtual con `requirements.txt` |
| `/etc/systemd/system/acpd-bench.service` | Servicio de Gunicorn (usuario `acpd-bench`) |
| `/etc/nginx/conf.d/acpd-bench.conf` | Nginx en el puerto 80 |

Comprobaciones al terminar el arranque:

```bash
cloud-init status --long
journalctl -u cloud-init -e
systemctl status acpd-bench
curl -s http://127.0.0.1/health
curl -s 'http://127.0.0.1/work?n=1000'
ss -ltn | grep -E ':80|:8000'      # 80 en 0.0.0.0, 8000 solo en 127.0.0.1
```

**El orden de arranque importa.** El cloud-init instala y arranca primero Gunicorn, espera (máximo
60 s) a que `http://127.0.0.1:8000/work?n=1` devuelva `200` y **solo entonces** activa Nginx. Hasta ese
momento `/health` da 404 con el Nginx por defecto, así que el balanceador no manda tráfico a la VM. Si
Gunicorn no responde, el script no activa Nginx y la VM queda no sana (visible en el health check).

## Decisiones principales

- **`/health` lo sirve Nginx** (`location = /health`) y no Gunicorn. Con 2 workers síncronos, bajo
  carga de CPU todos pueden estar ocupados y el health check quedaría en cola; el balanceador marcaría
  la instancia como caída y falsearía las pruebas de pico y de fallo.
  *Limitación asumida:* si Gunicorn cae pero Nginx sigue vivo, el balanceador no lo detecta (`/work`
  daría 502 y `/health` 200). La prueba de fallo detiene la VM entera, así que no le afecta.
- **2 workers síncronos**, uno por vCPU, iguales en las dos nubes. No se usan más workers ni hilos
  (`gthread`): cambiaría el significado de `/work` por el GIL y el punto de saturación medido.
- **Timeouts alineados**: Gunicorn 30 s, Nginx 60 s y 60 s en los dos balanceadores; la petición más
  cara (`n = N_MAX`) queda muy por debajo.
- **Misma zona horaria** (`Etc/UTC`) en las dos nubes, para cruzar logs y métricas.
- **Dependencias fijadas también las indirectas**: en un venv limpio, `pip freeze` coincide exactamente
  con `requirements.txt` (8 paquetes). Gunicorn no necesita `packaging` con los workers síncronos (solo
  lo importa para `gevent`).
- **Limitaciones asumidas**: clonar de GitHub e instalar de PyPI añade segundos al arranque de cada VM
  nueva (igual en las dos nubes, no rompe la paridad); si GitHub o PyPI fallan durante una prueba, la VM
  no queda lista. Ante una repetición anómala, mirar primero `cloud-init status --long`.

### Ref fijo: tag `app-v1`, no una rama ni un SHA

El cloud-init clona **un tag**, no una rama:

```bash
git clone --depth 1 --branch app-v1 <repo> /opt/acpd-bench
```

**Por qué no una rama:** con autoescalado, las instancias nuevas arrancan *durante* la prueba. Si se
clonara `main`, una VM creada a mitad de campaña podría traer un commit posterior y la prueba mezclaría
dos versiones de la app, invalidando la comparación y la repetibilidad. El código debe ser el mismo en
todas las instancias de todas las repeticiones.

**Por qué un tag y no un SHA congelado:** los dos son inmutables en la práctica, pero el tag es
legible (`app-v1`) y permite `clone --depth 1 --branch` en un solo paso, algo que pesa en una guía y en
una demo en directo. Un SHA de 40 caracteres es más difícil de explicar y de copiar sin errores, y
obliga a clonar y hacer `checkout` aparte, porque `--branch` no acepta un SHA. Como un tag sí puede
moverse con `git tag -f`, se compensa con estas reglas:

1. El tag se crea **una sola vez**, cuando `app/` está cerrado, con `git tag -a app-v1 -m "..."`, y se
   anota su SHA (`git rev-parse app-v1`) en la documentación y en el plan de pruebas.
2. **No se mueve ni se borra durante la campaña.** Si hay que cambiar la app, se crea `app-v2` y se
   actualiza `APP_REF` en `cloud-init.yaml` (un solo sitio), dejando anotado el motivo.
3. `cloud-init` actualiza un clon existente con `fetch --force` del tag y `checkout`, así que relanzarlo
   es idempotente.

## Problemas típicos

| Síntoma | Causa y solución |
| --- | --- |
| Gunicorn no arranca: `Connection in use ('127.0.0.1', 8000)` | Otro Gunicorn ocupa el puerto. `ss -ltnp \| grep 8000` y ciérralo |
| `RuntimeError: Falta la variable de entorno N_MAX` | Arrancar con `N_MAX=…` (o revisar la unidad systemd) |
| `/health` da 200 pero `/work` da 502 | Gunicorn caído o no escuchando; `systemctl status acpd-bench` y `journalctl -u acpd-bench` |
| `nginx: [emerg] a duplicate default server` | Queda habilitado `/etc/nginx/sites-enabled/default`; bórralo |
| `/work` responde cuando no debería | Comprueba quién escucha en el 8000 y el `APP_REF` clonado (`git -C /opt/acpd-bench describe --tags`) |

## Pendiente

Instalación real y pruebas en las VM (ver la lista completa en
[`docs/progreso-app-08-12-2026.md`](../docs/progreso-app-08-12-2026.md)): crear el tag `app-v1`,
comprobar `ProtectHome`/`ProtectSystem`, calibrar `N_MAX`, verificar `/health` bajo carga, timeouts de
los balanceadores y reinicio automático del servicio.
