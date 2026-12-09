-- =====================================================================
-- 03. Motor generico de calidad de datos (v2)
--
-- CALL oficina_de_datos.proc_dq_motor_v2(dataset, tabla, modo)
--   modo 'EJECUTAR' (default): inserta en dq_resultados_sp y notifica a Chat.
--   modo 'SIMULAR'           : no inserta ni notifica; devuelve el resultado como SELECT.
--
-- Reglas que procesa (activo = TRUE, del dataset/tabla indicados):
--   * tipo_regla informado -> una evaluacion con ese tipo.
--   * tipo_regla NULL (reglas legacy) -> se expande a FRESCURA + VOLUMEN.
-- SQL a ejecutar = COALESCE(sql_validacion de la regla, plantilla del tipo).
-- Cada regla corre aislada: si falla, queda como ERROR y las demas continúan.
-- Las alertas se agrupan en UN solo mensaje a Chat, solo de reglas con notificar = TRUE.
-- =====================================================================
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2`(
  p_dataset STRING,
  p_tabla   STRING,
  p_modo    STRING
)
BEGIN
  DECLARE v_modo            STRING DEFAULT UPPER(COALESCE(p_modo, 'EJECUTAR'));
  DECLARE v_id_ejecucion    STRING;
  DECLARE v_inicio          TIMESTAMP;
  DECLARE v_sql             STRING;
  DECLARE v_operador        STRING;
  DECLARE v_umbral          FLOAT64;
  DECLARE v_fecha_esperada  DATE;
  DECLARE v_obs             FLOAT64;
  DECLARE v_esp             FLOAT64;
  DECLARE v_detalle         STRING;
  DECLARE v_fecha_ref       TIMESTAMP;
  DECLARE v_ok              BOOL;
  DECLARE v_estado          STRING;
  DECLARE v_mensaje         STRING;
  DECLARE v_alertas         STRING DEFAULT '';
  DECLARE v_chat_response   STRING;

  -- Validacion de identificadores (se interpolan en SQL dinamico)
  IF v_modo NOT IN ('EJECUTAR', 'SIMULAR') THEN
    RAISE USING MESSAGE = 'p_modo debe ser EJECUTAR o SIMULAR';
  END IF;
  IF NOT REGEXP_CONTAINS(COALESCE(p_dataset, ''), r'^[A-Za-z_][A-Za-z0-9_]*$')
     OR NOT REGEXP_CONTAINS(COALESCE(p_tabla, ''), r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
    RAISE USING MESSAGE = 'p_dataset o p_tabla con formato invalido';
  END IF;

  -- Buffer de resultados de esta ejecucion
  CREATE OR REPLACE TEMP TABLE _dq_tmp AS
  SELECT * FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp` WHERE FALSE;

  FOR regla IN (
    SELECT
      p.nombre_regla, p.periodicidad, p.campo_fecha, p.llave_primaria, p.metrica,
      p.filtro_where, p.umbral_tolerancia, p.severidad, COALESCE(p.notificar, FALSE) AS notificar,
      t AS tipo_regla,
      COALESCE(p.sql_validacion, pl.sql_plantilla) AS sql_base,
      COALESCE(p.operador_evaluacion, pl.operador_defecto) AS operador
    FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas` p
    CROSS JOIN UNNEST(IF(p.tipo_regla IS NULL, ['FRESCURA', 'VOLUMEN'], [UPPER(p.tipo_regla)])) AS t
    LEFT JOIN `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_plantillas_reglas` pl
      ON pl.tipo_regla = t AND COALESCE(pl.activo, TRUE)
    WHERE p.dataset_nombre = p_dataset
      AND p.tabla_nombre   = p_tabla
      AND p.activo = TRUE
  )
  DO
    SET v_id_ejecucion = GENERATE_UUID();
    SET v_inicio       = CURRENT_TIMESTAMP();
    SET v_obs = NULL;  SET v_esp = NULL;  SET v_detalle = NULL;  SET v_fecha_ref = NULL;
    SET v_sql = NULL;
    SET v_operador = regla.operador;
    SET v_umbral   = COALESCE(regla.umbral_tolerancia, 0.75);
    SET v_fecha_esperada = IF(UPPER(regla.periodicidad) = 'INTRADIARIO',
                              CURRENT_DATE('America/Bogota'),
                              DATE_SUB(CURRENT_DATE('America/Bogota'), INTERVAL 1 DAY));

    BEGIN
      IF regla.sql_base IS NULL THEN
        RAISE USING MESSAGE = 'Regla sin sql_validacion ni plantilla activa para su tipo_regla';
      END IF;
      IF regla.campo_fecha IS NOT NULL
         AND NOT REGEXP_CONTAINS(regla.campo_fecha, r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
        RAISE USING MESSAGE = 'campo_fecha con formato invalido';
      END IF;
      IF REGEXP_CONTAINS(CONCAT(COALESCE(regla.filtro_where, ''), ' ', COALESCE(regla.metrica, '')), r'(;|--|/\*)') THEN
        RAISE USING MESSAGE = 'filtro_where o metrica contienen caracteres no permitidos (; -- /*)';
      END IF;

      -- Sustitucion de placeholders
      SET v_sql = regla.sql_base;
      SET v_sql = REPLACE(v_sql, '{{tabla}}', FORMAT('`sb-ecosistemaanalitico-lago.%s.%s`', p_dataset, p_tabla));
      SET v_sql = REPLACE(v_sql, '{{campo_fecha}}', COALESCE(regla.campo_fecha, ''));
      SET v_sql = REPLACE(v_sql, '{{metrica}}', COALESCE(regla.metrica, 'COUNT(1)'));
      SET v_sql = REPLACE(v_sql, '{{filtro}}', COALESCE(regla.filtro_where, '1=1'));
      SET v_sql = REPLACE(v_sql, '{{fecha_esperada}}', CAST(v_fecha_esperada AS STRING));

      -- Solo lectura: debe ser SELECT/WITH, sin ';' y sin DDL/DML
      IF NOT REGEXP_CONTAINS(v_sql, r'^\s*(?i:SELECT|WITH)\b')
         OR REGEXP_CONTAINS(v_sql, r';')
         OR REGEXP_CONTAINS(UPPER(v_sql), r'\b(INSERT|UPDATE|DELETE|MERGE|DROP|CREATE|ALTER|TRUNCATE|GRANT|REVOKE|CALL|EXECUTE|EXPORT|BEGIN)\b') THEN
        RAISE USING MESSAGE = 'El SQL de la regla debe ser una consulta de solo lectura (SELECT/WITH)';
      END IF;

      EXECUTE IMMEDIATE v_sql INTO v_obs, v_esp, v_detalle, v_fecha_ref;

      -- Evaluacion
      IF v_obs IS NULL THEN
        SET v_estado  = 'ALERTA';
        SET v_mensaje = IF(regla.tipo_regla = 'FRESCURA',
                           'La tabla está vacía o el filtro de negocio no arrojó resultados válidos.',
                           'La consulta no devolvió valor observado.');
      ELSE
        SET v_ok = CASE v_operador
                     WHEN '<='        THEN v_obs <= v_esp
                     WHEN '>='        THEN v_obs >= v_esp
                     WHEN '='         THEN v_obs  = v_esp
                     WHEN 'RATIO_MIN' THEN v_obs >= v_esp * v_umbral
                     ELSE NULL
                   END;
        IF v_ok IS NULL THEN
          RAISE USING MESSAGE = 'Operador no soportado o valor_esperado nulo';
        END IF;
        SET v_estado = IF(v_ok, 'OK', 'ALERTA');
        SET v_mensaje = CASE
          WHEN regla.tipo_regla = 'FRESCURA' AND v_ok THEN
            CONCAT('Fecha al día (', CAST(DATE(v_fecha_ref) AS STRING), ').')
          WHEN regla.tipo_regla = 'FRESCURA' THEN
            CONCAT('Datos rezagados (', UPPER(regla.periodicidad), '). El último registro (',
                   CAST(DATE(v_fecha_ref) AS STRING), ') es anterior a la fecha esperada (',
                   CAST(v_fecha_esperada AS STRING), ').')
          WHEN regla.tipo_regla = 'VOLUMEN' AND v_ok THEN
            CONCAT('Volumen estable (reciente ', FORMAT('%.0f', v_obs), ' vs histórico ', FORMAT('%.0f', v_esp), ').')
          WHEN regla.tipo_regla = 'VOLUMEN' THEN
            CONCAT('El promedio reciente (', FORMAT('%.0f', v_obs), ') cayó vs histórico (',
                   FORMAT('%.0f', v_esp), '), por debajo del umbral ', CAST(v_umbral AS STRING), '.')
          ELSE
            CONCAT(IF(v_ok, 'Cumple', 'No cumple'), ': observado=', FORMAT('%.2f', v_obs),
                   ', esperado=', IFNULL(FORMAT('%.2f', v_esp), 'N/A'), ', operador=', v_operador)
        END;
        IF v_detalle IS NOT NULL THEN
          SET v_mensaje = CONCAT(v_mensaje, ' ', v_detalle);
        END IF;
      END IF;

    EXCEPTION WHEN ERROR THEN
      SET v_estado  = 'ERROR';
      SET v_mensaje = CONCAT('Fallo al ejecutar la regla: ', @@error.message);
    END;

    INSERT INTO _dq_tmp (
      id_ejecucion, fecha_ejecucion, nombre_regla, metrica_evaluada, filtro_aplicado,
      dataset_nombre, tabla_nombre, periodicidad_carga, campo_fecha, llave_primaria,
      fecha_maxima_encontrada, promedio_diario_historico, promedio_diario_ultimos_7_dias,
      estado_calidad, mensaje_detalle,
      tipo_regla, valor_observado, valor_esperado, severidad, sql_ejecutado, duracion_ms
    )
    VALUES (
      v_id_ejecucion, CURRENT_DATETIME('America/Bogota'), UPPER(regla.nombre_regla),
      UPPER(COALESCE(regla.metrica, regla.tipo_regla)), COALESCE(regla.filtro_where, '1=1'),
      p_dataset, p_tabla, UPPER(regla.periodicidad), regla.campo_fecha, regla.llave_primaria,
      v_fecha_ref,
      IF(regla.tipo_regla = 'VOLUMEN', v_esp, NULL),
      IF(regla.tipo_regla = 'VOLUMEN', v_obs, NULL),
      v_estado, v_mensaje,
      regla.tipo_regla, v_obs, v_esp, regla.severidad, v_sql,
      TIMESTAMP_DIFF(CURRENT_TIMESTAMP(), v_inicio, MILLISECOND)
    );

    IF v_estado IN ('ALERTA', 'ERROR') AND regla.notificar THEN
      SET v_alertas = CONCAT(v_alertas, '\n- [', v_estado, '] ', regla.nombre_regla,
                             ' (', regla.tipo_regla, '): ', v_mensaje);
    END IF;
  END FOR;

  IF v_modo = 'EJECUTAR' THEN
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp` SELECT * FROM _dq_tmp;

    IF v_alertas != '' THEN
      BEGIN
        SET v_chat_response = `sb-ecosistemaanalitico-lago.oficina_de_datos.notificar_chat`(
          CONCAT('*ALERTA DQ* | ', p_dataset, '.', p_tabla, v_alertas)
        );
      EXCEPTION WHEN ERROR THEN
        -- Un fallo del canal de notificacion no debe tumbar el proceso de carga
        SET v_chat_response = CONCAT('Error al notificar: ', @@error.message);
      END;
    END IF;
  ELSE
    SELECT * FROM _dq_tmp ORDER BY nombre_regla, tipo_regla;
  END IF;
END;
