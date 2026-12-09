# Fase 3. Observabilidad, alertas y agente autónomo (propuesta)

Estado: propuesta para revisión. No se crea ni se modifica ningún objeto. Los DDL y el código son ejemplos ilustrativos.
Alcance MVP: las 58 tablas de zona A (ver `fase1_metodologia_priorizacion.md`). Se apoya en la arquitectura de `fase2_arquitectura_calidad.md`.

## 1. Tablero de control (modelo de datos de auditoría)

### 1.1 Principio
Looker Studio no debe consultar las tablas `_full` ni calcular métricas pesadas. Lee solo tablas y vistas pequeñas del dataset `oficina_de_datos`, particionadas por fecha y con clustering por tabla. Así cada refresco del tablero cuesta casi cero slots.

### 1.2 Objetos
| Objeto | Tipo | Contenido | Origen |
|---|---|---|---|
| `dq_resultados_sp` | Tabla (existe) | Una fila por regla evaluada y ejecución: `estado_calidad`, `valor_observado`, `valor_esperado`, `severidad` | Motor v2/v3 |
| `dq_catalogo_tablas` | Tabla nueva | Una fila por tabla `_full` del MVP: dataset, tabla, `responsable`, `zona_pareto`, `consultas_usuarios_180d`, `sla_hora`, `reintentable` (BOOL) | Fase 1 + YAML |
| `dq_incidentes` | Tabla nueva | Un incidente por tabla y regla: apertura, cierre, severidad, estado, causa raíz, acción, quién aprobó | Despachador de alertas y agente |
| `dq_acciones_agente` | Tabla nueva | Bitácora de cada herramienta que invocó el agente y su resultado | Agente |
| `v_dq_estado_actual` | Vista | Último resultado por tabla y regla | `dq_resultados_sp` |
| `dq_estado_tabla_diario` | Tabla nueva (carga diaria) | Estado global por tabla y día, puntaje de salud, fallas por tipo | Agregación de las anteriores |
| `v_dq_incidentes_kpi` | Vista | MTTD, MTTR, incidentes abiertos por severidad, reincidencia por tabla | `dq_incidentes` |

Las tablas se particionan por `fecha` (o `abierto_en`) y se agrupan por `tabla`. Cada tabla de detalle conserva como máximo 90 días (ver sección 5, regla de retención). `dq_estado_tabla_diario` y `dq_incidentes` pueden conservarse más tiempo porque guardan agregados y no datos de negocio; es una decisión pendiente.

### 1.3 Ejemplos de DDL
```sql
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_incidentes` (
  id_incidente   STRING NOT NULL,
  abierto_en     TIMESTAMP NOT NULL,
  cerrado_en     TIMESTAMP,
  dataset_nombre STRING NOT NULL,
  tabla_nombre   STRING NOT NULL,
  nombre_regla   STRING NOT NULL,
  tipo_regla     STRING,
  severidad      STRING,            -- CRITICA | ALTA | MEDIA
  estado         STRING,            -- ABIERTO | DIAGNOSTICADO | EN_APROBACION | REMEDIADO | RESUELTO | ESCALADO | IGNORADO
  causa_raiz     STRING,            -- categoria del runbook (ver 3.3)
  diagnostico    STRING,
  accion_nivel   STRING,            -- N0 | N1 | N2 | N3
  accion_detalle STRING,
  aprobado_por   STRING,
  id_alerta_chat STRING
)
PARTITION BY DATE(abierto_en)
CLUSTER BY tabla_nombre, severidad;

CREATE OR REPLACE VIEW `sb-ecosistemaanalitico-lago.oficina_de_datos.v_dq_estado_actual` AS
SELECT * EXCEPT(rn) FROM (
  SELECT *, ROW_NUMBER() OVER (
    PARTITION BY dataset_nombre, tabla_nombre, nombre_regla ORDER BY fecha_ejecucion DESC) AS rn
  FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp`
  WHERE fecha_ejecucion >= DATETIME_SUB(CURRENT_DATETIME('America/Bogota'), INTERVAL 7 DAY)  -- poda de partición/escaneo
) WHERE rn = 1;
```
Nota: la vista filtra por una ventana de 7 días para limitar bytes. Si `dq_resultados_sp` no está particionada por fecha, hay que revisarlo antes (parte del inventario del MVP).

### 1.4 Puntaje de salud (propuesta)
Por tabla y día: `100 − Σ penalizaciones`, con penalización por regla fallida según severidad (CRITICA 40, ALTA 20, MEDIA 5, tope 100) y el doble si la falla supera 2 días. Los pesos son un punto de partida para acordar con los dueños, no una medida validada.

### 1.5 Páginas del tablero
1. **Semáforo:** una fila por tabla (58), color por estado, puntaje, última carga, severidad máxima, responsable.
2. **Tendencia:** volumen real frente a banda esperada de las tablas seleccionadas, últimos 30 días.
3. **Incidentes:** abiertos, MTTD/MTTR, causa raíz más frecuente, reincidencia.
4. **Cobertura:** tablas con reglas, por tipo de regla, frente a la zona Pareto (muestra el avance de cobertura sobre el 80 % del uso).

Looker Studio: fuente de datos sobre las tablas anteriores, con caché de datos activado y, si se requiere, BI Engine sobre `dq_estado_tabla_diario`. Evitar las fuentes con SQL personalizado que recalculen en cada vista.

## 2. Notificaciones proactivas

### 2.1 Opciones
| Opción | Cómo funciona | Pros | Contras | Esfuerzo |
|---|---|---|---|---|
| A. Webhook de Chat desde el motor | El motor llama a `notificar_chat` al terminar (ya existe, hoy comentado y apagado) | Mínimo | Sin deduplicación ni estado. Si el motor falla, nadie avisa. Mezcla evaluación y notificación | Muy bajo |
| **B. Despachador desacoplado (recomendada)** | El motor solo escribe resultados. Un servicio (Cloud Run) lee los fallos nuevos, abre o actualiza el incidente y envía el mensaje a Chat. Se dispara por Pub/Sub o por un Scheduler cada 5 a 15 min | Deduplicación, escalamiento, resumen diario, reutilizable por el agente | Un componente más | Medio |
| C. Alertas de Cloud Monitoring | Alertas basadas en logs o métricas | Integrado con on-call | El resultado del motor vive en BigQuery, no en logs. Requiere puentear | Medio a alto |

### 2.2 Reglas de la opción B
| Severidad | Canal | Cuándo |
|---|---|---|
| CRITICA | Chat inmediato al canal del equipo y mención al responsable; correo | En cuanto se abre el incidente |
| ALTA | Chat | En cuanto se abre |
| MEDIA | Resumen diario en Chat | Una vez al día |

Controles para evitar ruido:
- **Deduplicación** por clave `tabla + regla`: un incidente abierto no genera mensajes nuevos, solo recordatorios cada N horas (por defecto 4 para CRITICA, 24 para el resto).
- **Agrupación:** varias reglas de la misma tabla en un solo mensaje.
- **Cierre automático:** cuando la regla vuelve a pasar se cierra el incidente y se envía un mensaje corto de resuelto.
- **Silencios** con motivo y vencimiento (festivos, mantenimientos), tomados de `dq_calendario_excepciones` (Fase 2).
- **Contenido del mensaje:** tabla, regla, observado frente a esperado, hora de SLA, responsable, enlace al tablero y al incidente. Nunca valores de negocio ni datos personales.

### 2.3 Alerta de que el propio control falló
El despachador también vigila al motor: si no hay filas nuevas en `dq_resultados_sp` dentro de la ventana esperada, abre un incidente "CONTROL_NO_EJECUTO" a severidad CRITICA. Sin esta regla, un fallo del motor se vería como "todo en verde".

### 2.4 Seguridad
URL del webhook y credenciales en Secret Manager, nunca en el código ni en los SQL. El mensaje pasa por una lista permitida de campos.

## 3. Agente autónomo de remediación

### 3.1 Opciones de implementación
| Opción | Descripción | Pros | Contras |
|---|---|---|---|
| A. Runbook determinista, sin LLM | Un árbol de decisión en código que ejecuta las mismas consultas y clasifica la causa | Predecible, barato, auditable | No redacta diagnóstico en lenguaje natural ni maneja casos nuevos |
| **B. Runbook + LLM acotado (recomendada)** | El árbol de decisión recopila evidencia; Gemini en Vertex AI la resume y propone hipótesis y fix, con llamadas a herramientas limitadas a una lista permitida | Diagnóstico útil con control fuerte de la acción | Costo de inferencia por incidente (bajo) y necesidad de evaluarlo |
| C. Agente con herramientas amplias (Agent Builder / ADK) | El LLM decide libremente qué consultar y ejecutar | Flexible | Mayor riesgo y menor trazabilidad; no recomendable al inicio |

### 3.2 Arquitectura (opción B)
```
dq_incidentes (nuevo, ABIERTO) ─▶ Pub/Sub "dq-incidentes" ─▶ Workflows
                                                              │
                                   ┌──────────────────────────┴────────────────────────┐
                                   ▼                                                   ▼
                    Cloud Run "dq-agente" (FastAPI, Python 3.12)          Cloud Run "dq-despachador"
                      1. Recolecta evidencia (herramientas de solo lectura)    (Chat, correo, tarjetas
                      2. Clasifica causa raíz (runbook)                         de aprobación)
                      3. Vertex AI (Gemini): resumen + hipótesis + fix sugerido
                      4. Decide nivel de acción según severidad y reglas
                                   │
        ┌──────────────────────────┼───────────────────────────────┐
        ▼ N1: reintento controlado  ▼ N2: aprobación humana          ▼ N3: escalar
   Data Transfer API / BigQuery    Tarjeta en Chat (Aprobar/Rechazar)  Chat + responsable
   (solo acciones permitidas)      ─▶ callback firmado ─▶ ejecuta
                                   │
                                   ▼
                 dq_incidentes + dq_acciones_agente (bitácora completa)
```

### 3.3 Investigación de causa raíz (herramientas de solo lectura)
Orden del runbook; cada paso es una consulta de metadatos o una llamada de lectura a una API:
| # | Pregunta | Herramienta | Fuente |
|---|---|---|---|
| 1 | ¿Corrió el proceso que carga la tabla? | Historial de ejecuciones de la consulta programada | BigQuery Data Transfer API (`runs`) |
| 2 | ¿Falló y con qué error? | Último job de escritura sobre la tabla y su `error_result` | `INFORMATION_SCHEMA.JOBS` por `destination_table` |
| 3 | ¿Las tablas fuente están al día y con filas? | Del último job exitoso: `referenced_tables`; luego `storage_last_modified_time` y `total_rows` de cada fuente | `JOBS`, `TABLE_STORAGE` |
| 4 | ¿Cambió el esquema de una fuente o de la tabla? | Comparar `COLUMNS` con el snapshot anterior | `COLUMNS`, `dq_snapshot_metadatos` |
| 5 | ¿Hubo contención de recursos o demora? | Duración del job frente a su promedio; tiempo en cola; reserva | `JOBS` (`start_time`, `end_time`, `total_slot_ms`) |
| 6 | ¿La SP o su definición cambió? | Versión de la rutina | `INFORMATION_SCHEMA.ROUTINES` (`last_altered`) |
| 7 | ¿La variación es legítima? | Calendario de excepciones y reincidencia previa | `dq_calendario_excepciones`, `dq_incidentes` |

Categorías de `causa_raiz`: `NO_EJECUTO`, `ERROR_TRANSITORIO`, `ERROR_SQL_O_ESQUEMA`, `FUENTE_VACIA_O_TARDIA`, `CAMBIO_ESQUEMA_FUENTE`, `CONTENCION_RECURSOS`, `VARIACION_LEGITIMA`, `DESCONOCIDA`.

### 3.4 Niveles de acción
| Nivel | Qué hace | Condiciones | Ejemplo |
|---|---|---|---|
| **N0 Informar** | Diagnóstico y recomendación, sin acción | Siempre disponible; es el único nivel en el piloto | Fuente vacía: avisa al dueño de la fuente |
| **N1 Automático** | Reintento controlado de la ejecución programada | Todas a la vez: causa `ERROR_TRANSITORIO` o `NO_EJECUTO`; fuentes sanas; tabla marcada `reintentable = TRUE` por su dueño (carga idempotente); máximo 2 reintentos con espera creciente; dentro de ventana horaria; interruptor global activo | Reintentar una consulta programada que falló por error interno |
| **N2 Aprobación humana** | Propone el fix y espera aprobación explícita | Cualquier cambio que no sea un reintento; o severidad CRITICA con causa no clara | Ajustar el parámetro de fecha de una SP, o ajustar la regla por cambio legítimo |
| **N3 Escalar** | Solo avisa al responsable con la evidencia | `DESCONOCIDA`, tabla no `reintentable`, o N1 agotado | Falla recurrente |

El agente **nunca** ejecuta DDL ni DML sobre tablas de negocio, ni edita SPs. Un fix de código (N2) se entrega como propuesta (diff y explicación) para que un humano lo aplique por su flujo normal.

### 3.5 Salvaguardas (alineadas con las reglas de seguridad del proyecto)
- **Mínimo privilegio:** cuenta de servicio propia con lectura de metadatos, permiso para crear jobs de consulta y ejecutar manualmente solo las consultas programadas incluidas en la lista permitida. Sin acceso de lectura a los datos de negocio.
- **Sin datos personales hacia el modelo:** al LLM solo van metadatos (nombres de tablas y columnas, conteos, mensajes de error, fechas). Los mensajes de error se pasan por una redacción previa. Nunca filas ni valores de negocio.
- **Lista permitida de herramientas y acciones**, con parámetros validados por esquema. La salida del modelo se valida contra un esquema estricto antes de actuar; si no cumple, se baja a N3.
- **Aprobación N2:** botón en Chat con callback firmado y autenticado, solo aprobadores de una lista, con vencimiento (por ejemplo 4 horas). La acción aprobada es exactamente la propuesta, sin reinterpretación.
- **Límites:** máximo de pasos y de tokens por incidente, tope de reintentos, tope diario de acciones automáticas por tabla, tiempos de espera cortos y circuit breaker.
- **Interruptor global y por tabla** (`agente_activo`), consultable por el agente antes de cada acción.
- **Bitácora completa** en `dq_acciones_agente`: entrada, herramienta, resultado, decisión y modelo/versión usados.
- **Registro sin secretos** y con identificador de correlación en cada llamada.

### 3.6 Evaluación antes de dar autonomía
1. **Sombra (4 semanas):** el agente solo diagnostica (N0). Se compara su causa raíz con la que confirma el responsable.
2. **N1 en un grupo piloto** de tablas no críticas marcadas `reintentable`.
3. **N2 con aprobación** para las tablas críticas.
La autonomía crece solo si la precisión del diagnóstico en sombra supera un umbral que se acuerde antes (por ejemplo, 80 % de causas confirmadas).

## 4. MVP y plan por etapas
| Etapa | Entregable | Dependencia |
|---|---|---|
| E1 | `dq_catalogo_tablas`, `dq_estado_tabla_diario`, vistas y tablero con semáforo para las 58 | Resultados de Fase 2 (reglas base) |
| E2 | Despachador (opción B) con Chat, deduplicación y alerta de "control no ejecutó"; severidad definida por tabla | Webhook de Chat y su secreto |
| E3 | `dq_incidentes` y KPI (MTTD, MTTR) | E2 |
| E4 | Agente en modo sombra (N0) solo para tablas CRITICA/ALTA | E3, cuenta de servicio, acceso a Vertex AI |
| E5 | N1 en piloto y N2 con aprobación | Marcado `reintentable` por los dueños, aprobadores definidos |

## 5. Dependencias y decisiones abiertas (resumen)
**Servicios de GCP:** BigQuery (datasets `oficina_de_datos`), Cloud Scheduler, Workflows, Pub/Sub, Cloud Run, Vertex AI (Gemini), BigQuery Data Transfer API, Secret Manager, Cloud Logging, Looker Studio. Todas se habilitan en el proyecto; hay que confirmar las APIs que ya están activas.
**Permisos (cuenta de servicio del motor y del agente):** lectura de `INFORMATION_SCHEMA` de los datasets `_full`; escritura solo en `oficina_de_datos`; ejecución manual de consultas programadas permitidas; invocación de Vertex AI. Hay que pedir los roles exactos al equipo de seguridad.
**Objetos existentes que se reutilizan:** `proc_dq_motor_v2`, `dq_parametria_reglas`, `dq_plantillas_reglas`, `dq_resultados_sp`, la función `notificar_chat` (hoy sin uso). Hay que confirmar que `notificar_chat` sigue operativa y qué secreto usa.
**Normas internas que condicionan el diseño:**
- Retención de datos de 90 días como máximo: las tablas de detalle del control deben respetarlo; las bandas dinámicas necesitan 56 días, que caben.
- Entornos Dev, Stage y Prod separados: todo lo analizado vive en el proyecto productivo; hay que decidir dónde se prueba (idealmente un proyecto de pruebas con tablas copia).
- Librerías solo desde JFrog, versiones fijas, backend en FastAPI (Python 3.12+).
- Todas las llamadas entre servicios autenticadas; sin IPs estáticas.
**Decisiones para el equipo:**
1. ¿YAML en Git como fuente de verdad? (propuesta de Fase 2)
2. ¿Quién es el responsable de cada tabla (para alertas y aprobaciones)?
3. ¿Quiénes pueden aprobar acciones N2 y en qué canal?
4. ¿Cuáles tablas son `reintentable` (carga idempotente)? Hay que validarlo con cada dueño.
5. ¿Se aprueba el uso de un LLM (Vertex AI) con las salvaguardas de 3.5, o se parte con el runbook determinista (opción A)?
6. ¿Retención de `dq_estado_tabla_diario` e `dq_incidentes` (agregados) mayor a 90 días?
7. ¿Dónde se hacen las pruebas (proyecto de pruebas o el productivo en modo `SIMULAR`)?

## 6. Costos y esfuerzo (cualitativo)
- **Tablero y datos de auditoría:** bajo (tablas pequeñas, consultas cortas).
- **Despachador:** bajo (Cloud Run bajo demanda).
- **Agente con LLM:** bajo por incidente; el costo crece con el número de incidentes y de pasos, por eso los topes de 3.5.
- **Esfuerzo mayor:** acordar responsables, severidades y marcado de tablas reintentables con cada dueño. No es técnico.
Las magnitudes hay que validarlas con precios vigentes y con una prueba pequeña antes de comprometer números.
