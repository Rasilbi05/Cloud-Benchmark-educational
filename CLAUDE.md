# CLAUDE.md

Instrucciones para Claude Code en este repositorio. Léelas enteras antes de proponer o ejecutar nada.

## Qué es este proyecto

Trabajo final en grupo de la asignatura **ACPD** (Arquitecturas de Computadores Paralelas y Distribuidas, Grado en Ingeniería Informática, UCA, curso 2026-27).

**Título:** Estudio comparativo de rendimiento y gestión de carga bajo estrés en AWS y Azure.

Montamos **la misma arquitectura** web balanceada y con autoescalado en AWS y en Azure, la sometemos a pruebas de carga y de fallo **reproducibles** y comparamos las dos nubes con las mismas métricas. El valor del trabajo está en que la comparación sea justa: cualquier diferencia medida debe venir de la plataforma, no de cómo la hemos montado.

La fuente de verdad del plan es el documento de planificación (Claude Docs, versión del 5 nov 2026) y su resumen en `README.md`. Si algo de este fichero choca con ellos, avisa en vez de elegir por tu cuenta.

## Equipo y propiedad de cada parte

| Persona | Responsable de | Suplente de |
| --- | --- | --- |
| Hugo Iglesias Pavón (coordinador) | `infra/azure/`, pruebas y guía de Azure, informe de seguimiento | AWS |
| Jose Carlos Leal Iglesias | `infra/aws/`, pruebas y guía de AWS | `app/`, `load-tests/` |
| Raúl Silva Bienvenido | `app/`, `load-tests/`, `results/` (métricas, análisis y gráficas) | Azure |

Cualquiera de los tres puede estar usando este fichero. Si un cambio toca una carpeta que no es de la persona con la que trabajas, díselo para que lo coordine con su responsable.

## Arquitectura de referencia (idéntica en las dos nubes)

Decidida el 3 dic 2026 tras comprobar las cuotas y restricciones de las cuentas de estudiante (ver «Restricciones de las cuentas» más abajo y `docs/incidencias.md`).

| Elemento | AWS | Azure |
| --- | --- | --- |
| Región | `eu-north-1` (Estocolmo) | `belgiumcentral` (Bélgica Central) |
| Cuenta / suscripción | Cuenta de Jose Carlos | Grupo y balanceador: suscripción de Hugo · Generador: suscripción de Jose Carlos |
| SO | Ubuntu Server 24.04 LTS | Ubuntu Server 24.04 LTS |
| Servidores web | EC2 `t3.medium` (2 vCPU, 4 GiB, *burstable*) | `Standard_B2als_v2` (2 vCPU, 4 GiB, *burstable*) |
| Autoescalado | EC2 Auto Scaling, **mín. 2, máx. 3**, en **1 zona** | Virtual Machine Scale Sets, **mín. 2, máx. 3**, en **1 zona** (zona 1 de la suscripción de Hugo) |
| Balanceador L7 | Application Load Balancer | Application Gateway |
| Red | VPC + Security Groups | Virtual Network + NSG |
| Métricas | CloudWatch | Azure Monitor |
| Generador de carga | 1 EC2 `t3.medium` en la misma región, en una zona distinta a la del grupo | 1 `Standard_B2als_v2` en la misma región, en la suscripción de Jose Carlos (zona 2 de su suscripción) |
| Control de gasto | AWS Budgets | Cost Management + Budgets (en las dos suscripciones de Azure) |

Las dos familias son *burstable*: tenlo en cuenta al diseñar pruebas largas (créditos de CPU) y trátalo como limitación, no lo ocultes.

### Restricciones de las cuentas (no las rediseñes sin preguntar)

- **AWS:** la cuenta pertenece a una organización con una política (SCP) que **solo permite `eu-north-1`**; en el resto de regiones cualquier llamada a EC2 se deniega. Tampoco permite consultar Service Quotas. El límite de vCPU es 16 (sobra para esta arquitectura).
- **Azure (Azure for Students):** cada suscripción tiene **6 vCPU en total por región**, solo puede desplegar en 5 regiones permitidas por política (Bélgica Central, Alemania Centro-Oeste, Polonia Central, Norte de Italia y Este de Noruega) y **no admite aumentos de cuota**. La disponibilidad de tamaños y zonas cambia entre suscripciones. Con todo ello, la única opción viable fue `Standard_B2als_v2` en Bélgica Central, disponible en una sola zona.
- **Consecuencias que debes respetar:**
  - El grupo llega como máximo a 3 VMs (3 × 2 vCPU = 6, toda la cuota de Hugo). Por eso el generador de Azure va en otra suscripción, y por paridad el máximo también es 3 en AWS.
  - El grupo va en **una sola zona en las dos nubes**, por paridad, aunque AWS permitiría más.
  - **Prueba de fallo:** con el grupo en **2 instancias** y con `infra/<nube>/prueba-fallo.sh`, que apaga una VM de golpe y después la vuelve a encender. La VM caída **no se sustituye** en ninguna de las dos nubes (INC-10). En Azure, una VM parada sin desasignar sigue consumiendo cuota.
  - **Créditos de CPU:** como máximo 30 min seguidos de carga alta. Si los créditos de Azure llegan a 0 durante una prueba, se repite (INC-10).
  - Los números de zona de Azure son propios de cada suscripción: la «zona 1» de Hugo y la «zona 2» de Jose Carlos no tienen por qué ser centros de datos distintos. Dentro de la región la latencia es de pocos milisegundos; anótalo como detalle en la documentación.
  - Las regiones de las dos nubes no están próximas. No afecta a las medidas porque cada generador está en la región de su entorno, pero es una diferencia que se documenta.

**Paridad entre nubes:** cuando cambies un parámetro en una nube (tamaño, mín./máx., umbral de escalado, intervalo y ruta del health check, cooldown, imagen, puerto, timeouts…), comprueba y señala el equivalente en la otra. Si no existe un equivalente exacto, dilo y anótalo como diferencia para la documentación.

## Alcance: qué NO hacer

Fuera de alcance (no lo introduzcas, ni siquiera como "mejora"): **contenedores/Docker, Kubernetes, serverless (Lambda, Functions), bases de datos gestionadas, CDN, multirregión, seguridad avanzada y optimización de costes en profundidad.** La app se instala directamente en las VMs. El balanceador L4 (NLB / Azure Load Balancer) es solo una posible ampliación: no lo montes sin que te lo pidan.

## Estructura del repositorio

```
app/              Aplicación web sin estado: Nginx + Gunicorn + Flask
infra/aws/        Scripts de creación y destrucción en AWS (AWS CLI)
infra/azure/      Scripts de creación y destrucción en Azure (Azure CLI)
load-tests/       Escenarios k6: línea base, rampa, pico, fallo
results/raw/      Datos en bruto exportados (k6 JSON/CSV, métricas de la nube)
results/analysis/ Scripts de análisis y gráficas (pandas, matplotlib)
docs/             Documentación, guía de replicación, incidencias y entregas
```

Crea las carpetas a medida que hagan falta; no generes estructura vacía de relleno.

## Componentes

### Aplicación (`app/`)
- Sin estado: ninguna petición depende de otra ni de la instancia que la atienda.
- `GET /health`: respuesta rápida y barata para los health checks de los balanceadores.
- Endpoint de CPU con coste por petición **controlable por parámetro** (p. ej. número de iteraciones), para que la carga sea la misma en las dos nubes.
- Conviene que la respuesta incluya el identificador de la instancia que la atiende: sirve para ver el reparto y la prueba de fallo.
- Instalación en la VM mediante un script de arranque (`cloud-init`/user-data) común a ambas nubes.
- **Cómo se sirve importa más que el framework.** Nginx como proxy inverso delante de un servidor de aplicación con **varios procesos worker** (como mínimo uno por vCPU; las VMs tienen 2). Un solo proceso Python solo usa un núcleo por el GIL, y el endpoint de CPU saturaría ese worker.
- **`/health` nunca debe quedar bloqueado por el endpoint de CPU.** Si un worker ocupado hace que el balanceador marque la instancia como caída, se falsean las pruebas de pico y de fallo. Comprueba siempre que `/health` responde mientras hay carga de CPU.
- **Paridad estricta entre nubes:** mismas versiones de Python y de las dependencias (fijadas en `requirements.txt` con versión exacta), mismo servidor de aplicación y **mismo número de workers** en AWS y en Azure. El número de workers influye directamente en el punto de saturación que se mide: regístralo en el plan de pruebas.
- **Decisión del grupo: Flask + Gunicorn (workers síncronos), detrás de Nginx.** No uses FastAPI. Motivo: es lo más sencillo de montar, documentar y explicar, y su comportamiento con carga de CPU es fácil de interpretar al analizar la saturación.
  - Fija en `requirements.txt` las versiones exactas de Flask y Gunicorn.
  - Número de workers: empieza con 2 (uno por vCPU) y cámbialo solo de forma deliberada y **igual en las dos nubes**; se ajusta en las pruebas piloto y se registra en el plan de pruebas.
  - Cada worker síncrono atiende una petición cada vez, así que con carga de CPU todos pueden estar ocupados. Por eso **`/health` lo responde Nginx directamente, sin pasar por Gunicorn** (ver «Contrato de la app»). No subas el número de workers ni uses hilos (`gthread`) para resolverlo.

#### Contrato de la app 

| Elemento | Valor |
| --- | --- |
| Puerto público | **80/TCP**, servido por Nginx. Es el puerto al que apuntan el ALB (*target group*) y el Application Gateway (*backend pool*), y el único abierto hacia las VMs desde el balanceador. |
| Servidor de aplicación | Gunicorn en `127.0.0.1:8000` (solo local, Nginx hace de proxy inverso), workers síncronos, 2 para empezar. |
| Salud | `GET /health` → **200**, cuerpo `ok` (`text/plain`), **respondido por Nginx** (`location = /health { return 200 "ok"; }`), sin pasar por Gunicorn. Es la ruta del *health check* en las dos nubes. |
| CPU | `GET /work?n=<iteraciones>` → **200**. Coste proporcional a `n` (p. ej. `n` rondas de SHA-256 encadenadas). `n` es obligatorio y entero positivo; si falta, no es válido o supera `N_MAX`, responde **400** con JSON `{"error": "<motivo>"}`. |
| Tope | `N_MAX` como variable de configuración de la app (no repetida en el código), igual en las dos nubes. **Valor inicial: 1 000 000**; se ajusta midiendo `ms` en local y en las pruebas piloto. La petición más cara debe quedar por debajo de los *timeouts* de Gunicorn, Nginx y los balanceadores, que van alineados en las dos nubes. |
| Respuesta de `/work` | JSON `{"host": "<hostname>", "n": <n>, "ms": <tiempo de cálculo en ms>}`. `host` es `socket.gethostname()` y sirve para ver el reparto del balanceador y la prueba de fallo. |

**Decisiones sobre `/health` (8 dic 2026)**
- Se descartan más workers que vCPU (en el pico también se ocupan todos y `/health` vuelve a quedar en cola) y los workers con hilos (`gthread`, que cambian el significado de `/work` por el GIL).
- Con Nginx respondiendo `/health`, se mantienen 2 workers síncronos (uno por vCPU) y el `/health` de la app es idéntico al del stub.
- **Limitación a documentar:** si Gunicorn cae pero Nginx sigue vivo, el balanceador no lo detecta (saldrían 502). La prueba de fallo detiene la VM entera, así que no le afecta.

**Estructura de `app/`**
```
app/app.py                 Flask: /work (y /health solo para pruebas en local)
app/requirements.txt       Flask y Gunicorn con versión exacta
app/gunicorn.conf.py       bind, workers, timeout, logs
app/acpd-bench.service     Unidad systemd de Gunicorn (arranque y reinicio automáticos)
app/nginx/acpd-bench.conf  Proxy a Gunicorn y /health respondido por Nginx
app/cloud-init.yaml        user-data común a las dos nubes
app/README.md              Cómo levantarla en local y en una VM
```

**Despliegue de la app en la VM (decidido el 10 dic 2026)**

Cadena: repo de GitHub (tag `app-v1`) → `app/cloud-init.yaml` (user-data) → VM arranca → `/opt/acpd-bench` + venv + systemd + Nginx → balanceador → tráfico de k6.

- **Un solo `app/cloud-init.yaml` para las dos nubes**, idempotente. Crea el usuario `acpd-bench`, clona el repo en `/opt/acpd-bench`, crea `/opt/acpd-bench/venv` con las versiones exactas de `requirements.txt`, instala `acpd-bench.service` (Gunicorn, 2 workers síncronos, `127.0.0.1:8000`, `N_MAX` definido en la unidad, reinicio automático) y la configuración de Nginx.
- **Se clona un tag, nunca una rama:** `git clone --depth 1 --branch "$APP_REF"`, con `APP_REF=app-v1` como variable al principio del cloud-init. Con autoescalado, las VMs nuevas se crean durante la prueba; con una rama podrían traer un commit distinto al de las demás y mezclar dos versiones de la app en una misma medida. Se descarta el SHA porque `--branch` no lo acepta y es ilegible en la guía.
- **Reglas del tag:**
  - Se crea **una sola vez**, después de mergear la app en `main` y apuntando a ese commit de `main`.
  - **No se mueve nunca** (nada de `git tag -f`) y su SHA se anota en la documentación.
  - Cualquier cambio en la app exige un tag nuevo (`app-v2`…) y actualizar `APP_REF` en las dos nubes a la vez.
- **El repo debe ser público** (o el tag accesible sin credenciales). Nunca se mete un token de GitHub en el user-data.
- **Orden de arranque obligatorio.** Como `/health` lo responde Nginx, la VM pasa a sana en cuanto se activa su configuración, aunque Gunicorn no esté listo. Si se activa antes, el balanceador mandaría tráfico a una VM sin app y saldrían 502 justo durante el autoescalado. Por eso:
  1. Instalar código, venv y unidad systemd, y arrancar Gunicorn.
  2. Esperar en bucle, con un tiempo máximo, a que `curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:8000/work?n=1'` devuelva `200`.
  3. **Solo entonces** activar `acpd-bench.conf` en Nginx y recargarlo. Hasta ese momento `/health` da 404 (Nginx por defecto) y el balanceador no envía tráfico.
  4. Si Gunicorn no responde dentro del tiempo máximo, no activar Nginx: la VM queda no sana y se ve en el *health check*.
- **Limitaciones a documentar:**
  - Clonar de GitHub e instalar de PyPI en cada VM nueva suma segundos al tiempo de reacción del autoescalado. Es igual en las dos nubes, así que no rompe la paridad, pero se anota.
  - Si GitHub o PyPI fallan durante una prueba, la VM nueva no arranca. Si una repetición sale anómala, compruébalo antes de nada (`cloud-init status --long`).
- `requirements.txt` debe fijar también las dependencias indirectas (por ejemplo `packaging`, que usa Gunicorn). Compruébalo con `pip freeze` en un venv limpio.

**Stub para los scripts de infraestructura** (mientras la app no esté lista): el cloud-init instala solo Nginx con

```nginx
location = /health { default_type text/plain; return 200 "ok"; }
location /work    { default_type application/json; return 200 '{"host":"$hostname","n":0,"ms":0}'; }
```

Así el balanceador, el autoescalado y el reparto se pueden probar sin la app. Cuando `app/` esté lista, solo cambia el cloud-init; las rutas y el puerto son los mismos.

### Infraestructura (`infra/`)
- AWS CLI y Azure CLI en scripts Bash (`set -euo pipefail`). Terraform solo si el grupo lo decide más adelante.
- **Cada script de creación tiene su script de destrucción**, y el de destrucción se escribe y prueba a la vez que el de creación, no después.
- Todos los recursos con un prefijo/etiqueta común (p. ej. `acpd-bench`) para poder localizarlos y borrarlos todos. En Azure, el entorno va en un único grupo de recursos de la suscripción de Hugo y el generador en otro grupo de recursos de la suscripción de Jose Carlos: destruir es vaciar los dos grupos con los scripts de destrucción (despliegue en modo «Complete» con una plantilla vacía). Los grupos se conservan, vacíos y sin coste, para no perder los permisos RBAC dados sobre ellos (INC-06); el script comprueba al final que no queda ningún recurso.
- En `infra/azure/`, separa el script del entorno (balanceador, red y grupo autoescalado) del script del generador, porque se ejecutan en suscripciones distintas. La suscripción se elige con `az account set` o con una variable de entorno, nunca escribiendo su ID en el repo.
- Parámetros (región, tamaños, mín./máx., umbrales) en variables al principio del script o en un fichero de configuración, nunca repetidos por el código.
- Los scripts deben poder repetirse sin efectos raros y mostrar al final lo necesario para continuar (IP/DNS del balanceador, nombres de recursos).

### Pruebas de carga (`load-tests/`)
| Escenario | Qué hace | Qué mide |
| --- | --- | --- |
| Línea base | Carga baja y constante | Latencia y capacidad de una instancia sin escalar |
| Rampa | Aumento gradual hasta saturar | Punto de saturación y momento en que se añaden instancias |
| Pico | Subida brusca de usuarios | Tiempo de reacción del autoescalado y errores durante la subida |
| Fallo | Se detiene una instancia bajo carga | Detección por health check y tiempo de recuperación |

- El mismo script k6 para las dos nubes; solo cambian la URL de destino (variable de entorno) y la carga de rampa y pico.
- **Carga (decidido el 30 dic 2026, INC-15):** `N=200000` en las dos nubes. Línea base y fallo envían las mismas peticiones/s a las dos; rampa y pico, el mismo porcentaje de la capacidad de cada una. Valores en `load-tests/capacidad.env`; duraciones y porcentajes en `load-tests/README.md`. No cambiarlos durante la campaña.
- k6 se ejecuta **desde la VM generadora de la misma región**, nunca desde un portátil (se mediría la conexión doméstica).
- 3 repeticiones de cada escenario por nube.
- La prueba de fallo usa `stress-ng` y/o los comandos de la CLI para detener instancias.

### Resultados (`results/`)
Métricas a obtener por escenario y nube: peticiones por segundo, latencia mediana/p95/p99, tasa de errores, tiempo de reacción del autoescalado, tiempo de recuperación ante fallo y coste de la sesión.

Nombra los ficheros en bruto de forma que se sepa de dónde salen sin abrirlos, p. ej. `results/raw/<nube>/<escenario>/<AAAAMMDD-HHMM>_rep<N>.json`. Nunca sobrescribas datos en bruto ya obtenidos. El mismo script de análisis trata los datos de las dos nubes.

## Seguridad y coste (obligatorio)

Usamos créditos educativos limitados y los balanceadores se cobran por hora mientras existen.

1. **No ejecutes ningún comando que cree, modifique o borre recursos en la nube sin que la persona lo confirme explícitamente en ese momento.** Muestra antes el comando y qué recursos va a crear o borrar. Los comandos de solo lectura (`list`, `show`, `describe`) sí puedes ejecutarlos.
2. Antes del primer despliegue, comprueba que hay presupuesto y alerta de gasto configurados en esa cuenta. Si no, recuérdalo y no sigas hasta que esté.
3. Al terminar cualquier sesión de pruebas, propón ejecutar el script de destrucción y verifica después que no queda nada (listar por etiqueta o grupo de recursos).
4. **Nunca** escribas en el repo claves `.pem`, tokens, contraseñas, IDs de suscripción ni ficheros `.env`. Usa variables de entorno y deja un `.env.example` con nombres sin valores. Si ves un secreto en un fichero o en un diff, para y avisa.
5. Permisos mínimos: no propongas usar la cuenta raíz ni roles de administrador si basta con menos.
6. Revisa las políticas de pruebas de carga de AWS y Azure antes de lanzar la campaña.

## Git

- Ramas por funcionalidad (`feat/app-base`, `feat/infra-aws`, `feat/infra-azure`, `feat/k6-tests`, `docs/...`) y Pull Request a `main`. No hagas commits directos en `main` salvo que te lo pidan.
- Mensajes de commit en español, cortos e imperativos, como los existentes ("Completar README con…").
- Ojo con `.gitignore`: ignora `config.json`, `lib/`, `build/`, `dist/`, `env/` y cualquier nombre que contenga `secret` o `credentials`. No uses esos nombres para ficheros o carpetas que sí deban versionarse (p. ej. usa `config.example.json`, no `config.json`). Si `git status` no muestra un fichero que acabas de crear, comprueba si está ignorado.

## Documentación (esto también se evalúa)

El enunciado exige, además del código, una **guía paso a paso** que permita a cualquiera replicar el montaje desde cero (punto de partida, software/hardware necesario y pasos), una documentación teórica con **todas las fuentes referenciadas**, y un informe de seguimiento del coordinador (desde el 14 dic) con plazos, incidencias y problemas técnicos con sus soluciones.

Por eso:
- Cuando algo funcione, anota en `docs/` los pasos reales que lo han hecho funcionar (comandos exactos, versiones, capturas que convenga hacer). Así la guía se escribe sola.
- Cuando algo falle, registra en `docs/incidencias.md` el problema, lo que se intentó (incluidos los caminos que no funcionaron) y la solución. El enunciado pide documentar todos los intentos si algo no se consigue, y esto alimenta el informe de seguimiento.
- Si usas documentación oficial, un hilo de foro o cualquier otra fuente para resolver algo, apunta el enlace para las referencias.
- La documentación y los comentarios del código, en español.

## Calendario

| Fase | Fechas |
| --- | --- |
| Diseño del experimento (validar alcance con el profesor) | 16–22 nov |
| Despliegue en AWS y Azure en paralelo | 23 nov–6 dic |
| Pruebas piloto, ajuste de umbrales e informe de seguimiento | 7–13 dic |
| Campaña de pruebas (3 repeticiones por nube) | 14–20 dic |
| Análisis y redacción | 21 dic–3 ene |
| Entrega de documentación completa y PowerPoint | 8 ene, 23:59 |
| Exposición con demostración en directo | 11–12 ene |

Cada día de retraso en una entrega penaliza 0,25 puntos. La demo en directo necesita poder levantar el entorno de forma rápida y fiable: prioriza scripts robustos sobre funcionalidades extra.

## Pendiente de decidir (pregunta, no supongas)

- Umbrales de autoescalado (métrica, porcentaje, cooldown): se ajustan en las pruebas piloto.
- Duraciones y porcentajes de los escenarios k6: propuestos en `load-tests/README.md`, se confirman en la prueba piloto.
- Si se usa Terraform o se queda en scripts de CLI.

Cuando el grupo decida alguno de estos puntos, actualiza esta sección y el README.
