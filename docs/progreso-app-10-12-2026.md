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
| Tag creado una vez, tras mergear en `main`, sin moverlo, SHA anotado | Pendiente de crear el tag; reglas ya documentadas |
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

## Estado de la rama y siguientes pasos

- `feat/app-base` = `b896320` (4 commits), subida a `origin`, **sin mergear** en `main`.
- `main` = `b572fa8`; **no existe ningún tag** todavía.
- Pasos pendientes (los hace Raúl):
  1. `git add app/cloud-init.yaml app/README.md docs/progreso-app-10-12-2026.md` y commit.
  2. `git merge origin/main` (trae el contrato del 10 dic) y `git push origin feat/app-base`.
  3. Pull Request `feat/app-base` → `main`.
  4. Tras el merge, desde `main`: `git tag -a app-v1 -m "..."`, `git push origin app-v1` y anotar
     `git rev-parse app-v1` en la documentación.
- Pruebas que solo tienen sentido en la VM: ver la lista de
  [`progreso-app-08-12-2026.md`](progreso-app-08-12-2026.md), más la comprobación de que una VM nueva
  no pasa a sana hasta que Gunicorn responde (`/health` 404 antes, `200` después) y que, si se rompe
  Gunicorn, Nginx no se activa.
- Coordinación: cuando la app se mergee, los scripts de `infra/aws` y `infra/azure` que hoy usan el
  *stub* deben pasar a `app/cloud-init.yaml` (Hugo y Jose Carlos).
