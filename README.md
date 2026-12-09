# Control de calidad de datos: tablas `_full`

Reglas de calidad por tabla y herramientas para validarlas y cargarlas a BigQuery.
Proyecto GCP: `sb-ecosistemaanalitico-lago` · Dataset de control: `oficina_de_datos`.

## Estructura
| Carpeta | Contenido |
|---|---|
| `reglas/` | Un YAML por tabla del MVP (58). Fuente de verdad de las reglas. Ver `reglas/README.md` |
| `herramientas/` | Generar YAML base, validarlos y generar el SQL de carga (Python, sin dependencias externas) |
| `sql/` | SQL del motor `proc_dq_motor_v2` y de la Fase 1 (priorización) |
| `docs/` | Propuesta por fase: priorización, arquitectura, particionamiento, observabilidad y agente |
| `resultados/` | Resultados en CSV de las mediciones (solo metadatos, sin datos de negocio) |
| `backup/` | Respaldo del procedimiento anterior (v1) |

## Uso rápido
```powershell
python herramientas/validar_reglas.py            # valida todos los YAML
python herramientas/validar_reglas.py --csv reglas/generado/pendientes.csv
python herramientas/generar_sql_carga.py --version <commit>   # genera el SQL; no lo ejecuta
```
Requiere Python 3.12 o superior. No hay dependencias que instalar.

## Reglas del repositorio
- Los cambios van por Pull Request con la plantilla de `.github/`.
- Ningún script de este repositorio ejecuta cambios en BigQuery por sí solo. El SQL generado se revisa y lo ejecuta una persona autorizada.
- No se versionan credenciales ni datos personales.

## Estado
Propuesta en revisión. Hasta ahora todo es de solo lectura sobre BigQuery.
