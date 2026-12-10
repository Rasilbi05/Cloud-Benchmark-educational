# Progreso de la aplicación — 10-12-2026

Alineación de `app/` con el contrato de despliegue aprobado en `main` el 10 dic 2026
(PR #4, `docs/despliegue-app`), después de que `main` avanzara con los PR #1–#4.

## Contexto: por qué cambia el `CLAUDE.md` que se ve

`feat/app-base` se creó sobre `01886a0`. Desde entonces `main` ha recibido cuatro merges
(infra Azure, docs, infra AWS y el contrato de despliegue). Al cambiar a la rama, el `CLAUDE.md` del
árbol de trabajo vuelve a la versión antigua («Pendiente de decidir») porque ese fichero aún no está
mergeado en la rama; **no es un cambio nuevo del equipo**. La versión vigente es la de `main`:

```bash
git show main:CLAUDE.md | sed -n '/Despliegue de la app en la VM/,/Stub para los scripts/p'
```

Hasta hacer `git merge origin/main` en la rama, conviene consultar el contrato con ese comando.

## Verificación contra el contrato del 10 dic

| Requisito | Estado |
| --- | --- |
| Un solo `cloud-init.yaml` para las dos nubes, idempotente | Cumple |
| Clonar un tag, nunca una rama; `APP_REF=app-v1` | Cumple |
| Tag creado una vez, tras mergear en `main`, sin moverlo, SHA anotado | Cumple: tag anotado `d29f72e` → commit `0b7f3f2` |
| Repo público, sin tokens en el user-data | Cumple (comprobado: API pública) |
| Orden de arranque: Gunicorn listo antes de activar Nginx | **No cumplía** → corregido hoy |
| Limitaciones (clone/PyPI) anotadas | Añadidas a `app/README.md` y a este documento |
| `requirements.txt` con dependencias indirectas | Comprobado con `pip freeze` en venv limpio: ya estaban todas |

## Cambio 1: orden de arranque en `app/cloud-init.yaml`

Antes el script instalaba Nginx y lo recargaba **antes** de instalar y arrancar la unidad systemd. Como
`/health` lo responde Nginx, la VM habría pasado a sana antes de que Gunicorn estuviera listo y el
balanceador habría mandado tráfico (502) durante el autoescalado.

Ahora el orden es el del contrato:

1. Código, venv, unidad systemd y `systemctl restart acpd-bench`.
2. Bucle de espera (máximo 60 s) hasta que
   `curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:8000/work?n=1'` devuelve `200`.
3. Solo entonces: `install` de `acpd-bench.conf`, borrar el sitio por defecto, `nginx -t` y
   `reload-or-restart`.
4. Si Gunicorn no responde: volcar `systemctl status` y el journal, y salir con error **sin tocar
   Nginx**. `/health` sigue en 404 (Nginx por defecto) y la VM queda no sana.

Mientras no se activa Nginx, el balanceador no manda tráfico, que es justo lo que se busca.

## Cambio 2: dependencias indirectas (`requirements.txt`)

Comprobación pedida por el contrato, en un venv limpio:

```bash
rm -rf /tmp/opencode/venv-limpio
python3 -m venv /tmp/opencode/venv-limpio
/tmp/opencode/venv-limpio/bin/pip install -q -r app/requirements.txt
/tmp/opencode/venv-limpio/bin/pip freeze
```

Resultado: `pip freeze` coincide **exactamente** con `requirements.txt` (8 paquetes: Flask, Gunicorn
y sus dependencias). `packaging` no se instala: Gunicorn solo lo importa en `gunicorn/workers/ggevent.py`,
para el worker `gevent`, que no se usa. No hay nada que añadir; queda anotado para que la próxima
revisión no lo vuelva a preguntar.

## Cambio 3: limitaciones documentadas

En `app/README.md`:

- Clonar de GitHub e instalar de PyPI suma segundos al arranque de cada VM nueva; es igual en las dos
  nubes, así que no rompe la paridad, pero se anota como parte del tiempo de reacción del autoescalado.
- Si GitHub o PyPI fallan durante una prueba, la VM nueva no queda lista. Ante una repetición anómala,
  comprobar primero `cloud-init status --long`.

## Pruebas realizadas

1. **YAML y sintaxis**: `yaml.safe_load` correcto (script de 67 líneas) y `bash -n` sin errores.
2. **Bucle de espera, caso bueno**: bloque extraído del `runcmd` ejecutado con Gunicorn levantado →
   `exit=0` en 0,024 s (acierta al primer intento).
3. **Bucle de espera, caso malo**: sin Gunicorn y limitado a 3 intentos → `exit=1` con
   `ERROR: Gunicorn no responde en 60 s; no se activa Nginx`; el script real no llega a tocar Nginx.
4. **Integración con `main`**: `git merge-tree HEAD origin/main` → `exit=0`, sin conflictos. La rama
   solo añade `app/` y `docs/`; `main` añade `infra/` y cambia `CLAUDE.md`.
5. **`pip freeze` en venv limpio**: idéntico a `requirements.txt` (ver arriba).

No se repitieron las pruebas de clon/venv del 8 dic porque el bloque no ha cambiado; su registro sigue
en [`progreso-app-08-12-2026.md`](progreso-app-08-12-2026.md).

## Tag `app-v1` creado y verificado (10-12-2026)

- PR #5 (`feat/app-base` → `main`) mergeado. Commit de merge en `main`: `0b7f3f2`.
- **Tag anotado `app-v1`**: objeto de tag `d29f72e86e9d2d5dccaf0457d835c93c1ca2b37a`, que apunta al
  commit `0b7f3f277b3dfd27efb9dcee44e87c82cc39b603` (el merge en `main`), creado por Raúl el 10 dic.
- Es el commit que clonará cloud-init (`APP_REF=app-v1`). El tag está publicado en GitHub
  (`git ls-remote --tags origin` lo muestra). **No se mueve**: cualquier cambio en la app exige
  `app-v2` y actualizar `APP_REF`.

### Verificación del artefacto exacto

Clonado desde GitHub como lo hará la VM, sin tocar el árbol local:

```bash
git clone --depth 1 --branch app-v1 \
  https://github.com/Rasilbi05/Cloud-Benchmark-educational.git /tmp/opencode/clone-tag
```

| Comprobación | Resultado |
| --- | --- |
| `git rev-parse HEAD` del clon | `0b7f3f2…` (coincide con el commit del tag) |
| Contenido de `app/` | `app.py`, `gunicorn.conf.py`, `acpd-bench.service`, `nginx/`, `cloud-init.yaml`, `README.md`, `requirements.txt` |
| `docs/progreso-app-10-12-2026.md` | Presente |
| `pip freeze` en el venv del clon | Idéntico a `requirements.txt` (8 paquetes) |
| Stack completo desde el clon (Gunicorn + Nginx en `:8080`) | `/health` 200 `ok`; `/work?n=2000` 200 JSON; `/work?n=abc` 400 |
| Access log | `rt`/`urt` correctos (`urt=-` solo en `/health`) |

El tag contiene además el ajuste del orden de arranque (`f72653d`) y el `CLAUDE.md` del 10 dic, así que
una VM nueva cumple el contrato tal cual.

## Pendientes

- **Registrar este SHA**: commit/PR de documentación; no afecta al tag.
- **Borrar la rama `feat/app-base`** (local y remota) cuando ya no haga falta; el código queda en el tag.
- **Pruebas en VM**: la lista de [`progreso-app-08-12-2026.md`](progreso-app-08-12-2026.md) más la
  comprobación de que una VM nueva no pasa a sana hasta que Gunicorn responde (`/health` 404 antes,
  200 después) y que, si Gunicorn no arranca, Nginx no se activa.
- **Coordinación con infraestructura**: sustituir los *stubs* de `infra/aws` e `infra/azure` por
  `app/cloud-init.yaml` (Hugo y Jose Carlos).
