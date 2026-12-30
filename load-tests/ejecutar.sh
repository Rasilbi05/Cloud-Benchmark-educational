#!/usr/bin/env bash
# Lanza un escenario de k6 y guarda los datos en results/raw/. Se ejecuta en la VM generadora.
# Uso: URL=http://<balanceador> ./ejecutar.sh <aws|azure> <escenario> <repeticion>
# Escenarios: calibracion | linea-base | rampa | pico | fallo
# N y las capacidades salen de capacidad.env. La carga de cada escenario se calcula sobre:
#   linea-base y fallo   la capacidad MENOR de las dos: mismas peticiones/s en las dos nubes
#   rampa y pico         la capacidad de ESA nube: mismo nivel de saturación en las dos
set -euo pipefail

error() { echo "ERROR: $*" >&2; exit 1; }
ahora() { date -u +%Y-%m-%dT%H:%M:%SZ; }

[[ $# -eq 3 ]] || error "Uso: URL=... ./ejecutar.sh <aws|azure> <escenario> <repeticion>"
NUBE="$1"; ESCENARIO="$2"; REP="$3"
[[ "$NUBE" == aws || "$NUBE" == azure ]] || error "La nube debe ser aws o azure."
case "$ESCENARIO" in calibracion|linea-base|rampa|pico|fallo) ;; *) error "Escenario desconocido: $ESCENARIO" ;; esac
[[ "$REP" =~ ^[0-9]+$ ]] || error "La repetición debe ser un número."
URL="${URL:-}"; URL="${URL%/}"; MINUTO="${MINUTO:-60}"
[[ -n "$URL" ]] || error "Define URL."

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/capacidad.env"
case "$ESCENARIO:$NUBE" in
  calibracion:*) CAPACIDAD="" ;;
  rampa:aws|pico:aws) CAPACIDAD="$CAPACIDAD_AWS" ;;
  rampa:azure|pico:azure) CAPACIDAD="$CAPACIDAD_AZURE" ;;
  *) CAPACIDAD=$(printf '%s\n' "$CAPACIDAD_AWS" "$CAPACIDAD_AZURE" | sort -g | head -1) ;;
esac
RAIZ="$DIR/../results/raw"
# Con MINUTO distinto de 60 es un ensayo del script: nunca se mezcla con los datos buenos.
[[ "$MINUTO" == 60 ]] || RAIZ="${TMPDIR:-/tmp}/ensayo-k6"
DESTINO="$RAIZ/$NUBE/$ESCENARIO"
BASE="$DESTINO/$(date -u +%Y%m%d-%H%M)_rep$REP"
[[ ! -e "$BASE.csv.gz" && ! -e "$BASE.json" ]] || error "Ya existe $BASE: no se sobrescriben datos."
mkdir -p "$DESTINO"

# La app real calcula de verdad; la de prueba devuelve siempre "n":0.
RESPUESTA=$(curl -fsS -m 60 "$URL/work?n=$N") || error "$URL/work no responde. ¿Están sanas las VMs?"
grep -q "\"n\": *$N[,}]" <<< "$RESPUESTA" || error "No es la app real, responde: $RESPUESTA"

INICIO=$(ahora)
echo "Inicio: $INICIO   Capacidad de referencia: ${CAPACIDAD:-ninguna}   Datos: $BASE.*"
export K6_CSV_TIME_FORMAT=unix_milli
CODIGO=0
k6 run --quiet --out "csv=$BASE.csv.gz" \
  -e URL="$URL" -e ESCENARIO="$ESCENARIO" -e N="$N" -e CAPACIDAD="$CAPACIDAD" \
  -e MINUTO="$MINUTO" -e SALIDA="$BASE.json" "$DIR/pruebas.js" || CODIGO=$?
FIN=$(ahora)

# Condiciones de la prueba, para poder repetirla y cruzarla con las métricas de la nube.
cat > "$BASE.meta.txt" <<FIN_META
nube=$NUBE
escenario=$ESCENARIO
repeticion=$REP
inicio=$INICIO
fin=$FIN
n=$N
capacidad=$CAPACIDAD
minuto=$MINUTO
k6=$(k6 version | head -1)
commit=$(git -C "$DIR" rev-parse HEAD 2>/dev/null || echo desconocido)
codigo_salida=$CODIGO
FIN_META
echo "Fin: $FIN"
exit "$CODIGO"
