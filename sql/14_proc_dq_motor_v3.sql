-- =====================================================================
-- 14. Motor de calidad v3
--
-- CALL oficina_de_datos.proc_dq_motor_v3(dataset, tabla, modo)
--   dataset, tabla : NULL evalua todas las tablas del catalogo (o todas las del dataset)
--   modo 'EJECUTAR'     : guarda en dq_resultados_sp (mismo log del v2, mensaje con prefijo [v3])
--                         y devuelve un resumen por estado
--   modo 'SIMULAR'      : no guarda; devuelve el detalle
--   modo 'SIMULAR_TODO' : como SIMULAR, pero tambien evalua las reglas inactivas por datos
--                         PENDIENTE, con valores supuestos (columna valores_por_defecto)
--
-- Reglas: dq_reglas_yaml (cargada desde los YAML). Tipos evaluados:
--   FRESCURA_CARGA  <dataset>.__TABLES__.last_modified_time frente a la hora y dias de SLA
--   FRESCURA_DATO   fecha maxima del campo: desde INFORMATION_SCHEMA.PARTITIONS si es la
--                   columna de particion diaria; si no, MAX acotado a los ultimos dias
--   VOLUMEN_BANDA   mediana +- k * 1.4826 * MAD del mismo dia de la semana (dq_metricas_diarias)
--   CAMBIO_ESQUEMA  huella de columnas frente a la foto anterior (dq_metricas_diarias)
--   LEGACY          no se evalua: la sigue evaluando proc_dq_motor_v2
--   NULIDAD, UNICIDAD, CUSTOM: aun no implementados (quedan SIN_DATOS)
--
-- Solo lee metadatos, salvo FRESCURA_DATO por consulta. No notifica (eso es del despachador).
-- No modifica ninguna tabla _full, SP ni objeto del motor v2.
-- =====================================================================
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v3`(
  p_dataset STRING,
  p_tabla   STRING,
  p_modo    STRING
)
BEGIN
  DECLARE v_proyecto     STRING    DEFAULT 'sb-ecosistemaanalitico-lago';
  DECLARE v_modo         STRING    DEFAULT UPPER(COALESCE(p_modo, 'EJECUTAR'));
  DECLARE v_id           STRING    DEFAULT GENERATE_UUID();
  DECLARE v_ahora        TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
  DECLARE v_ahora_local  DATETIME  DEFAULT CURRENT_DATETIME('America/Bogota');
  DECLARE v_hoy          DATE      DEFAULT CURRENT_DATE('America/Bogota');
  DECLARE v_min_puntos   INT64     DEFAULT 4;
  DECLARE v_ventana_dias INT64     DEFAULT 31;   -- holgura del filtro de FRESCURA_DATO
  DECLARE v_todo         BOOL;
  -- variables de FRESCURA_DATO
  DECLARE v_inicio       TIMESTAMP;
  DECLARE v_tipo_col     STRING;
  DECLARE v_es_particion BOOL;
  DECLARE v_sql          STRING;
  DECLARE v_max          DATE;
  DECLARE v_rezago       INT64;
  DECLARE v_defecto      STRING;
  DECLARE v_estado       STRING;
  DECLARE v_mensaje      STRING;
  DECLARE v_desde        STRING;
  DECLARE v_hasta        STRING;
  DECLARE v_part         STRING;
  DECLARE v_part_inicio  DATE;
  DECLARE v_fuente       STRING;

  -- ---------------------------------------------------------------
  -- 0. Validaciones de entrada (los identificadores se usan en SQL dinamico)
  -- ---------------------------------------------------------------
  IF v_modo NOT IN ('EJECUTAR', 'SIMULAR', 'SIMULAR_TODO') THEN
    RAISE USING MESSAGE = 'p_modo debe ser EJECUTAR, SIMULAR o SIMULAR_TODO';
  END IF;
  IF (p_dataset IS NOT NULL AND NOT REGEXP_CONTAINS(p_dataset, r'^[A-Za-z_][A-Za-z0-9_]*$'))
     OR (p_tabla IS NOT NULL AND NOT REGEXP_CONTAINS(p_tabla, r'^[A-Za-z_][A-Za-z0-9_]*$')) THEN
    RAISE USING MESSAGE = 'p_dataset o p_tabla con formato invalido';
  END IF;
  SET v_todo = (v_modo = 'SIMULAR_TODO');

  CREATE TEMP TABLE _res (
    id_ejecucion STRING, ejecutado_en TIMESTAMP, fecha DATE, dataset_nombre STRING, tabla_nombre STRING,
    nombre_regla STRING, tipo_regla STRING, estado STRING, severidad STRING,
    valor_observado FLOAT64, valor_esperado FLOAT64, limite_inferior FLOAT64, limite_superior FLOAT64,
    puntos_baseline INT64, fecha_referencia TIMESTAMP, mensaje STRING, valores_por_defecto STRING,
    sql_ejecutado STRING, duracion_ms INT64, version_git STRING);

  -- Reglas en alcance. Inactivas por PENDIENTE solo en SIMULAR_TODO. LEGACY queda fuera (v2).
  CREATE TEMP TABLE _reglas AS
  SELECT r.*, CONCAT(r.dataset_nombre, '.', r.tabla_nombre) AS tabla_completa
  FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_reglas_yaml` r
  WHERE (p_dataset IS NULL OR r.dataset_nombre = p_dataset)
    AND (p_tabla   IS NULL OR r.tabla_nombre   = p_tabla)
    AND r.tipo_regla != 'LEGACY'
    AND (r.activo OR (v_todo AND r.pendiente_de IS NOT NULL));

  CREATE TEMP TABLE _exc AS
  SELECT fecha, alcance
  FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_calendario_excepciones`
  WHERE fecha BETWEEN DATE_SUB(v_hoy, INTERVAL 63 DAY) AND v_hoy;

  -- Metadatos por dataset, solo de los datasets que lo necesitan (consultas pequenas).
  -- Se evita region-us.INFORMATION_SCHEMA.TABLE_STORAGE: escanea ~3 GB aunque se filtre.
  CREATE TEMP TABLE _carga (dataset_nombre STRING, tabla_nombre STRING, ult TIMESTAMP);
  CREATE TEMP TABLE _cols (dataset_nombre STRING, tabla_nombre STRING, columna STRING, tipo STRING, es_particion BOOL);

  FOR ds IN (
    SELECT dataset_nombre,
      LOGICAL_OR(tipo_regla = 'FRESCURA_CARGA') AS usa_carga,
      LOGICAL_OR(tipo_regla = 'FRESCURA_DATO'
                 AND JSON_VALUE(parametros, '$.campo_fecha_origen') IS DISTINCT FROM 'regla_legacy') AS usa_cols
    FROM _reglas
    WHERE tipo_regla IN ('FRESCURA_CARGA', 'FRESCURA_DATO')
    GROUP BY dataset_nombre
  )
  DO
    IF NOT REGEXP_CONTAINS(ds.dataset_nombre, r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
      RAISE USING MESSAGE = FORMAT('dataset con formato invalido: %s', ds.dataset_nombre);
    END IF;
    IF ds.usa_carga THEN
      EXECUTE IMMEDIATE FORMAT("""
        INSERT INTO _carga
        SELECT '%s', table_id, TIMESTAMP_MILLIS(last_modified_time)
        FROM `%s.%s.__TABLES__`
      """, ds.dataset_nombre, v_proyecto, ds.dataset_nombre);
    END IF;
    IF ds.usa_cols THEN
      EXECUTE IMMEDIATE FORMAT("""
        INSERT INTO _cols
        SELECT '%s', c.table_name, LOWER(c.column_name), c.data_type, c.is_partitioning_column = 'YES'
        FROM `%s.%s`.INFORMATION_SCHEMA.COLUMNS c
        WHERE c.table_name IN (SELECT tabla_nombre FROM _reglas
                               WHERE dataset_nombre = '%s' AND tipo_regla = 'FRESCURA_DATO')
      """, ds.dataset_nombre, v_proyecto, ds.dataset_nombre, ds.dataset_nombre);
    END IF;
  END FOR;

  -- ---------------------------------------------------------------
  -- 1. FRESCURA_CARGA (una sola consulta de metadatos)
  -- ---------------------------------------------------------------
  INSERT INTO _res
  WITH r AS (
    SELECT *,
      ['D', 'L', 'M', 'X', 'J', 'V', 'S'][OFFSET(EXTRACT(DAYOFWEEK FROM v_hoy) - 1)]
        IN UNNEST(SPLIT(IFNULL(sla_dias, ''), ',')) AS dia_aplica,
      SAFE.PARSE_TIME('%H:%M', sla_hora) AS hora_sla,
      EXISTS (SELECT 1 FROM _exc e WHERE e.fecha = v_hoy AND e.alcance IN ('GLOBAL', tabla_completa)) AS es_excepcion
    FROM _reglas WHERE tipo_regla = 'FRESCURA_CARGA'
  ),
  st AS (
    SELECT dataset_nombre AS table_schema, tabla_nombre AS table_name, ult FROM _carga
  ),
  ev AS (
    SELECT r.*, st.ult,
      CASE
        WHEN r.hora_sla IS NULL OR r.sla_dias IS NULL THEN 'SIN_DATOS'
        WHEN st.ult IS NULL                           THEN 'ALERTA'
        WHEN r.es_excepcion                           THEN 'NO_APLICA'
        WHEN NOT r.dia_aplica                         THEN 'NO_APLICA'
        WHEN DATE(st.ult, 'America/Bogota') = v_hoy   THEN 'OK'
        WHEN TIME(v_ahora_local) < r.hora_sla         THEN 'NO_APLICA'
        ELSE 'ALERTA'
      END AS estado
    FROM r LEFT JOIN st ON st.table_schema = r.dataset_nombre AND st.table_name = r.tabla_nombre
  )
  SELECT
    v_id, v_ahora, v_hoy, dataset_nombre, tabla_nombre, nombre_regla, tipo_regla, estado, severidad,
    ROUND(TIMESTAMP_DIFF(v_ahora, ult, MINUTE) / 60, 2) AS valor_observado,
    CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS INT64),
    ult,
    CASE
      WHEN estado = 'SIN_DATOS' THEN 'Falta definir sla.hora_limite y sla.dias en el YAML.'
      WHEN ult IS NULL THEN 'La tabla no aparece en los metadatos del dataset (eliminada o renombrada).'
      WHEN es_excepcion THEN 'Hoy esta en el calendario de excepciones.'
      WHEN NOT dia_aplica THEN CONCAT('Hoy no es dia de carga segun el SLA (', sla_dias, ').')
      WHEN estado = 'OK' THEN CONCAT('Cargada hoy a las ', FORMAT_TIMESTAMP('%H:%M', ult, 'America/Bogota'), '.')
      WHEN estado = 'NO_APLICA' THEN CONCAT('Aun no vence el SLA (', sla_hora, '). Ultima carga: ',
                                            FORMAT_TIMESTAMP('%Y-%m-%d %H:%M', ult, 'America/Bogota'), '.')
      ELSE CONCAT('No se cargo hoy y vencio el SLA (', sla_hora, '). Ultima carga: ',
                  FORMAT_TIMESTAMP('%Y-%m-%d %H:%M', ult, 'America/Bogota'), '.')
    END,
    CAST(NULL AS STRING), '__TABLES__.last_modified_time', CAST(NULL AS INT64), version_git
  FROM ev;

  -- ---------------------------------------------------------------
  -- 2. VOLUMEN_BANDA (sobre dq_metricas_diarias, tabla pequena)
  -- ---------------------------------------------------------------
  INSERT INTO _res
  WITH r AS (
    SELECT *,
      COALESCE(JSON_VALUE(parametros, '$.metrica'), IF(v_todo, 'total_filas', NULL)) AS metrica,
      IF(JSON_VALUE(parametros, '$.metrica') IS NULL AND v_todo, 'metrica=total_filas', NULL) AS defecto,
      SAFE_CAST(JSON_VALUE(parametros, '$.k') AS FLOAT64) AS k,
      SAFE_CAST(JSON_VALUE(parametros, '$.piso_relativo') AS FLOAT64) AS piso,
      COALESCE(SAFE_CAST(JSON_VALUE(parametros, '$.semanas_baseline') AS INT64), 8) AS semanas,
      EXISTS (SELECT 1 FROM _exc e WHERE e.fecha = v_hoy AND e.alcance IN ('GLOBAL', tabla_completa)) AS es_excepcion
    FROM _reglas WHERE tipo_regla = 'VOLUMEN_BANDA'
  ),
  m AS (
    SELECT dataset_nombre, tabla_nombre, metrica, fecha, valor
    FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias`
    WHERE fecha BETWEEN DATE_SUB(v_hoy, INTERVAL 56 DAY) AND v_hoy
      AND metrica IN ('total_filas', 'delta_filas')
  ),
  hist AS (
    SELECT r.dataset_nombre, r.tabla_nombre, r.nombre_regla, m.valor
    FROM r JOIN m
      ON m.dataset_nombre = r.dataset_nombre AND m.tabla_nombre = r.tabla_nombre AND m.metrica = r.metrica
    WHERE m.fecha < v_hoy
      AND m.fecha >= DATE_SUB(v_hoy, INTERVAL 7 * r.semanas DAY)
      AND EXTRACT(DAYOFWEEK FROM m.fecha) = EXTRACT(DAYOFWEEK FROM v_hoy)
      AND NOT EXISTS (SELECT 1 FROM _exc e WHERE e.fecha = m.fecha AND e.alcance IN ('GLOBAL', r.tabla_completa))
  ),
  med AS (
    SELECT DISTINCT dataset_nombre, tabla_nombre, nombre_regla,
      PERCENTILE_CONT(valor, 0.5) OVER (PARTITION BY dataset_nombre, tabla_nombre, nombre_regla) AS mediana,
      COUNT(*) OVER (PARTITION BY dataset_nombre, tabla_nombre, nombre_regla) AS n
    FROM hist
  ),
  mad AS (
    SELECT DISTINCT h.dataset_nombre, h.tabla_nombre, h.nombre_regla,
      PERCENTILE_CONT(ABS(h.valor - d.mediana), 0.5) OVER (PARTITION BY h.dataset_nombre, h.tabla_nombre, h.nombre_regla) AS mad
    FROM hist h JOIN med d USING (dataset_nombre, tabla_nombre, nombre_regla)
  ),
  ev AS (
    SELECT r.*, hoy.valor AS valor, d.mediana, IFNULL(d.n, 0) AS n,
      d.mediana - r.k * 1.4826 * a.mad AS inf,
      d.mediana + r.k * 1.4826 * a.mad AS sup,
      IF(d.mediana = 0, IF(hoy.valor = 0, 0, 1), SAFE_DIVIDE(ABS(hoy.valor - d.mediana), ABS(d.mediana))) AS desviacion
    FROM r
    LEFT JOIN m hoy
      ON hoy.dataset_nombre = r.dataset_nombre AND hoy.tabla_nombre = r.tabla_nombre
     AND hoy.metrica = r.metrica AND hoy.fecha = v_hoy
    LEFT JOIN med d ON d.dataset_nombre = r.dataset_nombre AND d.tabla_nombre = r.tabla_nombre AND d.nombre_regla = r.nombre_regla
    LEFT JOIN mad a ON a.dataset_nombre = r.dataset_nombre AND a.tabla_nombre = r.tabla_nombre AND a.nombre_regla = r.nombre_regla
  ),
  ev2 AS (
    SELECT *,
      CASE
        WHEN metrica IS NULL OR k IS NULL OR piso IS NULL THEN 'SIN_DATOS'
        WHEN es_excepcion THEN 'NO_APLICA'
        WHEN valor IS NULL THEN 'SIN_DATOS'
        WHEN n < v_min_puntos THEN 'SIN_HISTORIA'
        WHEN (valor < inf OR valor > sup) AND desviacion >= piso THEN 'ALERTA'
        ELSE 'OK'
      END AS estado
    FROM ev
  )
  SELECT
    v_id, v_ahora, v_hoy, dataset_nombre, tabla_nombre, nombre_regla, tipo_regla, estado, severidad,
    valor, mediana, inf, sup, n, CAST(NULL AS TIMESTAMP),
    CASE estado
      WHEN 'SIN_DATOS' THEN IF(metrica IS NULL, 'Falta definir carga.modo en el YAML (define la metrica).',
                              IF(k IS NULL OR piso IS NULL, 'Parametros k o piso_relativo invalidos.',
                                 CONCAT('No hay ', metrica, ' de hoy (el snapshot no corrio o falta el dia anterior).')))
      WHEN 'NO_APLICA' THEN 'Hoy esta en el calendario de excepciones.'
      WHEN 'SIN_HISTORIA' THEN FORMAT('Hay %d de %d dias comparables (mismo dia de la semana); se requieren %d.', n, semanas, v_min_puntos)
      WHEN 'ALERTA' THEN FORMAT('%s = %.0f fuera de la banda [%.0f, %.0f] (mediana %.0f, desviacion %.0f%%).',
                               metrica, valor, inf, sup, mediana, 100 * desviacion)
      ELSE FORMAT('%s = %.0f dentro de lo esperado (mediana %.0f, banda [%.0f, %.0f]).', metrica, valor, mediana, inf, sup)
    END,
    defecto, 'dq_metricas_diarias', CAST(NULL AS INT64), version_git
  FROM ev2;

  -- ---------------------------------------------------------------
  -- 3. CAMBIO_ESQUEMA (sobre dq_metricas_diarias)
  -- ---------------------------------------------------------------
  INSERT INTO _res
  SELECT
    v_id, v_ahora, v_hoy, r.dataset_nombre, r.tabla_nombre, r.nombre_regla, r.tipo_regla,
    CASE WHEN m.valor IS NULL THEN 'SIN_HISTORIA' WHEN m.valor = 1 THEN 'ALERTA' ELSE 'OK' END,
    r.severidad, m.valor, CAST(0 AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS INT64), CAST(NULL AS TIMESTAMP),
    CASE WHEN m.valor IS NULL THEN 'Aun no hay una foto anterior con la cual comparar el esquema.'
         WHEN m.valor = 1 THEN 'Cambiaron los nombres, tipos u orden de las columnas frente a la foto anterior.'
         ELSE 'El esquema no cambio.' END,
    CAST(NULL AS STRING), 'dq_metricas_diarias', CAST(NULL AS INT64), r.version_git
  FROM _reglas r
  LEFT JOIN `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias` m
    ON m.fecha = v_hoy AND m.metrica = 'cambio_esquema'
   AND m.dataset_nombre = r.dataset_nombre AND m.tabla_nombre = r.tabla_nombre
  WHERE r.tipo_regla = 'CAMBIO_ESQUEMA';

  -- ---------------------------------------------------------------
  -- 4. Tipos aun no implementados en v3
  -- ---------------------------------------------------------------
  INSERT INTO _res
  SELECT v_id, v_ahora, v_hoy, dataset_nombre, tabla_nombre, nombre_regla, tipo_regla, 'SIN_DATOS', severidad,
         NULL, NULL, NULL, NULL, NULL, NULL,
         CONCAT('El tipo ', tipo_regla, ' aun no lo evalua el motor v3.'), NULL, NULL, NULL, version_git
  FROM _reglas
  WHERE tipo_regla NOT IN ('FRESCURA_CARGA', 'VOLUMEN_BANDA', 'CAMBIO_ESQUEMA', 'FRESCURA_DATO');

  -- ---------------------------------------------------------------
  -- 5. FRESCURA_DATO (una regla a la vez, aislada: si falla queda ERROR y sigue)
  -- ---------------------------------------------------------------
  FOR regla IN (
    SELECT *,
      JSON_VALUE(parametros, '$.campo_fecha') AS campo,
      JSON_VALUE(parametros, '$.campo_fecha_origen') AS origen,
      SAFE_CAST(JSON_VALUE(parametros, '$.rezago_maximo_dias') AS INT64) AS rezago
    FROM _reglas WHERE tipo_regla = 'FRESCURA_DATO'
    ORDER BY dataset_nombre, tabla_nombre
  )
  DO
    SET v_inicio = CURRENT_TIMESTAMP();
    SET v_sql = NULL;
    SET v_max = NULL;
    SET v_tipo_col = NULL;
    SET v_es_particion = NULL;
    SET v_mensaje = NULL;
    SET v_part = NULL;
    SET v_part_inicio = NULL;
    SET v_fuente = NULL;
    SET v_rezago  = COALESCE(regla.rezago, IF(v_todo, 1, NULL));
    SET v_defecto = IF(regla.rezago IS NULL AND v_todo, 'rezago_maximo_dias=1', NULL);
    BEGIN
      IF regla.origen = 'regla_legacy' THEN
        SET v_estado  = 'CUBIERTA_V2';
        SET v_mensaje = CONCAT('La frescura de ', regla.campo, ' ya la evalua proc_dq_motor_v2 (regla legacy); no se repite el escaneo.');
      ELSEIF v_rezago IS NULL THEN
        SET v_estado  = 'SIN_DATOS';
        SET v_mensaje = 'Falta definir rezago_maximo_dias en el YAML.';
      ELSE
        IF NOT REGEXP_CONTAINS(COALESCE(regla.campo, ''), r'^[A-Za-z_][A-Za-z0-9_]*$')
           OR NOT REGEXP_CONTAINS(regla.dataset_nombre, r'^[A-Za-z_][A-Za-z0-9_]*$')
           OR NOT REGEXP_CONTAINS(regla.tabla_nombre, r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
          RAISE USING MESSAGE = 'campo_fecha, dataset o tabla con formato invalido';
        END IF;

        SET (v_tipo_col, v_es_particion) = (
          SELECT AS STRUCT ANY_VALUE(tipo), ANY_VALUE(es_particion)
          FROM _cols
          WHERE dataset_nombre = regla.dataset_nombre AND tabla_nombre = regla.tabla_nombre
            AND columna = LOWER(regla.campo));

        IF v_tipo_col IS NULL THEN
          SET v_estado  = 'SIN_DATOS';
          SET v_mensaje = CONCAT('La columna ', regla.campo, ' no existe en la tabla.');
        ELSEIF v_tipo_col NOT IN ('DATE', 'DATETIME', 'TIMESTAMP') THEN
          SET v_estado  = 'SIN_DATOS';
          SET v_mensaje = CONCAT('La columna ', regla.campo, ' es ', v_tipo_col, '; se requiere DATE, DATETIME o TIMESTAMP.');
        ELSE
          -- 5a. Columna de particion: ultima particion con filas, desde metadatos (sin escanear datos).
          --     Diaria u horaria: esa es la fecha maxima. Mensual o anual: acota el MAX de 5b.
          IF v_es_particion THEN
            SET v_sql = FORMAT("""
              SELECT MAX(partition_id)
              FROM `%s.%s`.INFORMATION_SCHEMA.PARTITIONS
              WHERE table_name = @t AND total_rows > 0
                AND REGEXP_CONTAINS(partition_id, r'^[0-9]{4}([0-9]{2}){0,3}$')
                AND partition_id <= SUBSTR(@ahora, 1, LENGTH(partition_id))
            """, v_proyecto, regla.dataset_nombre);
            EXECUTE IMMEDIATE v_sql INTO v_part USING regla.tabla_nombre AS t, FORMAT_DATETIME('%Y%m%d%H', v_ahora_local) AS ahora;
            IF LENGTH(v_part) >= 8 THEN
              SET v_max = PARSE_DATE('%Y%m%d', SUBSTR(v_part, 1, 8));
              SET v_fuente = 'INFORMATION_SCHEMA.PARTITIONS';
            ELSEIF v_part IS NOT NULL THEN
              SET v_part_inicio = PARSE_DATE('%Y%m%d', RPAD(v_part, 8, '01'));
            END IF;
          END IF;
          -- 5b. MAX acotado: desde el inicio de la ultima particion (mensual/anual) o una ventana reciente
          IF v_max IS NULL THEN
            SET v_fuente = IF(v_part_inicio IS NULL, 'consulta acotada a una ventana reciente',
                              CONCAT('consulta acotada a la ultima particion (', v_part, ')'));
            SET v_desde = CAST(COALESCE(v_part_inicio, DATE_SUB(v_hoy, INTERVAL v_rezago + v_ventana_dias DAY)) AS STRING);
            SET v_hasta = IF(v_tipo_col = 'DATE', CAST(v_hoy AS STRING), FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', v_ahora_local));
            SET v_sql = FORMAT("""
              SELECT CAST(MAX(%s) AS DATE)
              FROM `%s.%s.%s`
              WHERE %s >= %s '%s' AND %s <= %s '%s'
            """, regla.campo, v_proyecto, regla.dataset_nombre, regla.tabla_nombre,
                 regla.campo, v_tipo_col, v_desde, regla.campo, v_tipo_col, v_hasta);
            EXECUTE IMMEDIATE v_sql INTO v_max;
          END IF;

          IF v_max IS NULL THEN
            SET v_estado  = 'ALERTA';
            SET v_mensaje = FORMAT('No hay registros con %s desde el %s.', regla.campo, v_desde);
          ELSEIF DATE_DIFF(v_hoy, v_max, DAY) <= v_rezago THEN
            SET v_estado  = 'OK';
            SET v_mensaje = FORMAT('Ultimo dato del %t (rezago %d dias, maximo %d).', v_max, DATE_DIFF(v_hoy, v_max, DAY), v_rezago);
          ELSE
            SET v_estado  = 'ALERTA';
            SET v_mensaje = FORMAT('Datos rezagados: ultimo dato del %t (rezago %d dias, maximo %d).', v_max, DATE_DIFF(v_hoy, v_max, DAY), v_rezago);
          END IF;
          SET v_mensaje = CONCAT(v_mensaje, ' Fuente: ', v_fuente, '.');
        END IF;
      END IF;
    EXCEPTION WHEN ERROR THEN
      SET v_estado  = 'ERROR';
      SET v_mensaje = CONCAT('Fallo al evaluar la regla: ', @@error.message);
    END;

    INSERT INTO _res VALUES (
      v_id, v_ahora, v_hoy, regla.dataset_nombre, regla.tabla_nombre, regla.nombre_regla, regla.tipo_regla,
      v_estado, regla.severidad,
      IF(v_max IS NULL, NULL, CAST(DATE_DIFF(v_hoy, v_max, DAY) AS FLOAT64)), CAST(v_rezago AS FLOAT64),
      NULL, NULL, NULL, IF(v_max IS NULL, NULL, TIMESTAMP(v_max)),
      v_mensaje, v_defecto, v_sql, TIMESTAMP_DIFF(CURRENT_TIMESTAMP(), v_inicio, MILLISECOND), regla.version_git
    );
  END FOR;

  -- ---------------------------------------------------------------
  -- 6. Salida
  -- ---------------------------------------------------------------
  IF v_modo = 'EJECUTAR' THEN
    -- Mismo log que el motor v2. Columnas propias del v2 (filtro, periodicidad, promedios) quedan NULL;
    -- la banda de volumen y los dias comparables van en mensaje_detalle.
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp` (
      id_ejecucion, fecha_ejecucion, nombre_regla, metrica_evaluada, dataset_nombre, tabla_nombre,
      fecha_maxima_encontrada, estado_calidad, mensaje_detalle,
      tipo_regla, valor_observado, valor_esperado, severidad, sql_ejecutado, duracion_ms)
    SELECT
      GENERATE_UUID(), DATETIME(ejecutado_en, 'America/Bogota'), UPPER(nombre_regla), UPPER(tipo_regla),
      dataset_nombre, tabla_nombre, fecha_referencia, estado,
      CONCAT('[v3] ', mensaje, IFNULL(CONCAT(' Version reglas: ', version_git, '.'), '')),
      tipo_regla, valor_observado, valor_esperado, severidad, sql_ejecutado, duracion_ms
    FROM _res;
    SELECT v_id AS id_ejecucion, estado, COUNT(*) AS reglas FROM _res GROUP BY estado ORDER BY estado;
  ELSE
    SELECT * FROM _res ORDER BY dataset_nombre, tabla_nombre, tipo_regla, nombre_regla;
  END IF;
END;
