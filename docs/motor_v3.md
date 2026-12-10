# Motor de calidad v3

`CALL oficina_de_datos.proc_dq_motor_v3(dataset, tabla, modo)`

| Parámetro | Valores |
|---|---|
| `dataset`, `tabla` | `NULL` evalúa todo el catálogo (o todo un dataset) |
| `modo` | `EJECUTAR`: guarda en `dq_resultados_sp`, el mismo log del v2. `SIMULAR`: no guarda. `SIMULAR_TODO`: no guarda y además evalúa las reglas que esperan datos `PENDIENTE`, con valores supuestos |

Lee las reglas de `dq_reglas_yaml` (cargada desde `reglas/*.yaml`). No notifica: eso lo hará el despachador.
No modifica tablas `_full`, SPs ni objetos del motor v2.

## Cómo se ejecuta: al final de cada SP
No se programa nada adicional (sin Workflows ni Pub/Sub). Los SPs de carga ya terminan con
`CALL oficina_de_datos.proc_dq_tabla_central('<dataset>', '<tabla>')`. La versión nueva de ese procedimiento
(`sql/15_proc_dq_tabla_central_v3.sql`) hace:
1. `proc_dq_motor_v2` (igual que hoy).
2. Si la tabla está en `dq_catalogo_tablas`: `proc_dq_snapshot_tabla` (foto de esa tabla recién cargada) y `proc_dq_motor_v3`.

Un fallo del paso 2 no hace fallar el SP de carga: queda como `ERROR` (regla `MOTOR_V3`) en el log.
Desplegado el 10/12/2026 20:21 UTC. Rollback: `backup/proc_dq_tabla_central_v2.sql`.

## Un solo log: `dq_resultados_sp`
Los dos motores escriben en la misma tabla, que es la que usará la notificación por Chat (fase siguiente).
Las filas del v3 se distinguen por `tipo_regla` (`FRESCURA_CARGA`, `FRESCURA_DATO`, `VOLUMEN_BANDA`, `CAMBIO_ESQUEMA`, `MOTOR`)
y por el prefijo `[v3]` en `mensaje_detalle`. Columnas propias del v2 (`filtro_aplicado`, `periodicidad_carga`,
promedios) quedan en `NULL`; la banda de volumen va en el mensaje.
Estados posibles en el log: `OK`, `ALERTA`, `ERROR` (v2 y v3) y, solo del v3, `SIN_HISTORIA`, `SIN_DATOS`,
`NO_APLICA`, `CUBIERTA_V2`. La notificación debe filtrar `ALERTA` y `ERROR`.

## Prueba con `t_polizas_riesgos_endosos_full` (10/12/2026)
`CALL proc_dq_tabla_central('seguros_bolivar_full', 't_polizas_riesgos_endosos_full')`, sin ejecutar el SP de carga.
- Log: 8 filas del v2 (4 reglas × frescura y volumen) y 2 del v3 (`CAMBIO_ESQUEMA` OK, `FRESCURA_DATO` CUBIERTA_V2).
- Duración total: 124 s. Del total:

| Paso | Consultas | GB facturados | Slot (s) |
|---|---|---|---|
| v2 (reglas de la paramétrica) | 8 | 108,4 | 462 |
| Foto de la tabla | 12 | 0,22 | 120 |
| v3 | 25 | 0,20 | 81 |

El control de metadatos suma unos 0,4 GB y cerca de 75 s a cada SP. El costo dominante es el del v2:
sus 4 reglas legacy leen 108 GB de esta tabla en cada ejecución.

## Sin consulta programada
La consulta programada `proc_dq_snapshot_metadatos` (05:00) se eliminó el 10/12/2026: la foto la toma cada SP
al terminar, vía `proc_dq_tabla_central`. Consecuencias:
- Una tabla empieza a acumular historia (y la banda de volumen a funcionar) desde que su SP tiene el `CALL`.
- Si un SP no se ejecuta o falla antes del `CALL`, no hay registro de ese día.
- `FRESCURA_CARGA` evaluada al final del propio SP siempre da `OK` (la tabla se acaba de modificar).
`proc_dq_snapshot_metadatos()` se conserva para tomar a mano la foto de todo el catálogo.

## Qué evalúa y de dónde lo lee
| Regla | Fuente | Escanea datos de negocio |
|---|---|---|
| `FRESCURA_CARGA` | `<dataset>.__TABLES__.last_modified_time` frente a hora y días del SLA | No |
| `FRESCURA_DATO` | Última partición con filas en `INFORMATION_SCHEMA.PARTITIONS`. Si la partición es mensual o anual, `MAX()` solo dentro de esa partición. Sin partición, `MAX()` en una ventana de 31 días más el rezago | Solo en los dos últimos casos, y acotado |
| `VOLUMEN_BANDA` | `dq_metricas_diarias`: mediana ± k·1,4826·MAD del mismo día de la semana | No |
| `CAMBIO_ESQUEMA` | `dq_metricas_diarias` (huella de columnas frente a la foto anterior) | No |
| `LEGACY` | No se evalúa: la sigue evaluando `proc_dq_motor_v2` | — |
| `NULIDAD`, `UNICIDAD`, `CUSTOM` | Aún no implementadas (quedan `SIN_DATOS`) | — |

`FRESCURA_DATO` con campo tomado de una regla legacy queda `CUBIERTA_V2`: el v2 ya escanea ese campo cada día y repetirlo duplicaría el costo.

## Estados
`OK`, `ALERTA`, `ERROR` (falló la evaluación), `SIN_HISTORIA` (faltan días para comparar), `SIN_DATOS` (falta un parámetro o dato), `NO_APLICA` (hoy no corresponde), `CUBIERTA_V2`.

## Costo medido (todas las reglas, modo `SIMULAR_TODO`, 09/12/2026)
| Paso | Consultas | MB procesados | MB facturados |
|---|---|---|---|
| `FRESCURA_CARGA` (`__TABLES__`) | 14 | 0,1 | 40 |
| Columnas (`INFORMATION_SCHEMA.COLUMNS`) | 8 | 80 | 240 |
| Particiones (`INFORMATION_SCHEMA.PARTITIONS`) | 14 | 140 | 140 |
| `MAX()` acotado | 4 | 37 | 64 |
| Resto (tablas temporales, volumen, esquema) | 50 | 1,6 | 270 |

Cerca de 750 MB facturados por ejecución completa; la mayor parte es el mínimo de 10 MB que BigQuery factura por consulta.
La primera versión leía `region-us.INFORMATION_SCHEMA.TABLE_STORAGE` y facturaba 3 GB solo en ese paso; se reemplazó por `__TABLES__`.

## Diferencia entre fuentes de última modificación
`__TABLES__.last_modified_time` cambia con cualquier modificación de la tabla (datos o metadatos).
`TABLE_STORAGE.storage_last_modified_time` solo con cambios en el almacenamiento.
En 57 de 58 tablas coincidieron (diferencia < 5 minutos). En `jelpit_full.t_usuarios_jelpit_conjuntos_full`
`__TABLES__` marcó una modificación 24 h más reciente; puede ser un cambio de metadatos sin carga de datos.
Si eso produce un `OK` falso, se puede volver a `TABLE_STORAGE` para esa tabla.

## Pruebas realizadas (09/12/2026)
- `SIMULAR_TODO` sobre las 58 tablas: 195 reglas, sin errores. Antes y después de optimizar el costo, mismos estados y valores en todas las reglas salvo `FRESCURA_CARGA` (cambio de fuente).
- `EJECUTAR`: guardó 65 filas en una sola ejecución; las simulaciones no guardaron nada.
- `modo` inválido y `dataset` con texto de inyección: rechazados antes de ejecutar.

## Hallazgos de la primera simulación (con rezago supuesto de 1 día)
9 tablas con `FRESCURA_DATO` en `ALERTA`. La mayoría parecen tablas de corte mensual o bimestral
(último dato el día 1 del mes), así que el rezago real a configurar es mayor a 1 día:
`t_polizas_full`, `t_clientes_pn_full`, `t_planta_comercial_historica_full`, `t_polizas_tom_ase_vigentes_full` (01/11),
`t_clientes_vigentes_full` (01/10), `t_datacredito_bimestral2_full` (01/09), `t_riesgos_coberturas_full` (01/12),
`t_polizas_tom_ase_ben_vigentes_full` (30/11).
`bancaseguros_full.t_causacion_full` no recibe datos desde el 13/01/2025 (695 días): hay que confirmar si sigue en uso.
