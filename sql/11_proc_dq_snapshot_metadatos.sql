-- =====================================================================
-- 11. proc_dq_snapshot_metadatos()
-- Captura la foto diaria de metadatos de las tablas activas de dq_catalogo_tablas
-- y calcula sus metricas diarias. Solo lee INFORMATION_SCHEMA (metadatos, sin escanear
-- datos de negocio) y escribe unicamente en dq_snapshot_metadatos y dq_metricas_diarias.
-- Es idempotente: si se ejecuta dos veces el mismo dia, reemplaza las filas de ese dia.
-- No modifica ninguna tabla _full ni ningun SP existente.
-- =====================================================================
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_snapshot_metadatos`()
BEGIN
  DECLARE v_proyecto STRING    DEFAULT 'sb-ecosistemaanalitico-lago';
  DECLARE v_hoy      DATE      DEFAULT CURRENT_DATE('America/Bogota');
  DECLARE v_ahora    TIMESTAMP DEFAULT CURRENT_TIMESTAMP();

  -- 1. Huella de esquema por dataset (INFORMATION_SCHEMA.COLUMNS solo existe a nivel de dataset)
  CREATE TEMP TABLE _hashes (
    dataset_nombre STRING, tabla_nombre STRING, num_columnas INT64, hash_esquema STRING);

  FOR ds IN (
    SELECT DISTINCT dataset_nombre
    FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_catalogo_tablas`
    WHERE activo
  )
  DO
    -- el nombre se interpola en SQL dinamico: solo se acepta un identificador valido
    IF NOT REGEXP_CONTAINS(ds.dataset_nombre, r'^[A-Za-z_][A-Za-z0-9_]*$') THEN
      RAISE USING MESSAGE = FORMAT('dataset con formato invalido: %s', ds.dataset_nombre);
    END IF;
    EXECUTE IMMEDIATE FORMAT("""
      INSERT INTO _hashes
      SELECT '%s', table_name, COUNT(*),
             CAST(FARM_FINGERPRINT(STRING_AGG(CONCAT(column_name, ':', data_type), ',' ORDER BY ordinal_position)) AS STRING)
      FROM `%s.%s`.INFORMATION_SCHEMA.COLUMNS
      GROUP BY table_name
    """, ds.dataset_nombre, v_proyecto, ds.dataset_nombre);
  END FOR;

  -- 2. Foto de almacenamiento (una sola consulta de metadatos para todas las tablas)
  CREATE TEMP TABLE _snap AS
  SELECT
    v_hoy AS fecha, v_ahora AS capturado_en, c.dataset_nombre, c.tabla_nombre,
    s.table_name IS NOT NULL AS encontrada,
    s.table_type AS tipo_tabla,
    s.total_rows AS total_filas,
    s.total_logical_bytes AS bytes_logicos,
    s.total_partitions AS num_particiones,
    s.storage_last_modified_time AS ultima_modificacion,
    h.num_columnas, h.hash_esquema
  FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_catalogo_tablas` c
  LEFT JOIN `region-us`.INFORMATION_SCHEMA.TABLE_STORAGE s
    ON s.project_id = v_proyecto
   AND s.table_schema = c.dataset_nombre
   AND s.table_name = c.tabla_nombre
   AND NOT s.deleted
  LEFT JOIN _hashes h
    ON h.dataset_nombre = c.dataset_nombre AND h.tabla_nombre = c.tabla_nombre
  WHERE c.activo;

  -- 3. Escritura atomica: foto y metricas del dia
  BEGIN
    BEGIN TRANSACTION;

    DELETE FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos` WHERE fecha = v_hoy;
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
      (fecha, capturado_en, dataset_nombre, tabla_nombre, encontrada, tipo_tabla, total_filas,
       bytes_logicos, num_particiones, ultima_modificacion, num_columnas, hash_esquema)
    SELECT fecha, capturado_en, dataset_nombre, tabla_nombre, encontrada, tipo_tabla, total_filas,
           bytes_logicos, num_particiones, ultima_modificacion, num_columnas, hash_esquema
    FROM _snap;

    DELETE FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias` WHERE fecha = v_hoy;
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias`
      (fecha, dataset_nombre, tabla_nombre, metrica, valor, calculado_en)
    WITH previo AS (
      SELECT dataset_nombre, tabla_nombre, total_filas, hash_esquema
      FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
      WHERE fecha = (
        SELECT MAX(fecha)
        FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos`
        WHERE fecha < v_hoy AND fecha >= DATE_SUB(v_hoy, INTERVAL 7 DAY))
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

    COMMIT TRANSACTION;
  EXCEPTION WHEN ERROR THEN
    ROLLBACK TRANSACTION;
    RAISE USING MESSAGE = FORMAT('proc_dq_snapshot_metadatos fallo: %s', @@error.message);
  END;

  -- Resumen de la ejecucion (visible al llamar el procedimiento a mano)
  SELECT v_hoy AS fecha, COUNT(*) AS tablas_en_catalogo, COUNTIF(encontrada) AS encontradas,
         COUNTIF(NOT encontrada) AS no_encontradas,
         COUNTIF(encontrada AND hash_esquema IS NULL) AS sin_huella_esquema
  FROM _snap;
END;
