-- =====================================================================
-- 06. Como controlar una tabla nueva
-- Paso unico: insertar filas en la parametrica. No se toca ningun SP del motor.
-- Paso final en el SP de carga de la tabla:
--   CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central`('<dataset>', '<tabla>');
-- =====================================================================

-- A) Frescura + volumen con plantillas (solo parametros)
INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`
  (nombre_regla, dataset_nombre, tabla_nombre, periodicidad, campo_fecha, llave_primaria,
   metrica, filtro_where, umbral_tolerancia, activo, tipo_regla, severidad, notificar, responsable)
VALUES
  ('TABLA_COMPLETA_FRESCURA', 'seguros_bolivar_full', 't_ejemplo_full', 'DIARIO', 'FECHA_CORTE', NULL,
   NULL,       '1=1', NULL, TRUE, 'FRESCURA', 'ALTA', FALSE, 'equipo_datos'),
  ('TABLA_COMPLETA_VOLUMEN',  'seguros_bolivar_full', 't_ejemplo_full', 'DIARIO', 'FECHA_CORTE', NULL,
   'COUNT(1)', '1=1', 0.75, TRUE, 'VOLUMEN',  'ALTA', FALSE, 'equipo_datos');

-- B) Control propio (CUSTOM): porcentaje de nulos en una columna.
--    Contrato: una fila con valor_observado, valor_esperado, detalle, fecha_referencia.
--    Operador '<=': OK si observado (% nulos) <= esperado (maximo permitido).
INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`
  (nombre_regla, dataset_nombre, tabla_nombre, periodicidad, campo_fecha, llave_primaria,
   metrica, filtro_where, umbral_tolerancia, activo, tipo_regla, sql_validacion, operador_evaluacion,
   severidad, notificar, responsable)
VALUES
  ('NULOS_NUMERO_POLIZA', 'seguros_bolivar_full', 't_ejemplo_full', 'DIARIO', 'FECHA_CORTE', NULL,
   NULL, '1=1', NULL, TRUE, 'CUSTOM',
   """
   SELECT
     CAST(100 * SAFE_DIVIDE(COUNTIF(NUMERO_POLIZA IS NULL), COUNT(1)) AS FLOAT64) AS valor_observado,
     CAST(1.0 AS FLOAT64) AS valor_esperado,
     CONCAT(CAST(COUNTIF(NUMERO_POLIZA IS NULL) AS STRING), ' nulos de ', CAST(COUNT(1) AS STRING)) AS detalle,
     CAST(NULL AS TIMESTAMP) AS fecha_referencia
   FROM {{tabla}}
   WHERE CAST({{campo_fecha}} AS DATE) = DATE '{{fecha_esperada}}'
     AND ({{filtro}})
   """,
   '<=', 'MEDIA', FALSE, 'equipo_datos');

-- C) Para que un patron CUSTOM se vuelva reutilizable, registrarlo como plantilla
--    en dq_plantillas_reglas (ver 02_plantillas.sql) y usar tipo_regla = '<NUEVO_TIPO>'.
