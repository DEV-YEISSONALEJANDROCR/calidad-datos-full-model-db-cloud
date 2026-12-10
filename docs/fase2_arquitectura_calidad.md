# Fase 2. Estándares de industria y arquitectura de calidad (propuesta)

Estado: propuesta para revisión. No modifica SPs, esquemas ni datos existentes.
Alcance MVP: las 58 tablas de zona A (ver `fase1_metodologia_priorizacion.md`).

## 1. Punto de partida (lo que ya existe en el proyecto)
- `oficina_de_datos.proc_dq_motor_v2(dataset, tabla, modo)`: motor genérico con modo `SIMULAR`/`EJECUTAR`, plantillas por `tipo_regla` (`FRESCURA`, `VOLUMEN`, `CUSTOM`), `severidad`, `notificar`, `responsable`, aislamiento de errores por regla y un solo mensaje a Chat.
- Tablas: `dq_parametria_reglas`, `dq_plantillas_reglas`, `dq_resultados_sp`.
- Brechas frente al dolor descrito:
  1. El volumen se compara con un umbral fijo (`prom_7d < prom_hist × umbral`). No considera día de la semana, festivos ni dispersión propia de cada tabla.
  2. El volumen se mide con `SUM/COUNT` sobre `campo_fecha` en una ventana de 28 días. En tablas grandes eso escanea datos (la zona A suma ≈ 11 TB; la mayor, 2,6 TB).
  3. La frescura solo compara fechas (día), no hora de SLA ni si el SP corrió.
  4. No hay reglas de nulidad, unicidad, consistencia ni cambio de esquema.
  5. La parametría se edita en una tabla, sin revisión ni versionado.
  6. Cobertura actual en las 58 tablas: **7 con reglas** (todas legacy: frescura + volumen) y **51 sin ninguna**.
  7. Ninguna regla notifica (`reglas_con_notificar_true = 0`).

## 2. Opciones evaluadas
| Opción | Qué aporta | Límites | Costo | Esfuerzo |
|---|---|---|---|---|
| **A. Dataplex Auto Data Quality** | Reglas declarativas (YAML/consola): nulidad, unicidad, rangos, listas, expresiones SQL. Servicio gestionado, resultados exportables a BigQuery | Sin bandas estacionales nativas para volumen. Un scan por tabla con costo de procesamiento propio. Menos control de lógica por tabla | Medio: se paga el procesamiento de cada scan, que lee datos de la tabla. Muestreo lo reduce | Bajo a medio |
| **B. Dataform / dbt tests** | Tests versionados en Git junto al código de transformación | Corren con el pipeline, no vigilan una tabla que no se ejecutó. Los SPs actuales quedarían fuera. Agrega una herramienta | Bajo (Dataform) | Alto (reescribir orquestación) |
| **C. Evolucionar `proc_dq_motor_v2` + metadatos** | Reutiliza lo construido. Reglas por tabla, bandas dinámicas en SQL, lectura de metadatos casi gratis | Hay que mantener las plantillas. Reglas de columna complejas son trabajo propio | Muy bajo | Bajo a medio |
| **D. BigQuery ML (ARIMA_PLUS) para anomalías** | Captura estacionalidad múltiple y tendencia | Entrenamiento y modelo por serie. Menos explicable. Sobredimensionado para la mayoría | Medio | Medio a alto |

**Recomendación: C como núcleo del MVP, A solo donde haga falta una regla de columna, D solo para series que la banda estadística no logre manejar.** Razones: C no requiere herramienta nueva, tiene el menor costo de bytes, aprovecha el motor ya probado y cubre los cuatro controles pedidos (frescura, volumen, nulidad, consistencia). Dataplex complementa sin reemplazar.

Estas valoraciones de costo son cualitativas. Antes de adoptar A o D hay que validarlas con el precio vigente de GCP y una prueba sobre una tabla.

## 3. Arquitectura propuesta

```
SP de carga (actualiza la tabla)
  └─ al final: CALL proc_dq_tabla_central('dataset', 'tabla')
        ├─ 1. proc_dq_motor_v2 ── reglas de dq_parametria_reglas ──────────────┐
        └─ 2. si la tabla está en el catálogo:                                 │
              proc_dq_snapshot_tabla (metadatos de la tabla, casi 0 bytes)     ├─▶ dq_resultados_sp (un solo log)
              proc_dq_motor_v3 ── reglas de dq_reglas_yaml (desde Git) ────────┘        │
                                                                                         ▼
                                                                  Notificación por Chat y tablero (Fase 3)
```

### 3.1 Reglas por tabla, mantenibles
- Fuente de verdad: un archivo YAML por tabla en el repositorio (revisión por PR, historial, responsable).
- Un job de CI valida el YAML y lo carga a `dq_parametria_reglas` (solo ese paso escribe en la tabla; nadie edita a mano).
- La tabla se mantiene como está (compatible con v2); se añaden columnas para los parámetros nuevos.

Ejemplo (ilustrativo):
```yaml
tabla: seguros_bolivar_full.t_facturacion_full
responsable: equipo-facturacion
severidad_defecto: CRITICA
sla_carga: { hora_limite: "07:00", zona: America/Bogota, dias: [L-S] }
reglas:
  - tipo: FRESCURA_CARGA            # metadatos: última modificación de la tabla
  - tipo: FRESCURA_DATO             # MAX(campo_fecha), acotado a partición reciente
    campo_fecha: FECHA_PROCESO
    rezago_maximo_dias: 1
  - tipo: VOLUMEN_BANDA
    metrica: delta_filas            # filas nuevas por carga (metadatos)
    k: 3.5
    piso_relativo: 0.30             # nunca alertar por caída menor al 30 %
    calendario: festivos_co
  - tipo: NULIDAD
    columnas: { NUMERO_POLIZA: 0, FECHA_FACTURA: 0.001 }   # máx. % de nulos
  - tipo: UNICIDAD
    llave: [NUMERO_POLIZA, NUMERO_SECUENCIA]
  - tipo: CUSTOM
    nombre: prima_no_negativa
    sql: "SELECT COUNTIF(PRIMA < 0) FROM {{tabla}} WHERE {{filtro_particion}}"
    operador: "="
    esperado: 0
```

### 3.2 Controles y cómo se miden con pocos bytes
| Control | Medición | Bytes procesados |
|---|---|---|
| Frescura de carga | `TABLE_STORAGE.storage_last_modified_time` (o `PARTITIONS.last_modified_time`) frente a la hora de SLA | Metadatos |
| Ejecución del SP | `INFORMATION_SCHEMA.JOBS` por `destination_table`, `end_time`, `error_result` | Metadatos |
| Frescura de dato | `MAX(campo_fecha)` filtrando a la última partición | Una partición |
| Volumen | Delta de `total_rows` entre snapshots diarios; o `PARTITIONS.total_rows` si la tabla está particionada | Metadatos |
| Cambio de esquema | Comparar `INFORMATION_SCHEMA.COLUMNS` con el snapshot anterior | Metadatos |
| Nulidad / unicidad | `COUNTIF(col IS NULL)` y `COUNT(*) - COUNT(DISTINCT llave)` sobre la partición nueva, o sobre muestreo (`TABLESAMPLE`) en tablas sin partición | Solo columnas indicadas, partición reciente |
| Consistencia | Reglas `CUSTOM`: reconciliación contra la tabla fuente, integridad referencial, rangos | Según regla; siempre con filtro de partición |

Regla de oro: ninguna plantilla hace `SELECT *`. Toda plantilla que lea datos debe incluir `{{filtro_particion}}` o `TABLESAMPLE`. Falta confirmar qué tablas de la zona A están particionadas; es el primer insumo del MVP.

### 3.3 Volatilidad: bandas dinámicas
Para cada tabla y métrica (por ejemplo, filas nuevas por carga):
1. Baseline = valores del **mismo día de la semana** en las últimas 8 semanas (captura el patrón semanal).
2. Centro = mediana. Dispersión = MAD × 1,4826 (robusta a picos).
3. Banda = `mediana ± k × dispersión`, con `k` por tabla (por defecto 3,5).
4. Piso relativo: si la desviación contra la mediana es menor al `piso_relativo`, no alerta (evita falsos positivos en series muy estables, donde MAD ≈ 0).
5. Calendario de excepciones (`dq_calendario_excepciones`): festivos de Colombia, cierres, cargas históricas conocidas. Esos días no entran al baseline ni se evalúan.
6. Arranque: con menos de 6 puntos del mismo día, se usa el umbral por ratio actual (compatible con v1/v2).
7. Los puntos que dispararon alerta confirmada como falsa positiva se marcan y se excluyen del baseline.

Ejemplo de cálculo (sobre `dq_snapshot_metadatos`, una tabla pequeña):
```sql
WITH h AS (
  SELECT fecha, delta_filas FROM dq_metricas_diarias
  WHERE tabla = @tabla AND metrica = 'delta_filas'
    AND EXTRACT(DAYOFWEEK FROM fecha) = EXTRACT(DAYOFWEEK FROM @fecha)
    AND fecha BETWEEN DATE_SUB(@fecha, INTERVAL 56 DAY) AND DATE_SUB(@fecha, INTERVAL 1 DAY)
    AND fecha NOT IN (SELECT fecha FROM dq_calendario_excepciones)
), m AS (SELECT APPROX_QUANTILES(delta_filas, 2)[OFFSET(1)] AS med FROM h)
SELECT med,
       1.4826 * (SELECT APPROX_QUANTILES(ABS(delta_filas - med), 2)[OFFSET(1)] FROM h) AS disp
FROM m;
```

### 3.4 Ejecución al final de cada SP (decisión del 10/12/2026)
- Se mantiene el modelo actual: cada SP de carga termina con `CALL proc_dq_tabla_central('<dataset>', '<tabla>')`.
  No se programa nada adicional (sin Scheduler, Workflows ni Pub/Sub).
- `proc_dq_tabla_central` ejecuta el motor v2 (reglas de la paramétrica) y, si la tabla está en el catálogo, la foto de metadatos y el motor v3. Ambos escriben en `dq_resultados_sp`.
- Para incorporar una tabla, su SP debe terminar con ese `CALL` (hoy lo tienen 7 de las 58 del MVP).
- Límite conocido: si un SP no se ejecuta o falla antes del `CALL`, ese día no queda registro. Detectarlo requeriría un proceso fuera del SP, que por ahora se descarta.
- Detalle y costos medidos: `docs/motor_v3.md`.

### 3.5 Modelo de datos nuevo (aditivo)
- `dq_snapshot_metadatos` (fecha, tabla, filas, bytes, última_modificación, hash_esquema).
- `dq_metricas_diarias` (fecha, tabla, métrica, valor).
- `dq_calendario_excepciones` (fecha, alcance, motivo).
- Columnas nuevas en `dq_parametria_reglas`: `parametros JSON`, `k`, `piso_relativo`, `sla_hora`, `version_yaml`.
- `dq_resultados_sp` ya tiene `valor_observado`, `valor_esperado`, `severidad`. Se agregan `limite_inferior`, `limite_superior`.

## 4. MVP (58 tablas de zona A)
| Paso | Entregable | Notas |
|---|---|---|
| 1. Inventario | Particionamiento, clustering, campo de fecha y SLA de cada una de las 58 | Una consulta a `INFORMATION_SCHEMA.COLUMNS` por dataset (13 datasets) y revisión con los dueños |
| 2. Snapshots | `dq_snapshot_metadatos` y `dq_metricas_diarias` con carga diaria | Sin tocar SPs; empieza a acumular historia desde el día 1 |
| 3. Reglas base automáticas | `FRESCURA_CARGA`, `FRESCURA_DATO`, `VOLUMEN_BANDA` generadas para las 58 | Las 7 tablas con reglas legacy conservan las suyas hasta validar en `SIMULAR` |
| 4. Reglas de negocio | Nulidad, unicidad y `CUSTOM` en las 10 a 15 tablas más críticas, con sus dueños | Empezar por las 5 primeras (33,9 % del uso) |
| 5. Operación en paralelo | Dos semanas en `SIMULAR` comparando con v2 | Medir falsos positivos antes de activar alertas |
| 6. Activación | `notificar = TRUE` por tabla, de a grupos | Conecta con la Fase 3 |

Estimación de esfuerzo (para planificar, no compromiso): pasos 1 a 3 en 2 a 3 semanas con una persona; paso 4 depende de la disponibilidad de los dueños de cada tabla.

## 5. Riesgos y decisiones abiertas
1. **Historia insuficiente para las bandas.** Los snapshots empiezan desde cero. Mitigación: sembrar el historial con `PARTITIONS` (si hay particiones) y, para las 7 tablas con reglas legacy, con `dq_resultados_sp`.
2. **Tablas sin partición.** El volumen por delta de `total_rows` sirve, pero la nulidad y unicidad requieren muestreo. Confirmar con el inventario.
3. **Reglas de negocio.** Cada tabla necesita un dueño que valide sus reglas `CUSTOM`. Sin eso el MVP queda en controles técnicos.
4. **Permisos.** El motor necesita lectura sobre `INFORMATION_SCHEMA` de los datasets `_full` y escritura solo en `oficina_de_datos`.
5. **Decisión:** ¿el YAML en Git es aceptable como fuente de verdad, o prefieren seguir editando la tabla directamente?
