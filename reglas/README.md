# Reglas de calidad por tabla (YAML)

Un archivo por tabla del MVP (58): `<dataset>.<tabla>.yaml`. Es la fuente de verdad de las reglas.
Los valores `PENDIENTE` los completa el responsable de la tabla.

## Flujo de trabajo
1. Editar el YAML de la tabla en una rama.
2. Validar: `python herramientas/validar_reglas.py` (con `--estricto` falla si queda algún `PENDIENTE`).
3. Generar el SQL de carga: `python herramientas/generar_sql_carga.py --version <commit>`.
4. Revisión del responsable (Pull Request) y, con autorización, ejecución del SQL generado.

El SQL crea la tabla nueva `oficina_de_datos.dq_reglas_yaml`. No toca `dq_parametria_reglas`.
Una regla con un dato `PENDIENTE` del que depende queda `activo = FALSE` (columna `pendiente_de` dice cuál).

## Campos
| Campo | Significado |
|---|---|
| `responsable` | Persona o equipo que recibe las alertas y aprueba acciones |
| `severidad_defecto` | `CRITICA`, `ALTA` o `MEDIA` |
| `sla.hora_limite`, `sla.dias` | Hora (Colombia) y días en que la tabla ya debe estar cargada |
| `carga.modo` | `REEMPLAZO_COMPLETO` (la tabla se reconstruye: se mide el total de filas) o `ACUMULATIVA` (se agregan filas: se mide el delta) |
| `carga.reintentable` | `true` solo si volver a ejecutar la carga es seguro (idempotente) |
| `fisico` | Informativo: tipo, tamaño, partición y clustering (de `INFORMATION_SCHEMA`) |

## Tipos de regla
| Tipo | Qué hace | Parámetros |
|---|---|---|
| `FRESCURA_CARGA` | Última modificación de la tabla frente al SLA (metadatos) | usa `sla` |
| `FRESCURA_DATO` | Fecha máxima del dato frente a hoy | `campo_fecha`, `rezago_maximo_dias` |
| `VOLUMEN_BANDA` | Volumen dentro de la banda mediana ± k·MAD del mismo día de la semana | `k`, `piso_relativo`, `semanas_baseline` (4 a 8), `calendario` |
| `CAMBIO_ESQUEMA` | Alerta si cambian los nombres, tipos u orden de las columnas frente a la foto anterior (metadatos) | ninguno |
| `NULIDAD` | Máximo % de nulos por columna (aún no lo evalúa el motor v3) | `columnas: {COL: 0.01}` |
| `UNICIDAD` | La llave no se repite (aún no lo evalúa el motor v3) | `llave: [COL1, COL2]` |
| `CUSTOM` | SQL propio (aún no lo evalúa el motor v3) | `sql`, `operador`, `esperado`. Debe usar `{{tabla}}` y `{{filtro_particion}}` o `TABLESAMPLE`; sin DDL ni DML |
| `LEGACY` | Regla que ya existe en `dq_parametria_reglas`, copiada sin cambios. La sigue evaluando el motor v2; el v3 la omite | igual que la tabla actual |

## Reglas del formato
- Sangría de 2 espacios, sin tabuladores. Solo se admiten las claves de la tabla anterior; cualquier otra falla la validación.
- Nombres de columna: solo letras, números y `_` (se usan dentro de SQL dinámico).
- Los nombres de regla deben ser únicos dentro del archivo. Si hay dos del mismo tipo, use `nombre`.
- El lector (`herramientas/dq_yaml.py`) acepta un subconjunto de YAML sin dependencias externas. Si se adopta PyYAML desde JFrog con versión fija, se reemplaza `cargar()`.

## Archivos generados (`generado/`)
- `pendientes.csv`: campos por completar por tabla (`validar_reglas.py --csv`).
- `carga_reglas_yaml.sql`: SQL de carga. No se ejecuta automáticamente.
