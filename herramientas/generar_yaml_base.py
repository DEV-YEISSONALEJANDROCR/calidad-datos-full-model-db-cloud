"""Genera un YAML base por cada tabla del MVP a partir de los resultados de las Fases 1 y 2b.

Entradas (en control_calidad/resultados):
  zona_a_58.csv, particionamiento_zona_a.csv, reglas_existentes_zona_a.csv
Salida: control_calidad/reglas/<dataset>.<tabla>.yaml
No sobrescribe archivos existentes salvo con --forzar (para no perder cambios hechos a mano).
"""
import argparse
import csv
import datetime
import json
import re
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
TIPOS_FECHA = ("TIMESTAMP", "DATE", "DATETIME")
RE_PARTICION = re.compile(r"^(\w+)\s*\((\w+)\)$")


def leer_csv(ruta: Path) -> list[dict]:
    with ruta.open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def q(texto: str) -> str:
    """Texto entre comillas dobles, válido tanto en YAML como en JSON."""
    return json.dumps(texto, ensure_ascii=False)


def escalar(valor) -> str:
    if valor in (None, ""):
        return "null"
    if isinstance(valor, bool):
        return "true" if valor else "false"
    return str(valor)


def campo_fecha_de_particion(particion: str) -> str | None:
    m = RE_PARTICION.match(particion or "")
    return m.group(1) if m and m.group(2) in TIPOS_FECHA else None


def decidir_frescura_dato(particion: str, legacy: list[dict]) -> dict | None:
    """Prefiere la regla legacy (campo y periodicidad); si no, la columna de partición de tipo fecha."""
    if legacy:
        r = legacy[0]
        rezago = 0 if r["periodicidad"].upper() == "INTRADIARIO" else 1
        return {"campo": r["campo_fecha"], "origen": "regla_legacy", "rezago": rezago}
    campo = campo_fecha_de_particion(particion)
    if campo:
        return {"campo": campo, "origen": "particion", "rezago": "PENDIENTE"}
    return None


def bloque_legacy(r: dict) -> list[str]:
    lineas = [
        "  - tipo: LEGACY",
        f"    nombre: {r['nombre_regla']}",
        f"    periodicidad: {r['periodicidad']}",
        f"    campo_fecha: {r['campo_fecha']}",
        f"    metrica: {q(r['metrica'])}",
        f"    filtro_where: {q(r['filtro_where'])}",
        f"    umbral_tolerancia: {r['umbral_tolerancia']}",
    ]
    if r.get("llave_primaria"):
        lineas.append(f"    llave_primaria: {r['llave_primaria']}")
    return lineas


def bloque_reglas(frescura: dict | None, legacy: list[dict]) -> list[str]:
    lineas = ["reglas:", "  - tipo: FRESCURA_CARGA   # metadatos: última modificación frente al SLA"]
    if frescura:
        lineas += [
            "  - tipo: FRESCURA_DATO",
            f"    campo_fecha: {frescura['campo']}",
            f"    campo_fecha_origen: {frescura['origen']}   # validar con el responsable",
            f"    rezago_maximo_dias: {frescura['rezago']}",
        ]
    else:
        lineas.append("  # FRESCURA_DATO pendiente: no hay una columna de fecha identificada para esta tabla")
    lineas += [
        "  - tipo: VOLUMEN_BANDA   # mediana ± k·MAD del mismo día de la semana",
        "    k: 3.5",
        "    piso_relativo: 0.3",
        "    calendario: festivos_co",
        "    semanas_baseline: 8",
        "  - tipo: CAMBIO_ESQUEMA   # metadatos: compara las columnas con la foto anterior",
    ]
    for r in legacy:
        lineas += bloque_legacy(r)
    return lineas


def bloque_fisico(fila: dict) -> list[str]:
    particion = fila.get("col_particion") or None
    cluster = [c for c in (fila.get("cols_cluster") or "").split(",") if c]
    exige = fila.get("exige_filtro", "")
    return [
        "fisico:   # informativo, tomado de INFORMATION_SCHEMA",
        f"  tipo: {fila.get('table_type') or 'null'}",
        f"  tamano_gb: {escalar(fila.get('gb'))}",
        f"  filas: {escalar(fila.get('total_rows'))}",
        f"  particion: {q(particion) if particion else 'null'}",
        f"  cluster: [{', '.join(cluster)}]" if cluster else "  cluster: null",
        f"  exige_filtro_particion: {exige if exige in ('true', 'false') else 'null'}",
    ]


def yaml_tabla(ranking: int, uso: dict, fila: dict, legacy: list[dict], fecha: str) -> str:
    ds, tb = uso["dataset_id"], uso["table_id"]
    frescura = decidir_frescura_dato(fila.get("col_particion", ""), legacy)
    lineas = [
        f"# Reglas de calidad de {ds}.{tb}",
        f"# Base generada el {fecha}. Los campos PENDIENTE los completa el responsable de la tabla.",
        f"tabla: {ds}.{tb}",
        f"ranking_uso: {ranking}",
        f"consultas_usuarios_180d: {uso['consultas_usuarios']}",
        "responsable: PENDIENTE",
        "severidad_defecto: PENDIENTE   # CRITICA | ALTA | MEDIA",
        "sla:",
        '  hora_limite: PENDIENTE   # "HH:MM", hora de Colombia',
        "  dias: PENDIENTE          # lista, p. ej. [L, M, X, J, V, S, D]",
        "carga:",
        "  modo: PENDIENTE          # REEMPLAZO_COMPLETO | ACUMULATIVA",
        "  reintentable: false      # true solo si la carga es idempotente",
        *bloque_fisico(fila),
        *bloque_reglas(frescura, legacy),
    ]
    return "\n".join(lineas) + "\n"


def indexar(filas: list[dict], clave_ds: str, clave_tb: str) -> dict:
    indice: dict = {}
    for f in filas:
        indice.setdefault((f[clave_ds], f[clave_tb]), []).append(f)
    return indice


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--forzar", action="store_true", help="sobrescribe archivos existentes")
    args = p.parse_args()

    res = RAIZ / "resultados"
    usos = leer_csv(res / "zona_a_58.csv")
    fisico = {(f["ds"], f["tb"]): f for f in leer_csv(res / "particionamiento_zona_a.csv")}
    legacy = indexar(leer_csv(res / "reglas_existentes_zona_a.csv"), "dataset_nombre", "tabla_nombre")
    destino = RAIZ / "reglas"
    destino.mkdir(exist_ok=True)
    fecha = datetime.date.today().isoformat()

    creados = omitidos = 0
    for n, uso in enumerate(usos, 1):
        clave = (uso["dataset_id"], uso["table_id"])
        if "backup" in clave[1].lower():
            continue  # las tablas de respaldo están fuera del alcance
        ruta = destino / f"{clave[0]}.{clave[1]}.yaml"
        if ruta.exists() and not args.forzar:
            omitidos += 1
            continue
        texto = yaml_tabla(n, uso, fisico.get(clave, {}), legacy.get(clave, []), fecha)
        ruta.write_text(texto, encoding="utf-8", newline="\n")
        creados += 1
    print(f"creados: {creados} | omitidos (ya existían): {omitidos} | carpeta: {destino}")


if __name__ == "__main__":
    main()
