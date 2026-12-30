// Escenarios de carga de ACPD. El mismo fichero para AWS y Azure: solo cambia URL.
// Se lanza con ./ejecutar.sh desde la VM generadora (ver README.md).
//
// Variables de entorno:
//   URL        http://<balanceador>, sin barra final (obligatoria)
//   ESCENARIO  calibracion | linea-base | rampa | pico | fallo (obligatoria)
//   N          iteraciones de /work por petición (obligatoria)
//   CAPACIDAD  peticiones/s que son el 100 % de los escenarios (la elige ejecutar.sh)
//   MINUTO     segundos que dura cada «minuto» (60). Solo se baja para probar el script.
//   SALIDA     fichero JSON del resumen
import http from 'k6/http';
import { check } from 'k6';
import { Counter } from 'k6/metrics';

const { URL, ESCENARIO, SALIDA } = __ENV;
const N = Number(__ENV.N);
const CAPACIDAD = Number(__ENV.CAPACIDAD);
const MINUTO = Number(__ENV.MINUTO || 60);

// Tope de peticiones simultáneas. Reservadas desde el principio para que k6 no tenga que
// crear usuarios en plena subida. Si se agotan, k6 cuenta la petición en dropped_iterations.
const USUARIOS = 200;

const min = (m) => `${Math.max(1, Math.round(m * MINUTO))}s`;
// Tasa como porcentaje de CAPACIDAD, en peticiones por minuto (k6 solo admite enteros).
const tasa = (pct) => Math.max(1, Math.round((CAPACIDAD * 60 * pct) / 100));

// Modelo abierto: las peticiones salen a ritmo fijo aunque el servidor se retrase. Con un
// número fijo de usuarios, un servidor lento recibiría menos carga y parecería mejor.
const abierto = (inicio, tramos) => ({
  executor: 'ramping-arrival-rate',
  timeUnit: '1m',
  startRate: tasa(inicio),
  preAllocatedVUs: USUARIOS,
  maxVUs: USUARIOS,
  stages: tramos.map(([m, pct]) => ({ duration: min(m), target: tasa(pct) })),
  gracefulStop: '60s',
});

const ESCENARIOS = {
  // 8 usuarios sin pausa: 2 por cada worker de las 2 VMs, así siempre hay trabajo en cola.
  // Menos de 5 min para que no salte el autoescalado.
  calibracion: () => ({ executor: 'constant-vus', vus: 8, duration: min(4) }),
  'linea-base': () => abierto(20, [[5, 20]]),
  rampa: () => abierto(10, [[15, 150], [10, 150]]),
  pico: () => abierto(20, [[2, 20], [1 / 6, 130], [15, 130], [1 / 6, 20], [3, 20]]),
  // 30 %: la VM que queda sola se pone al 60 %, por debajo del umbral de escalado (70 %).
  fallo: () => abierto(30, [[12, 30]]),
};

if (!/^https?:\/\/[^/]+$/.test(URL || '')) throw new Error('URL debe ser http://<balanceador>, sin barra final');
if (!ESCENARIOS[ESCENARIO]) throw new Error(`ESCENARIO debe ser: ${Object.keys(ESCENARIOS).join(' | ')}`);
if (!(N > 0)) throw new Error('Falta N (iteraciones por petición)');
if (ESCENARIO !== 'calibracion' && !(CAPACIDAD > 0)) throw new Error('Falta CAPACIDAD (se mide con «calibracion»)');

export const options = {
  scenarios: { [ESCENARIO]: ESCENARIOS[ESCENARIO]() },
  summaryTrendStats: ['min', 'avg', 'med', 'p(95)', 'p(99)', 'max'],
  // Solo las etiquetas que se usan en el análisis: reduce mucho el CSV.
  systemTags: ['scenario', 'status', 'error', 'error_code'],
};

const porHost = new Counter('peticiones_por_host');

export default function () {
  const r = http.get(`${URL}/work?n=${N}`, { timeout: '60s' });
  const bien = check(r, { 'estado 200': (x) => x.status === 200 });
  // Qué VM ha respondido: sirve para ver el reparto y cuándo entra o vuelve una VM.
  if (bien) porHost.add(1, { host: r.json('host') });
}

export function handleSummary(datos) {
  const m = datos.metrics;
  const v = (nombre, campo) => (m[nombre] ? m[nombre].values[campo] : 0);
  const d = (x) => Number(x || 0).toFixed(1);
  const texto = [
    '',
    `Escenario: ${ESCENARIO}  N=${N}`,
    `Peticiones/s: ${d(v('http_reqs', 'rate'))}   (total ${v('http_reqs', 'count')})`,
    `Latencia ms: mediana ${d(v('http_req_duration', 'med'))}  p95 ${d(v('http_req_duration', 'p(95)'))}  p99 ${d(v('http_req_duration', 'p(99)'))}`,
    `Errores: ${d(100 * v('http_req_failed', 'rate'))} %   No enviadas: ${v('dropped_iterations', 'count')}`,
    '',
  ].join('\n');
  const salida = { stdout: texto };
  if (SALIDA) salida[SALIDA] = JSON.stringify(datos, null, 2);
  return salida;
}
