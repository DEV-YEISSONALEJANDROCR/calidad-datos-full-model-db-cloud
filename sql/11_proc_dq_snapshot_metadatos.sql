-- =====================================================================
-- 11. Foto de metadatos de las tablas del catalogo
--
-- proc_dq_snapshot_tabla(p_dataset, p_tabla)
--   Captura la foto de hoy y sus metricas. NULL = todas (o todas las del dataset).
--   La llama proc_dq_tabla_central al final de cada SP, para la tabla que se acaba de cargar.
-- proc_dq_snapshot_metadatos()
--   Todas las tablas del catalogo. La usa la consulta programada diaria (05:00 Colombia),
--   que cubre las tablas cuyo SP no llama a proc_dq_tabla_central.
--
-- Solo lee metadatos por dataset (__TABLES__ e INFORMATION_SCHEMA limitados a las tablas
-- del catalogo). No usa region-us.INFORMATION_SCHEMA.TABLE_STORAGE: factura ~3 GB por consulta.
-- Idempotente: reemplaza las filas de hoy de las tablas en alcance.
-- Sin transaccion explicita: varios SPs pueden terminar a la vez, y BigQuery encola los DML
-- simples sobre la misma tabla, mientras que dos transacciones concurrentes se abortan.
-- Escribe solo en dq_snapshot_metadatos y dq_metricas_diarias.
-- =====================================================================
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_snapshot_tabla`(
  p_dataset STRING,
  p_tabla   STRING
)
BEGIN
  DECLARE v_proyecto STRING    DEFAULT 'sb-ecosistemaanalitico-lago';
  DECLARE v_hoy      DATE      DEFAULT CURRENT_DATE('America/Bogota');
  DECLARE v_ahora    TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
  DECLARE v_alcance  ARRAY<STRING>;

  IF (p_dataset IS NOT NULL AND NOT REGEXP_CONTAINS(p_dataset, r'^[A-Za-z_][A-Za-z0-9_]*$'))
     OR (p_tabla IS NOT NULL AND NOT REGEXP_CONTAINS(p_tabla, r'^[A-Za-z_][A-Za-z0-9_]*$')) THEN
    RAISE USING MESSAGE = 'p_dataset o p_tabla con formato invalido';
  END IF;

  CREATE TEMP TABLE _cat AS
  SELECT dataset_nombre, tabla_nombre
  FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_catalogo_tablas`
  WHERE activo
    AND (p_dataset IS NULL OR dataset_nombre = p_dataset)
    AND (p_tabla   IS NULL OR tabla_nombre   = p_tabla);

  SET v_alcance = ARRAY(SELECT CONCAT(dataset_nombre, '.', tabla_nombre) FROM _cat);

  -- 1. Metadatos, una consulta por dataset y por vista de metadatos
  CREATE TEMP TABLE _meta (
    dataset_nombre STRING, tabla_nombre STRING, tipo_tabla STRING, total_filas INT64,
    bytes_logicos INT64, ultima_modificacion TIMESTAMP, num_particiones INT64,
    num_columnas INT64, hash_esquema STRING);

  FOR ds IN (SELECT DISTINCT dataset_nombre FROM _cat)
  DO
    IF NOT REGEXP_CONTAINS(ds.dataset_nombre, r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
      RAISE USING MESSAGE = FORMAT('dataset con formato invalido: %s', ds.dataset_nombre);
    END IF;
    EXECUTE IMMEDIATE FORMAT("""
      INSERT INTO _meta
      WITH c AS (SELECT tabla_nombre FROM _cat WHERE dataset_nombre = @ds),
      t AS (
        SELECT table_id, row_count, size_bytes, TIMESTAMP_MILLIS(last_modified_time) AS ult
        FROM `%s.%s.__TABLES__`
        WHERE table_id IN (SELECT tabla_nombre FROM c)),
      ty AS (
        SELECT table_name, table_type
        FROM `%s.%s`.INFORMATION_SCHEMA.TABLES
        WHERE table_name IN (SELECT tabla_nombre FROM c)),
      co AS (
        SELECT table_name, COUNT(*) AS n,
          CAST(FARM_FINGERPRINT(STRING_AGG(CONCAT(column_name, ':', data_type), ',' ORDER BY ordinal_position)) AS STRING) AS h
        FROM `%s.%s`.INFORMATION_SCHEMA.COLUMNS
        WHERE table_name IN (SELECT tabla_nombre FROM c)
        GROUP BY table_name),
      pa AS (
        SELECT table_name, COUNTIF(partition_id NOT IN ('__NULL__', '__UNPARTITIONED__')) AS n
        FROM `%s.%s`.INFORMATION_SCHEMA.PARTITIONS
        WHERE table_name IN (SELECT tabla_nombre FROM c)
        GROUP BY table_name)
      SELECT @ds, t.table_id, ty.table_type, t.row_count, t.size_bytes, t.ult, pa.n, co.n, co.h
      FROM t
      LEFT JOIN ty ON ty.table_name = t.table_id
      LEFT JOIN co ON co.table_name = t.table_id
      LEFT JOIN pa ON pa.table_name = t.table_id
    """, v_proyecto, ds.dataset_nombre, v_proyecto, ds.dataset_nombre,
         v_proyecto, ds.dataset_nombre, v_proyecto, ds.dataset_nombre)
    USING ds.dataset_nombre AS ds;
  END FOR;

  CREATE TEMP TABLE _snap AS
  SELECT v_hoy AS fecha, v_ahora AS capturado_en, c.dataset_nombre, c.tabla_nombre,
         m.tabla_nombre IS NOT NULL AS encontrada, m.tipo_tabla, m.total_filas, m.bytes_logicos,
         m.num_particiones, m.ultima_modificacion, m.num_columnas, m.hash_esquema
  FROM _cat c
  LEFT JOIN _meta m USING (dataset_nombre, tabla_nombre);

  -- 2. Foto del dia (reemplaza solo las tablas en alcance)
  DELETE FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
  WHERE fecha = v_hoy AND CONCAT(dataset_nombre, '.', tabla_nombre) IN UNNEST(v_alcance);

  INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
    (fecha, capturado_en, dataset_nombre, tabla_nombre, encontrada, tipo_tabla, total_filas,
     bytes_logicos, num_particiones, ultima_modificacion, num_columnas, hash_esquema)
  SELECT fecha, capturado_en, dataset_nombre, tabla_nombre, encontrada, tipo_tabla, total_filas,
         bytes_logicos, num_particiones, ultima_modificacion, num_columnas, hash_esquema
  FROM _snap;

  -- 3. Metricas del dia, comparando con la foto previa mas reciente de cada tabla (max. 7 dias)
  DELETE FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias`
  WHERE fecha = v_hoy AND CONCAT(dataset_nombre, '.', tabla_nombre) IN UNNEST(v_alcance);

  INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias`
    (fecha, dataset_nombre, tabla_nombre, metrica, valor, calculado_en)
  WITH previo AS (
    SELECT dataset_nombre, tabla_nombre, total_filas, hash_esquema
    FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
    WHERE fecha < v_hoy AND fecha >= DATE_SUB(v_hoy, INTERVAL 7 DAY) AND encontrada
      AND CONCAT(dataset_nombre, '.', tabla_nombre) IN UNNEST(v_alcance)
    QUALIFY ROW_NUMBER() OVER (PARTITION BY dataset_nombre, tabla_nombre ORDER BY fecha DESC) = 1
  ),
  base AS (
    SELECT s.*, p.total_filas AS filas_previas, p.hash_esquema AS hash_previo
    FROM _snap s
    LEFT JOIN previo p USING (dataset_nombre, tabla_nombre)
    WHERE s.encontrada
  )
  SELECT v_hoy, dataset_nombre, tabla_nombre, m.metrica, m.valor, v_ahora
  FROM base, UNNEST([
    STRUCT('total_filas' AS metrica, CAST(total_filas AS FLOAT64) AS valor),
    STRUCT('bytes_logicos', CAST(bytes_logicos AS FLOAT64)),
    STRUCT('horas_desde_modificacion', TIMESTAMP_DIFF(v_ahora, ultima_modificacion, MINUTE) / 60),
    STRUCT('delta_filas', CAST(total_filas - filas_previas AS FLOAT64)),
    STRUCT('cambio_esquema', IF(hash_previo IS NULL OR hash_esquema IS NULL, NULL,
                                IF(hash_previo = hash_esquema, 0.0, 1.0)))
  ]) AS m
  WHERE m.valor IS NOT NULL;

  SELECT v_hoy AS fecha, COUNT(*) AS tablas_en_alcance, COUNTIF(encontrada) AS encontradas,
         COUNTIF(NOT encontrada) AS no_encontradas,
         COUNTIF(encontrada AND hash_esquema IS NULL) AS sin_huella_esquema
  FROM _snap;
END;

-- Todas las tablas del catalogo (la llama la consulta programada diaria; su firma no cambia)
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_snapshot_metadatos`()
BEGIN
  CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_snapshot_tabla`(NULL, NULL);
END;
