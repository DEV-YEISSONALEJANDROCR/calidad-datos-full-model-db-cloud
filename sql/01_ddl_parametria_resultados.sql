-- =====================================================================
-- 01. Cambios de esquema (aditivos, no rompen el SP v1 ni los dashboards)
-- Proyecto: sb-ecosistemaanalitico-lago | Dataset: oficina_de_datos
-- =====================================================================

-- 1.1 Parametrica: columnas nuevas (todas NULL para las reglas actuales)
ALTER TABLE `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`
  ADD COLUMN IF NOT EXISTS tipo_regla          STRING,   -- FRESCURA | VOLUMEN | CUSTOM | (futuros). NULL = regla legacy (se expande a FRESCURA + VOLUMEN)
  ADD COLUMN IF NOT EXISTS sql_validacion      STRING,   -- SQL propio (CUSTOM) o que sobreescribe la plantilla. Contrato en 02_plantillas.sql
  ADD COLUMN IF NOT EXISTS operador_evaluacion STRING,   -- '<=', '>=', '=', 'RATIO_MIN'. NULL = operador_defecto de la plantilla
  ADD COLUMN IF NOT EXISTS severidad           STRING,   -- CRITICA | ALTA | MEDIA
  ADD COLUMN IF NOT EXISTS notificar           BOOL,     -- TRUE = envia alerta a Google Chat. NULL = FALSE
  ADD COLUMN IF NOT EXISTS responsable         STRING;

-- 1.2 Resultados: columnas nuevas
ALTER TABLE `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp`
  ADD COLUMN IF NOT EXISTS tipo_regla       STRING,
  ADD COLUMN IF NOT EXISTS valor_observado  FLOAT64,
  ADD COLUMN IF NOT EXISTS valor_esperado   FLOAT64,
  ADD COLUMN IF NOT EXISTS severidad        STRING,
  ADD COLUMN IF NOT EXISTS sql_ejecutado    STRING,
  ADD COLUMN IF NOT EXISTS duracion_ms      INT64;

-- 1.3 Plantillas de reglas (una fila por tipo de control)
CREATE TABLE IF NOT EXISTS `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_plantillas_reglas` (
  tipo_regla       STRING NOT NULL OPTIONS(description='Identificador del tipo de control'),
  descripcion      STRING,
  sql_plantilla    STRING NOT NULL OPTIONS(description='SQL con placeholders {{tabla}}, {{campo_fecha}}, {{metrica}}, {{filtro}}, {{fecha_esperada}}'),
  operador_defecto STRING NOT NULL OPTIONS(description="'<=', '>=', '=' o 'RATIO_MIN'"),
  activo           BOOL
);
