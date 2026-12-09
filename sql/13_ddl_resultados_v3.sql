-- =====================================================================
-- 13. Resultados del motor v3 (tabla NUEVA; no modifica dq_resultados_sp)
-- Una fila por regla evaluada y ejecucion. Retencion: 90 dias (norma interna).
--
-- estado:
--   OK           la regla se cumple
--   ALERTA       la regla no se cumple
--   ERROR        la evaluacion fallo (ver mensaje)
--   SIN_HISTORIA no hay suficientes dias para la banda o la comparacion
--   SIN_DATOS    falta un parametro o un dato de entrada (ver mensaje)
--   NO_APLICA    hoy no corresponde evaluar (dia fuera del SLA, antes de la hora, excepcion)
--   CUBIERTA_V2  la misma verificacion ya la hace el motor v2; no se repite el escaneo
-- =====================================================================
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_v3` (
  id_ejecucion        STRING    NOT NULL,
  ejecutado_en        TIMESTAMP NOT NULL,
  fecha               DATE      NOT NULL OPTIONS(description = 'Fecha de evaluacion (America/Bogota)'),
  dataset_nombre      STRING    NOT NULL,
  tabla_nombre        STRING    NOT NULL,
  nombre_regla        STRING    NOT NULL,
  tipo_regla          STRING    NOT NULL,
  estado              STRING    NOT NULL,
  severidad           STRING,
  valor_observado     FLOAT64,
  valor_esperado      FLOAT64,
  limite_inferior     FLOAT64,
  limite_superior     FLOAT64,
  puntos_baseline     INT64,
  fecha_referencia    TIMESTAMP OPTIONS(description = 'Ultima carga o ultimo dato, segun la regla'),
  mensaje             STRING,
  valores_por_defecto STRING    OPTIONS(description = 'Parametros supuestos en modo SIMULAR_TODO'),
  sql_ejecutado       STRING,
  duracion_ms         INT64,
  version_git         STRING
)
PARTITION BY fecha
CLUSTER BY dataset_nombre, tabla_nombre, estado
OPTIONS (
  partition_expiration_days = 90,
  description = 'Resultados del motor de calidad v3 (reglas desde YAML).'
);
