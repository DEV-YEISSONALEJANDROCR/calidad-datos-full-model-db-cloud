-- =====================================================================
-- 10. Objetos NUEVOS para el control de calidad (aditivo: no modifica nada existente)
-- Proyecto: sb-ecosistemaanalitico-lago | Dataset: oficina_de_datos
-- Retencion: las tablas de detalle expiran a los 90 dias (norma interna).
-- dq_catalogo_tablas se crea con la carga generada desde los YAML (generar_sql_carga.py).
-- =====================================================================

-- 10.1 Foto diaria de metadatos de cada tabla del catalogo
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_snapshot_metadatos` (
  fecha               DATE      NOT NULL OPTIONS(description = 'Fecha de captura (America/Bogota)'),
  capturado_en        TIMESTAMP NOT NULL,
  dataset_nombre      STRING    NOT NULL,
  tabla_nombre        STRING    NOT NULL,
  encontrada          BOOL      NOT NULL OPTIONS(description = 'FALSE si la tabla no aparece en TABLE_STORAGE'),
  tipo_tabla          STRING,
  total_filas         INT64,
  bytes_logicos       INT64,
  num_particiones     INT64,
  ultima_modificacion TIMESTAMP,
  num_columnas        INT64,
  hash_esquema        STRING    OPTIONS(description = 'Huella de nombres y tipos de columna, en orden')
)
PARTITION BY fecha
CLUSTER BY dataset_nombre, tabla_nombre
OPTIONS (
  partition_expiration_days = 90,
  description = 'Foto diaria de metadatos de las tablas _full del MVP. Fuente: INFORMATION_SCHEMA.'
);

-- 10.2 Metricas diarias derivadas (insumo de las bandas dinamicas)
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_metricas_diarias` (
  fecha          DATE      NOT NULL,
  dataset_nombre STRING    NOT NULL,
  tabla_nombre   STRING    NOT NULL,
  metrica        STRING    NOT NULL OPTIONS(description = 'total_filas | delta_filas | bytes_logicos | horas_desde_modificacion | cambio_esquema'),
  valor          FLOAT64,
  calculado_en   TIMESTAMP NOT NULL
)
PARTITION BY fecha
CLUSTER BY dataset_nombre, tabla_nombre, metrica
OPTIONS (
  partition_expiration_days = 90,
  description = 'Metricas diarias por tabla calculadas desde dq_snapshot_metadatos.'
);

-- 10.3 Dias que no deben entrar al baseline ni evaluarse (festivos, cierres, cargas historicas)
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_calendario_excepciones` (
  fecha      DATE      NOT NULL,
  alcance    STRING    NOT NULL OPTIONS(description = "'GLOBAL' o 'dataset.tabla'"),
  tipo       STRING    NOT NULL OPTIONS(description = 'FESTIVO | CIERRE | CARGA_HISTORICA | MANTENIMIENTO'),
  motivo     STRING,
  creado_por STRING,
  creado_en  TIMESTAMP NOT NULL
)
OPTIONS (description = 'Excepciones de calendario para las reglas de volumen.');
