# Progreso de la aplicación — 08-12-2026

Registro de los cambios hechos en `app/` en la rama `feat/app-base`, según el contrato de la app de
`CLAUDE.md` (actualizado el 8 dic 2026). Para cada fichero: por qué existe, qué decisiones toma y las
pruebas realizadas con su salida. Al final, lo que solo se puede probar ya en las VM.

Entorno local de las pruebas: Fedora, Python 3.15.2 en `.venv`, `Flask 3.1.3`, `gunicorn 27.0.1`.
El código se escribe para el **Python 3.12** de Ubuntu 24.04 (comprobado con `ast.parse(feature_version=(3,12))`).

## 1. `app/requirements.txt` (ya existía)

Fija las versiones exactas de Flask, Gunicorn y sus dependencias. Es la base de la **paridad estricta**
entre AWS y Azure: si una nube instala otra versión, el punto de saturación cambia y la comparación
deja de ser válida. El `.venv` local tiene instaladas justo esas versiones.

## 2. `app/app.py`

**Por qué:** es la aplicación sin estado que genera carga de CPU controlable. `/work?n=N` hace `N`
rondas de SHA-256 encadenadas (coste lineal y determinista, igual en las dos nubes) y devuelve
`{"host", "n", "ms"}`; `host` es `socket.gethostname()`, que permite ver el reparto del balanceador y
seguir la prueba de fallo. `ms` mide solo el cálculo, sin serialización.

**Decisiones:**
- `N_MAX` se lee **solo** del entorno y la app **no arranca** si falta o no es un entero positivo
  (`RuntimeError`). Así el valor no se duplica en el código y un despliegue mal configurado se detecta
  al instante.
- Validación estricta de `n`: solo dígitos ASCII (rechaza `+5`, ` 5`, `1e5`, `1.5`, `abc`), `n >= 1`,
  `n <= N_MAX`, y `n` duplicado (`?n=10&n=20`) también es 400.
- Los errores son **400 con JSON** `{"error": "<motivo>"}`, como pide el contrato.
- `/health` existe en Flask solo para pruebas locales; **en la VM lo sirve Nginx**.
- `app.json.sort_keys = False` (orden `host`, `n`, `ms`) y `ensure_ascii = False` (acentos legibles).

**Pruebas** (Gunicorn con 2 workers, `N_MAX=1000000`):

```bash
cd app
N_MAX=1000000 ../.venv/bin/gunicorn -b 127.0.0.1:8000 -w 2 app:app
```

| Petición | Salida |
| --- | --- |
| `GET /health` | `200 text/plain; charset=utf-8` → `ok` |
| `GET /work?n=10000` | `200 application/json` → `{"host":"fedora","n":10000,"ms":5.48}` |
| `GET /work` | `400` → `{"error":"falta el parámetro n"}` |
| `n=0`, `-5`, `1e5`, `1.5`, `abc`, `+5` | `400` → `{"error":"n debe ser un entero positivo"}` |
| `n=1000001` | `400` → `{"error":"n supera el máximo permitido (1000000)"}` |
| `n=10&n=20` | `400` → `{"error":"el parámetro n debe aparecer una sola vez"}` |
| `POST /work?n=10` | `405` (por defecto de Flask) |

Fallo de arranque sin configuración válida:

```bash
env -u N_MAX ../.venv/bin/gunicorn -b 127.0.0.1:8001 -w 1 app:app 2>&1 | grep -m1 RuntimeError
N_MAX=abc   ../.venv/bin/gunicorn -b 127.0.0.1:8001 -w 1 app:app 2>&1 | grep -m1 RuntimeError
N_MAX=0     ../.venv/bin/gunicorn -b 127.0.0.1:8001 -w 1 app:app 2>&1 | grep -m1 RuntimeError
```

```
RuntimeError: Falta la variable de entorno N_MAX (tope de iteraciones de /work).
RuntimeError: N_MAX debe ser un entero positivo; valor recibido: 'abc'
RuntimeError: N_MAX debe ser un entero positivo; valor recibido: '0'
```

## 3. `app/gunicorn.conf.py`

**Por qué:** fija cómo se sirve la app, que influye directamente en el punto de saturación medido.
Valores y criterios:

| Ajuste | Valor | Motivo |
| --- | --- | --- |
| `bind` | `127.0.0.1:8000` | Solo local; el puerto 80 lo sirve Nginx |
| `workers` / `worker_class` | `2` / `sync` | Uno por vCPU, igual en las dos nubes |
| `timeout` / `graceful_timeout` | `30 s` | Por debajo de Nginx y balanceadores (60 s) y muy por encima de `n=N_MAX` |
| `worker_tmp_dir` | `/dev/shm` | Latido en RAM: evita falsos «Worker timeout» si el disco va lento |
| `preload_app` | `False` | Cada worker lee `N_MAX` por su cuenta; no hay estado que compartir |
| `control_socket_disable` | `True` | No usamos `gunicornc`; no deja sockets en `/run` ni en `$HOME` |
| `access_log_format` | `pid=%(p)s tiempo=%(L)s` | Ver reparto real entre workers y tiempo de servicio |
| `wsgi_app` + `chdir` | `app:app` y directorio del propio fichero | La unidad systemd solo pasa `-c`; arranca desde cualquier ruta |

**Pruebas:**

```bash
N_MAX=1000000 .venv/bin/gunicorn -c app/gunicorn.conf.py   # desde la raíz del repo
```

- `pgrep -af acpd-bench` muestra maestro y **2 workers** con el nombre `acpd-bench`.
- `ss -ltn | grep 8000` → `LISTEN 127.0.0.1:8000` (no `0.0.0.0`).
- 4 peticiones seguidas dejan en el log `pid` alternando entre los dos workers:

```
127.0.0.1 - - [08/Dec/2026:13:57:57 +0100] "GET /work?n=5000 HTTP/1.1" 200 37 "-" "curl/8.21.0" pid=<25333> tiempo=0.004552
127.0.0.1 - - [08/Dec/2026:13:57:57 +0100] "GET /work?n=5000 HTTP/1.1" 200 37 "-" "curl/8.21.0" pid=<25334> tiempo=0.003908
127.0.0.1 - - [08/Dec/2026:13:57:57 +0100] "GET /work?n=5000 HTTP/1.1" 200 37 "-" "curl/8.21.0" pid=<25333> tiempo=0.003853
127.0.0.1 - - [08/Dec/2026:13:57:57 +0100] "GET /work?n=5000 HTTP/1.1" 200 37 "-" "curl/8.21.0" pid=<25334> tiempo=0.003605
```

- No aparece `Control socket listening at ...` (desactivado) y `SIGTERM` cierra ordenadamente
  (`Worker exiting` ×2, `Shutting down: Master`).

## 4. `app/acpd-bench.service`

**Por qué:** arranque automático al crear la VM y reinicio si el proceso muere. `N_MAX` vive aquí
(`Environment=N_MAX=1000000`), no en el código. Detalles:

- `Type=notify`: Gunicorn 27 envía `READY=1`; `systemctl start` no termina hasta que hay workers.
- `RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX`: **`AF_UNIX` es imprescindible**, porque
  `sd_notify` usa un socket Unix; sin él, `Type=notify` se quedaría esperando hasta el timeout.
- `KillMode=mixed` + `TimeoutStopSec=35`: el `SIGTERM` va al maestro, que para a los workers en orden.
- `Environment=PYTHONDONTWRITEBYTECODE=1` porque `/opt` es de solo lectura con `ProtectSystem=strict`.
- Endurecimiento: `NoNewPrivileges`, `PrivateDevices`, `ProtectSystem=strict`, `ProtectHome`,
  `ProtectKernel*`, `ProtectControlGroups`, `RestrictNamespaces`, `RestrictRealtime`, `LockPersonality`.

**Pruebas:**

```bash
systemd-analyze verify app/acpd-bench.service
```

```
acpd-bench.service: Command /opt/acpd-bench/venv/bin/gunicorn is not executable: ...
```

Único aviso, esperado en el portátil porque `/opt/acpd-bench` aún no existe.

Arranque real con systemd, sin instalar nada (unidad transitoria de usuario):

```bash
systemd-run --user --unit=acpd-bench-test --collect --property=Type=notify \
  --property=WorkingDirectory="$PWD" --setenv=N_MAX=1000000 \
  "$PWD/.venv/bin/gunicorn" -c "$PWD/app/gunicorn.conf.py"
systemctl --user show acpd-bench-test -p ActiveState -p SubState -p MainPID
curl -s 'http://127.0.0.1:8000/work?n=2000'
journalctl --user -u acpd-bench-test --no-pager -o cat | tail -6
systemctl --user stop acpd-bench-test
```

```
ActiveState=active
SubState=running
{"host":"fedora","n":2000,"ms":0.53}
```

Y la variante con todas las opciones de endurecimiento aplicables en local (`ProtectHome` aparte,
porque el código está en `/home`): `ActiveState=active`, `Result=success`, responde correctamente.

## 5. `app/nginx/acpd-bench.conf`

**Por qué:** es el único componente que expone el puerto **80/TCP**, al que apuntan el ALB y el
Application Gateway. Responde `/health` él mismo (no se bloquea si los 2 workers están con `/work`) y
proxya únicamente `/work` a Gunicorn en `127.0.0.1:8000`. Lo demás devuelve 404, para no exponer
rutas que no forman parte del experimento.

Detalles:
- `listen 80 default_server`: el balanceador llega por IP/DNS, sin `Host` útil, así que tiene que ser
  el servidor por defecto. **Hay que deshabilitar el sitio por defecto de Ubuntu**
  (`/etc/nginx/sites-enabled/default`), o Nginx no arranca por dos `default_server` en el puerto 80.
- `log_format acpd_bench` con `rt=` (tiempo total en Nginx) y `urt=` (tiempo del upstream): permite
  separar la latencia del proxy de la del cálculo en Gunicorn al analizar los resultados.
- Timeouts `connect 5 s`, `send 60 s`, `read 60 s`: por encima de Gunicorn (30 s) y alineados con los
  60 s previstos para los balanceadores.
- `proxy_set_header` de `Host`, `X-Real-IP`, `X-Forwarded-For` y `X-Forwarded-Proto` (trazabilidad).

**Cómo se probó:** Nginx no está instalado en el portátil, así que se usó la imagen oficial
`nginx:alpine` con Podman *rootless* y `--network=host`. Como usuario sin privilegios no se puede
escuchar en el 80, se prueba una copia de la configuración en el **8080**; el fichero real no se toca.

```bash
mkdir -p /tmp/opencode/nginx/logs
sed 's/listen 80 default_server;/listen 8080;/' app/nginx/acpd-bench.conf > /tmp/opencode/nginx/test.conf

# 1) sintaxis
podman run --rm -v /tmp/opencode/nginx/test.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  docker.io/library/nginx:alpine nginx -t

# 2) funcional (Gunicorn en 8000 y Nginx en 8080)
podman run -d --rm --name acpd-nginx --network=host \
  -v /tmp/opencode/nginx/test.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  -v /tmp/opencode/nginx/logs:/var/log/nginx:Z \
  docker.io/library/nginx:alpine
N_MAX=1000000 .venv/bin/gunicorn -c app/gunicorn.conf.py &
```

**Salidas:**

```
nginx: configuration file /etc/nginx/nginx.conf test is successful
```

| Petición a Nginx (`:8080`) | Salida |
| --- | --- |
| `GET /health` | `200 text/plain` → `ok` |
| `GET /work?n=10000` | `200 application/json` → `{"host":"fedora","n":10000,"ms":2.74}` |
| `GET /work` | `400` → `{"error":"falta el parámetro n"}` (proxyado) |
| `GET /work?n=abc` | `400` → `{"error":"n debe ser un entero positivo"}` (proxyado) |
| `GET /nada` | `404` de Nginx (no existe) |
| `POST /work?n=10` | `405` (de Flask, a través del proxy) |
| `GET /health` con **Gunicorn parado** | `200 ok` ← `/health` no depende de la app |
| `GET /work?n=1000` con **Gunicorn parado** | `502` y en el error log `connect() failed (111: Connection refused)` |

Access log (se ve `urt=-` cuando Nginx responde sin upstream):

```
127.0.0.1 - [08/Dec/2026:17:53:10 +0000] "GET /health HTTP/1.1" 200 2 rt=0.000 urt=-
127.0.0.1 - [08/Dec/2026:17:53:12 +0000] "GET /work?n=1000 HTTP/1.1" 200 37 rt=0.003 urt=0.003
127.0.0.1 - [08/Dec/2026:17:53:23 +0000] "GET /work?n=1000 HTTP/1.1" 502 158 rt=0.001 urt=0.000
```

**Incidencia de la prueba:** en el primer intento el `502` no aparecía porque había un Gunicorn
huérfano de una terminal de VS Code ocupando el 8000; el que lancé yo ni arrancó (`Connection in use`).
Se cerró el huérfano y se repitió en limpio. Lección para la guía: si `/work` responde cuando debería
fallar, comprobar con `ss -ltn | grep 8000` quién ocupa el puerto.

## 6. `app/cloud-init.yaml`

**Por qué:** es el único mecanismo de instalación, y debe ser **el mismo en AWS y Azure**. Si cada
nube se montara a mano (o con pasos distintos), las diferencias medidas dejarían de ser de la
plataforma. El script: crea el usuario `acpd-bench`, clona el repo en un **ref fijo**, crea el venv
con las versiones exactas de `requirements.txt`, instala Nginx y la unidad systemd, y la arranca.

**Decisiones:**
- Se clona en `/opt/acpd-bench`, de modo que el código queda en `/opt/acpd-bench/app`, justo la ruta
  que esperan `acpd-bench.service` y `gunicorn.conf.py`. El venv, en `/opt/acpd-bench/venv`.
- **Ref fijo en una sola variable** (`APP_REF`), nunca una rama: con autoescalado, las instancias que
  se crean a mitad de una prueba deben arrancar exactamente el mismo código que las demás.
- Ficheros propiedad de `root` y solo lectura para el servicio (`chown root:root`, `chmod a+rX`): la
  app no necesita escribir nada.
- `package_upgrade: false`, para no introducir versiones distintas según el día en que arranque cada
  VM; la paridad fina (versión de Nginx, Python y dependencias) se anota en el plan de pruebas.
- `timezone: Etc/UTC` en las dos nubes, para cruzar los logs con k6 y las métricas sin ambigüedad.
- `needrestart` en modo automático, para que el arranque no interactivo no se quede esperando.
- Idempotente: si ya existe el clon, hace `fetch` del tag (con `--force`) y `checkout`; el venv y la
  instalación se repiten sin duplicar nada.

**Pruebas realizadas** (sin ser root, así que sin `useradd`, `chown`, `install` en `/etc` ni
`systemctl`, que quedan para la VM):

1. YAML válido y con las claves esperadas:

```bash
python3 - <<'PY'
import yaml, pathlib
doc = yaml.safe_load(pathlib.Path('app/cloud-init.yaml').read_text())
assert doc['package_update'] is True and doc['package_upgrade'] is False
assert doc['timezone'] == 'Etc/UTC'
assert set(doc['packages']) == {'git', 'nginx', 'python3-venv', 'curl'}
print('YAML válido; claves:', sorted(doc))
PY
```

```
YAML válido; claves: ['final_message', 'package_update', 'package_upgrade', 'packages', 'runcmd', 'timezone', 'write_files']
```

2. El script embebido compila: `bash -n` → sin errores.

3. **Prueba funcional del clon y del venv**, con un repo local de prueba y un tag `app-v1` temporal;
   el script se ejecuta con `REPO_URL`/`DEST` apuntando a `/tmp`, omitiendo los pasos de root:

```
--- clone en el tag: app-v1
requirements.txt  app.py  gunicorn.conf.py  acpd-bench.service  app/
Flask        3.1.3
gunicorn     27.0.1
```

4. **Idempotencia**: segunda ejecución → `exit=0`, sigue en `app-v1`, sin errores de git.

5. **Tag movido** (simula rehacer un tag): tras `git tag -f app-v1`, la re-ejecución actualiza el
   clon al commit nuevo (`6c007cc` → `4804740`) y aparece el fichero añadido; sin `fatal` ni
   `rejected`.

6. **La copia instalada sirve tráfico**: arrancando el Gunicorn del venv creado por el script,
   `/work?n=1000` → `{"host":"fedora","n":1000,"ms":0.3}`.

## Pendiente en el repositorio antes de desplegar

- **Crear el tag** (`git tag -a app-v1 -m "app lista para la campaña"` y `git push origin app-v1`)
  cuando `app/` esté cerrado, y dejar escrito el SHA del tag. `APP_REF` ya apunta a `app-v1`, pero el
  tag **todavía no existe**, así que el cloud-init fallaría hoy en el paso del `git clone`.
- Si hay que cambiar la app después, **tag nuevo** (`app-v2`) y actualizar `APP_REF`; no mover el tag
  durante la campaña, porque las instancias de una misma prueba dejarían de ser comparables.

## Pendiente de probar en las VMs

Solo tiene sentido con la instalación real (`/opt/acpd-bench`, usuario `acpd-bench`, Nginx en `:80`):

1. **Instalación completa vía cloud-init**: `cloud-init status --long` y `journalctl -u cloud-init`
   sin errores; usuario `acpd-bench`, venv y clon en `/opt/acpd-bench`; `systemctl is-enabled
   acpd-bench`; Nginx con este `.conf`; y comprobar que todo sigue arriba tras reiniciar la VM.
2. **`ProtectHome=yes` y `ProtectSystem=strict` con usuario real**: opciones no aplicables en local.
3. **`N_MAX` real y calibración de `ms`**: medir `n = 1 000 000` en `t3.medium` y `B2als_v2` y
   comprobar que queda muy por debajo de los timeouts (Gunicorn 30 s, Nginx 60 s, balanceadores).
4. **`/health` bajo carga de CPU**: con `/work` saturando los 2 workers, `/health` por Nginx debe
   seguir dando `200 ok` (motivo de la decisión del 8 dic).
5. **Limitación conocida**: si Gunicorn cae y Nginx sigue vivo, el balanceador no lo detecta
   (`/work` daría 502, `/health` 200). Documentar; la prueba de fallo detiene la VM entera.
6. **Timeouts alineados entre nubes**: configurar en ALB y Application Gateway 60 s y verificarlo.
7. **Reinicio automático**: matar el proceso de Gunicorn y comprobar que systemd lo levanta en ~2 s.
8. **Rotación de logs**: el journal de systemd y los `access_log` de Nginx no crezcan sin control
   durante la campaña.
9. **Zona horaria/NTP**: los logs deben tener hora fiable para cruzar k6 con métricas de la nube.
10. **Nginx real en el puerto 80**: deshabilitar el sitio por defecto de Ubuntu, `nginx -t` y
    `systemctl reload nginx` en la VM; comprobar que `worker_processes auto` usa 2 (igual en las dos
    nubes) y que el balanceador llega sin `Host` (por eso `default_server`).
