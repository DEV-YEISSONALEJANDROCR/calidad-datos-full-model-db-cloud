-- =====================================================================
-- 02. Plantillas iniciales: FRESCURA y VOLUMEN
--
-- CONTRATO: toda consulta (plantilla o CUSTOM) debe devolver UNA fila con
--   valor_observado  FLOAT64   lo que se midio
--   valor_esperado   FLOAT64   referencia (puede ser NULL segun operador)
--   detalle          STRING    texto opcional que se agrega al mensaje
--   fecha_referencia TIMESTAMP opcional (se guarda en fecha_maxima_encontrada)
--
-- Placeholders disponibles: {{tabla}} {{campo_fecha}} {{metrica}} {{filtro}} {{fecha_esperada}}
--
-- Evaluacion (OK si se cumple):
--   '<='        valor_observado <= valor_esperado
--   '>='        valor_observado >= valor_esperado
--   '='         valor_observado  = valor_esperado
--   'RATIO_MIN' valor_observado >= valor_esperado * umbral_tolerancia
--   valor_observado NULL => ALERTA
--
-- Para agregar un tipo nuevo (NULOS, DUPLICADOS, ...) basta con insertar una fila aqui.
-- Es idempotente: se puede re-ejecutar para actualizar las plantillas.
-- =====================================================================

MERGE `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_plantillas_reglas` T
USING (
  SELECT
    'FRESCURA' AS tipo_regla,
    'Dias de rezago entre la ultima fecha cargada y la fecha esperada. OK si rezago <= 0.' AS descripcion,
    """
    SELECT
      CAST(GREATEST(DATE_DIFF(DATE '{{fecha_esperada}}', DATE(MAX(CAST({{campo_fecha}} AS TIMESTAMP))), DAY), 0) AS FLOAT64) AS valor_observado,
      CAST(0 AS FLOAT64) AS valor_esperado,
      CAST(NULL AS STRING) AS detalle,
      MAX(CAST({{campo_fecha}} AS TIMESTAMP)) AS fecha_referencia
    FROM {{tabla}}
    WHERE CAST({{campo_fecha}} AS DATETIME) <= CURRENT_DATETIME('America/Bogota')
      AND ({{filtro}})
    """ AS sql_plantilla,
    '<=' AS operador_defecto,
    TRUE AS activo
  UNION ALL
  SELECT
    'VOLUMEN',
    'Promedio diario de los ultimos 7 dias vs promedio historico (21 dias previos). OK si reciente >= historico * umbral.',
    """
    WITH parametros AS (
      SELECT DATE_SUB(CURRENT_DATE('America/Bogota'), INTERVAL 1 DAY) AS fecha_ayer
    ),
    conteo_diario AS (
      SELECT
        CAST({{campo_fecha}} AS DATE) AS fecha_registro,
        {{metrica}} AS cantidad
      FROM {{tabla}}
      CROSS JOIN parametros p
      WHERE CAST({{campo_fecha}} AS DATE) BETWEEN DATE_SUB(p.fecha_ayer, INTERVAL 27 DAY) AND p.fecha_ayer
        AND ({{filtro}})
      GROUP BY 1
    ),
    promedios AS (
      SELECT
        AVG(CASE WHEN c.fecha_registro <  DATE_SUB(p.fecha_ayer, INTERVAL 6 DAY) THEN c.cantidad END) AS prom_hist,
        AVG(CASE WHEN c.fecha_registro >= DATE_SUB(p.fecha_ayer, INTERVAL 6 DAY) THEN c.cantidad END) AS prom_rec
      FROM conteo_diario c
      CROSS JOIN parametros p
    )
    SELECT
      CAST(IFNULL(prom_rec, 0)  AS FLOAT64) AS valor_observado,
      CAST(IFNULL(prom_hist, 0) AS FLOAT64) AS valor_esperado,
      CAST(NULL AS STRING)    AS detalle,
      CAST(NULL AS TIMESTAMP) AS fecha_referencia
    FROM promedios
    """,
    'RATIO_MIN',
    TRUE
) S
ON T.tipo_regla = S.tipo_regla
WHEN MATCHED THEN UPDATE SET
  descripcion = S.descripcion, sql_plantilla = S.sql_plantilla,
  operador_defecto = S.operador_defecto, activo = S.activo
WHEN NOT MATCHED THEN INSERT (tipo_regla, descripcion, sql_plantilla, operador_defecto, activo)
  VALUES (S.tipo_regla, S.descripcion, S.sql_plantilla, S.operador_defecto, S.activo);
