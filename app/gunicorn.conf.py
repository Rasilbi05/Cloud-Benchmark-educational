"""Configuración de Gunicorn para la aplicación de pruebas de ACPD.

Se usa igual en local y en las VM: `gunicorn -c gunicorn.conf.py`.

Criterios de los valores:
  - 2 workers síncronos (uno por vCPU), igual en AWS y en Azure.
  - Solo escucha en 127.0.0.1:8000; el puerto público 80 lo sirve Nginx.
  - timeout 30 s, por debajo de Nginx (60 s) y de los balanceadores (60 s),
    y muy por encima de la petición más cara (n = N_MAX).
  - Los logs van a stdout/stderr; systemd los recoge en el journal.
"""

import os

# Permite arrancar desde cualquier directorio: la app está en este mismo dir.
chdir = os.path.dirname(os.path.abspath(__file__))

wsgi_app = "app:app"

bind = "127.0.0.1:8000"
workers = 2
worker_class = "sync"

# Nombre visible en `ps` y en el journal.
proc_name = "acpd-bench"

# Tiempo máximo de una petición y margen para cerrar al parar el servicio.
timeout = 30
graceful_timeout = 30

# El fichero de latido de los workers, en memoria, evita falsos «Worker timeout»
# si el disco de la VM está lento (Ubuntu lo deja en /tmp, que es disco).
worker_tmp_dir = "/dev/shm"

# Cada worker arranca por separado y lee N_MAX del entorno; no hay estado que
# compartir y así el arranque es el mismo con o sin --preload.
preload_app = False

# No usamos `gunicornc`: sin socket de control no queda nada en /run ni en $HOME.
control_socket_disable = True

# Una sola línea por petición, con su tiempo de servicio en segundos (L) y el
# PID del worker, útil para comprobar el reparto y depurar las pruebas.
accesslog = "-"
errorlog = "-"
loglevel = "info"
access_log_format = (
    '%(h)s %(l)s %(u)s %(t)s "%(r)s" %(s)s %(b)s "%(f)s" "%(a)s" '
    "pid=%(p)s tiempo=%(L)s"
)
