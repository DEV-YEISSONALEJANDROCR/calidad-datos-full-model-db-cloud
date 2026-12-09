"""Genera el SQL que carga las reglas de los YAML a una tabla NUEVA de BigQuery (no lo ejecuta).

Uso: python generar_sql_carga.py [--version <commit>] [--salida RUTA]
Destino: oficina_de_datos.dq_reglas_yaml (CREATE OR REPLACE: la fuente de verdad es Git).
No toca dq_parametria_reglas ni ningún objeto existente.
Una regla queda activo = FALSE mientras le falte un dato PENDIENTE del que depende
(columna pendiente_de); así el motor no evalúa con valores inventados.
"""
import argparse
import json
import sys
from pathlib import Path

from validar_reglas import PENDIENTE, nombre_regla, validar_carpeta

RAIZ = Path(__file__).resolve().parent.parent
PROYECTO = "sb-ecosistemaanalitico-lago"
DATASET = "oficina_de_datos"
CLAVES_NO_PARAMETRO = {"tipo", "nombre", "severidad", "notificar", "activo"}
METRICA_POR_MODO = {"REEMPLAZO_COMPLETO": "total_filas", "ACUMULATIVA": "delta_filas"}


def lit_texto(v) -> str:
    return "CAST(NULL AS STRING)" if v is None else json.dumps(str(v))


def lit_bool(v) -> str:
    return "CAST(NULL AS BOOL)" if v is None else ("TRUE" if v else "FALSE")


def sin_pendiente(v):
    return None if v == PENDIENTE else v


def dependencias_pendientes(regla: dict, datos: dict) -> list[str]:
    sla, carga = datos.get("sla", {}), datos.get("carga", {})
    candidatas = {
        "FRESCURA_CARGA": [("sla.hora_limite", sla.get("hora_limite")), ("sla.dias", sla.get("dias"))],
        "FRESCURA_DATO": [("rezago_maximo_dias", regla.get("rezago_maximo_dias"))],
        "VOLUMEN_BANDA": [("carga.modo", carga.get("modo"))],
    }.get(regla["tipo"], [])
    return [campo for campo, valor in candidatas if valor == PENDIENTE]


def parametros(regla: dict, datos: dict) -> dict:
    params = {k: sin_pendiente(v) for k, v in regla.items() if k not in CLAVES_NO_PARAMETRO}
    if regla["tipo"] == "VOLUMEN_BANDA":
        params["metrica"] = METRICA_POR_MODO.get(datos["carga"].get("modo"))
    return params


def fila_sql(datos: dict, regla: dict, archivo: str) -> str:
    dataset, tabla = datos["tabla"].split(".")
    pendientes = dependencias_pendientes(regla, datos)
    sla = datos.get("sla", {})
    dias = sin_pendiente(sla.get("dias"))
    campos = [
        ("dataset_nombre", lit_texto(dataset)),
        ("tabla_nombre", lit_texto(tabla)),
        ("nombre_regla", lit_texto(nombre_regla(regla))),
        ("tipo_regla", lit_texto(regla["tipo"])),
        ("activo", lit_bool(regla.get("activo", True) and not pendientes)),
        ("pendiente_de", lit_texto(",".join(pendientes) or None)),
        ("severidad", lit_texto(sin_pendiente(regla.get("severidad", datos.get("severidad_defecto"))))),
        ("notificar", lit_bool(regla.get("notificar", False))),
        ("responsable", lit_texto(sin_pendiente(datos.get("responsable")))),
        ("sla_hora", lit_texto(sin_pendiente(sla.get("hora_limite")))),
        ("sla_dias", lit_texto(",".join(dias) if dias else None)),
        ("modo_carga", lit_texto(sin_pendiente(datos["carga"].get("modo")))),
        ("reintentable", lit_bool(datos["carga"].get("reintentable"))),
        ("parametros", "PARSE_JSON(" + json.dumps(json.dumps(parametros(regla, datos), sort_keys=True)) + ")"),
        ("archivo_origen", lit_texto(archivo)),
    ]
    return "  STRUCT(" + ", ".join(f"{valor} AS {nombre}" for nombre, valor in campos) + ")"


def generar_sql(items: list, version: str) -> str:
    filas = [fila_sql(datos, regla, ruta.name)
             for ruta, datos, _ in items for regla in datos["reglas"]]
    return "\n".join([
        f"-- GENERADO por generar_sql_carga.py desde reglas/*.yaml. NO EDITAR A MANO.",
        "-- NO EJECUTAR sin autorización: crea/reemplaza la tabla nueva dq_reglas_yaml.",
        f"CREATE OR REPLACE TABLE `{PROYECTO}.{DATASET}.dq_reglas_yaml`",
        "CLUSTER BY tabla_nombre",
        f"OPTIONS (description = {json.dumps('Reglas de calidad cargadas desde YAML (Git). Versión: ' + version)}) AS",
        f"SELECT *, {lit_texto(version)} AS version_git, CURRENT_TIMESTAMP() AS cargado_en",
        "FROM UNNEST([",
        ",\n".join(filas),
        "]);",
        "",
    ])


def lit_entero(v) -> str:
    return "CAST(NULL AS INT64)" if v is None else str(int(v))


def fila_catalogo(datos: dict) -> str:
    dataset, tabla = datos["tabla"].split(".")
    sla, carga = datos.get("sla", {}), datos.get("carga", {})
    dias = sin_pendiente(sla.get("dias"))
    campos = [
        ("dataset_nombre", lit_texto(dataset)),
        ("tabla_nombre", lit_texto(tabla)),
        ("ranking_uso", lit_entero(datos.get("ranking_uso"))),
        ("consultas_usuarios_180d", lit_entero(datos.get("consultas_usuarios_180d"))),
        ("responsable", lit_texto(sin_pendiente(datos.get("responsable")))),
        ("severidad_defecto", lit_texto(sin_pendiente(datos.get("severidad_defecto")))),
        ("sla_hora", lit_texto(sin_pendiente(sla.get("hora_limite")))),
        ("sla_dias", lit_texto(",".join(dias) if dias else None)),
        ("modo_carga", lit_texto(sin_pendiente(carga.get("modo")))),
        ("reintentable", lit_bool(carga.get("reintentable"))),
        ("activo", "TRUE"),
    ]
    return "  STRUCT(" + ", ".join(f"{valor} AS {nombre}" for nombre, valor in campos) + ")"


def generar_sql_catalogo(items: list, version: str) -> str:
    filas = [fila_catalogo(datos) for _, datos, _ in items]
    return "\n".join([
        "-- GENERADO por generar_sql_carga.py desde reglas/*.yaml. NO EDITAR A MANO.",
        "-- Catalogo de tablas del MVP: lo lee proc_dq_snapshot_metadatos.",
        f"CREATE OR REPLACE TABLE `{PROYECTO}.{DATASET}.dq_catalogo_tablas`",
        "CLUSTER BY dataset_nombre, tabla_nombre",
        f"OPTIONS (description = {json.dumps('Catalogo de tablas _full del MVP, cargado desde YAML. Versión: ' + version)}) AS",
        f"SELECT *, {lit_texto(version)} AS version_git, CURRENT_TIMESTAMP() AS actualizado_en",
        "FROM UNNEST([",
        ",\n".join(filas),
        "]);",
        "",
    ])


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--version", default="local", help="commit o etiqueta de Git de los YAML")
    p.add_argument("--salida", type=Path, default=RAIZ / "reglas" / "generado" / "carga_reglas_yaml.sql")
    p.add_argument("--salida-catalogo", type=Path, default=RAIZ / "reglas" / "generado" / "carga_catalogo_tablas.sql")
    args = p.parse_args()

    items = validar_carpeta(RAIZ / "reglas")
    if any(res.errores for _, _, res in items):
        print("Hay errores de validación; ejecute validar_reglas.py. No se generó SQL.")
        return 1
    args.salida.parent.mkdir(parents=True, exist_ok=True)
    args.salida.write_text(generar_sql(items, args.version), encoding="utf-8", newline="\n")
    args.salida_catalogo.write_text(generar_sql_catalogo(items, args.version), encoding="utf-8", newline="\n")
    total = sum(len(d["reglas"]) for _, d, _ in items)
    print(f"SQL generado: {args.salida} | {args.salida_catalogo} | tablas: {len(items)} | reglas: {total}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
