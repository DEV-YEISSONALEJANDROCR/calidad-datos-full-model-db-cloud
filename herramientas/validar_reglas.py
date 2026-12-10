"""Valida los YAML de reglas de calidad (solo lectura).

Uso:
  python validar_reglas.py                 # valida ../reglas
  python validar_reglas.py --estricto      # además falla si quedan campos PENDIENTE
  python validar_reglas.py --csv SALIDA    # escribe el listado de campos pendientes por tabla

Errores: formato inválido, claves inesperadas, identificadores no permitidos, SQL peligroso.
Pendientes: campos con el valor PENDIENTE que debe completar el responsable de la tabla.
"""
import argparse
import csv
import re
import sys
from collections import Counter
from pathlib import Path

from dq_yaml import ErrorYaml, cargar

PENDIENTE = "PENDIENTE"
RE_ID = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
RE_TABLA = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*$")
RE_HORA = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
RE_SQL_PELIGROSO = re.compile(
    r"\b(DROP|DELETE|INSERT|UPDATE|MERGE|CREATE|ALTER|TRUNCATE|GRANT|CALL|EXECUTE)\b|;|--", re.I)

SEVERIDADES = {"CRITICA", "ALTA", "MEDIA"}
MODOS_CARGA = {"REEMPLAZO_COMPLETO", "ACUMULATIVA"}
DIAS_SEMANA = {"L", "M", "X", "J", "V", "S", "D"}
PERIODICIDADES = {"DIARIO", "INTRADIARIO"}
OPERADORES = {"=", "<=", ">="}

CLAVES_CABECERA = {"tabla", "ranking_uso", "consultas_usuarios_180d", "responsable",
                   "severidad_defecto", "sla", "carga", "fisico", "reglas"}
CLAVES_COMUNES = {"tipo", "nombre", "severidad", "notificar", "activo"}
# tipo -> (claves obligatorias, claves opcionales)
ESQUEMA_REGLAS = {
    "FRESCURA_CARGA": (set(), set()),
    "FRESCURA_DATO": ({"campo_fecha", "rezago_maximo_dias"}, {"campo_fecha_origen"}),
    "VOLUMEN_BANDA": ({"k", "piso_relativo"}, {"calendario", "semanas_baseline"}),
    "CAMBIO_ESQUEMA": (set(), set()),
    "NULIDAD": ({"columnas"}, set()),
    "UNICIDAD": ({"llave"}, set()),
    "CUSTOM": ({"nombre", "sql", "operador", "esperado"}, set()),
    "LEGACY": ({"nombre", "periodicidad", "campo_fecha", "metrica", "filtro_where",
                "umbral_tolerancia"}, {"llave_primaria"}),
}


class Resultado:
    def __init__(self):
        self.errores: list[str] = []
        self.pendientes: list[str] = []

    def error(self, ruta: str, mensaje: str) -> None:
        self.errores.append(f"{ruta}: {mensaje}")

    def pendiente(self, ruta: str) -> None:
        self.pendientes.append(ruta)


def _numero(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _es_id(v) -> bool:
    return isinstance(v, str) and bool(RE_ID.match(v))


def _sql_seguro(v) -> bool:
    return isinstance(v, str) and bool(v.strip()) and not RE_SQL_PELIGROSO.search(v)


def _o_pendiente(res: Resultado, ruta: str, valor, es_valido, esperado: str) -> None:
    if valor == PENDIENTE:
        res.pendiente(ruta)
    elif not es_valido(valor):
        res.error(ruta, f"valor inválido ({valor!r}); se espera {esperado}")


def _claves_desconocidas(res: Resultado, ruta: str, datos: dict, permitidas: set) -> None:
    for clave in sorted(set(datos) - permitidas):
        res.error(f"{ruta}.{clave}", "clave no permitida")


def _validar_sla(res: Resultado, sla) -> None:
    if not isinstance(sla, dict):
        res.error("sla", "debe ser un mapa con hora_limite y dias")
        return
    _claves_desconocidas(res, "sla", sla, {"hora_limite", "dias"})
    _o_pendiente(res, "sla.hora_limite", sla.get("hora_limite"),
                 lambda v: isinstance(v, str) and bool(RE_HORA.match(v)), '"HH:MM"')
    _o_pendiente(res, "sla.dias", sla.get("dias"),
                 lambda v: isinstance(v, list) and bool(v) and set(v) <= DIAS_SEMANA,
                 "lista con valores de L, M, X, J, V, S, D")


def _validar_carga(res: Resultado, carga) -> None:
    if not isinstance(carga, dict):
        res.error("carga", "debe ser un mapa con modo y reintentable")
        return
    _claves_desconocidas(res, "carga", carga, {"modo", "reintentable"})
    _o_pendiente(res, "carga.modo", carga.get("modo"), lambda v: v in MODOS_CARGA,
                 "REEMPLAZO_COMPLETO o ACUMULATIVA")
    if not isinstance(carga.get("reintentable"), bool):
        res.error("carga.reintentable", "debe ser true o false")


def _validar_cabecera(res: Resultado, datos: dict, nombre_archivo: str) -> None:
    _claves_desconocidas(res, "raíz", datos, CLAVES_CABECERA)
    tabla = datos.get("tabla")
    if not isinstance(tabla, str) or not RE_TABLA.match(tabla):
        res.error("tabla", "debe tener el formato dataset.tabla")
    elif tabla != nombre_archivo:
        res.error("tabla", f"no coincide con el nombre del archivo ({nombre_archivo})")
    elif "backup" in tabla.lower():
        res.error("tabla", "las tablas de respaldo (nombre con 'backup') están fuera del alcance")
    _o_pendiente(res, "responsable", datos.get("responsable"),
                 lambda v: isinstance(v, str) and bool(v.strip()), "texto no vacío")
    _o_pendiente(res, "severidad_defecto", datos.get("severidad_defecto"),
                 lambda v: v in SEVERIDADES, "CRITICA, ALTA o MEDIA")
    _validar_sla(res, datos.get("sla"))
    _validar_carga(res, datos.get("carga"))


def _val_frescura_dato(res: Resultado, ruta: str, r: dict) -> None:
    if not _es_id(r.get("campo_fecha")):
        res.error(f"{ruta}.campo_fecha", "debe ser un identificador de columna válido")
    _o_pendiente(res, f"{ruta}.rezago_maximo_dias", r.get("rezago_maximo_dias"),
                 lambda v: isinstance(v, int) and not isinstance(v, bool) and v >= 0,
                 "entero >= 0")


def _val_volumen(res: Resultado, ruta: str, r: dict) -> None:
    k, piso = r.get("k"), r.get("piso_relativo")
    if not (_numero(k) and k > 0):
        res.error(f"{ruta}.k", "debe ser un número mayor que 0")
    if not (_numero(piso) and 0 <= piso <= 1):
        res.error(f"{ruta}.piso_relativo", "debe estar entre 0 y 1")
    semanas = r.get("semanas_baseline", 8)
    if not (isinstance(semanas, int) and 4 <= semanas <= 8):
        res.error(f"{ruta}.semanas_baseline", "debe ser un entero entre 4 y 8 (retención máxima de 90 días)")


def _val_nulidad(res: Resultado, ruta: str, r: dict) -> None:
    columnas = r.get("columnas")
    if not isinstance(columnas, dict) or not columnas:
        res.error(f"{ruta}.columnas", "debe ser un mapa columna: máximo_porcentaje_nulos")
        return
    for col, maximo in columnas.items():
        if not _es_id(col):
            res.error(f"{ruta}.columnas.{col}", "nombre de columna inválido")
        if not (_numero(maximo) and 0 <= maximo <= 1):
            res.error(f"{ruta}.columnas.{col}", "el máximo debe estar entre 0 y 1")


def _val_unicidad(res: Resultado, ruta: str, r: dict) -> None:
    llave = r.get("llave")
    if not (isinstance(llave, list) and llave and all(_es_id(c) for c in llave)):
        res.error(f"{ruta}.llave", "debe ser una lista no vacía de columnas válidas")


def _val_custom(res: Resultado, ruta: str, r: dict) -> None:
    sql = r.get("sql")
    if not _sql_seguro(sql):
        res.error(f"{ruta}.sql", "vacío o con palabras/símbolos no permitidos (DDL, DML, ';', '--')")
    elif "{{tabla}}" not in sql or not ("{{filtro_particion}}" in sql or "TABLESAMPLE" in sql):
        res.error(f"{ruta}.sql", "debe usar {{tabla}} y limitar el escaneo con {{filtro_particion}} o TABLESAMPLE")
    if r.get("operador") not in OPERADORES:
        res.error(f"{ruta}.operador", "debe ser =, <= o >=")
    if not _numero(r.get("esperado")):
        res.error(f"{ruta}.esperado", "debe ser un número")


def _val_legacy(res: Resultado, ruta: str, r: dict) -> None:
    if r.get("periodicidad") not in PERIODICIDADES:
        res.error(f"{ruta}.periodicidad", "debe ser DIARIO o INTRADIARIO")
    if not _es_id(r.get("campo_fecha")):
        res.error(f"{ruta}.campo_fecha", "debe ser un identificador de columna válido")
    for clave in ("metrica", "filtro_where"):
        if not _sql_seguro(r.get(clave)):
            res.error(f"{ruta}.{clave}", "vacío o con palabras/símbolos no permitidos")
    umbral = r.get("umbral_tolerancia")
    if not (_numero(umbral) and 0 < umbral <= 1):
        res.error(f"{ruta}.umbral_tolerancia", "debe estar entre 0 y 1")


VALIDADORES = {
    "FRESCURA_DATO": _val_frescura_dato, "VOLUMEN_BANDA": _val_volumen, "NULIDAD": _val_nulidad,
    "UNICIDAD": _val_unicidad, "CUSTOM": _val_custom, "LEGACY": _val_legacy,
}


def nombre_regla(regla: dict) -> str:
    return str(regla.get("nombre") or regla.get("tipo"))


def _validar_regla(res: Resultado, regla, idx: int) -> None:
    if not isinstance(regla, dict) or regla.get("tipo") not in ESQUEMA_REGLAS:
        res.error(f"reglas[{idx}]", f"tipo inválido; permitidos: {sorted(ESQUEMA_REGLAS)}")
        return
    ruta = f"reglas[{nombre_regla(regla)}]"
    obligatorias, opcionales = ESQUEMA_REGLAS[regla["tipo"]]
    for faltante in sorted(obligatorias - set(regla)):
        res.error(ruta, f"falta la clave '{faltante}'")
    _claves_desconocidas(res, ruta, regla, CLAVES_COMUNES | obligatorias | opcionales)
    if "nombre" in regla and not _es_id(regla["nombre"]):
        res.error(f"{ruta}.nombre", "debe ser un identificador (letras, números, _)")
    if regla.get("severidad") not in (None, *SEVERIDADES):
        res.error(f"{ruta}.severidad", "debe ser CRITICA, ALTA o MEDIA")
    if regla["tipo"] in VALIDADORES:
        VALIDADORES[regla["tipo"]](res, ruta, regla)


def _validar_reglas(res: Resultado, reglas) -> None:
    if not isinstance(reglas, list) or not reglas:
        res.error("reglas", "debe ser una lista con al menos una regla")
        return
    vistos: set[str] = set()
    for idx, regla in enumerate(reglas):
        _validar_regla(res, regla, idx)
        if isinstance(regla, dict):
            nombre = nombre_regla(regla)
            if nombre in vistos:
                res.error(f"reglas[{nombre}]", "nombre repetido; use 'nombre' para distinguirlas")
            vistos.add(nombre)


def validar_documento(datos, nombre_archivo: str) -> Resultado:
    res = Resultado()
    if not isinstance(datos, dict):
        res.error("raíz", "el archivo debe ser un mapa")
        return res
    _validar_cabecera(res, datos, nombre_archivo)
    _validar_reglas(res, datos.get("reglas"))
    return res


def validar_carpeta(carpeta: Path) -> list[tuple[Path, object, Resultado]]:
    salida = []
    for ruta in sorted(carpeta.glob("*.yaml")):
        try:
            datos = cargar(ruta.read_text(encoding="utf-8"))
            res = validar_documento(datos, ruta.stem)
        except ErrorYaml as e:
            datos, res = None, Resultado()
            res.error("formato", str(e))
        salida.append((ruta, datos, res))
    _marcar_tablas_repetidas(salida)
    return salida


def _marcar_tablas_repetidas(items: list) -> None:
    cuentas = Counter(d["tabla"] for _, d, _ in items if isinstance(d, dict) and "tabla" in d)
    for _, datos, res in items:
        if isinstance(datos, dict) and cuentas.get(datos.get("tabla"), 0) > 1:
            res.error("tabla", "definida en más de un archivo")


def _escribir_csv(destino: Path, items: list) -> None:
    destino.parent.mkdir(parents=True, exist_ok=True)
    with destino.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["tabla", "campo_pendiente"])
        for ruta, _, res in items:
            for campo in res.pendientes:
                w.writerow([ruta.stem, campo])


def main(argv=None) -> int:
    base = Path(__file__).resolve().parent.parent / "reglas"
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--carpeta", type=Path, default=base)
    p.add_argument("--estricto", action="store_true", help="falla también si hay campos PENDIENTE")
    p.add_argument("--csv", type=Path, help="escribe los campos pendientes por tabla")
    args = p.parse_args(argv)

    items = validar_carpeta(args.carpeta)
    if not items:
        print(f"No hay archivos .yaml en {args.carpeta}")
        return 1
    con_error = [(r, res) for r, _, res in items if res.errores]
    for ruta, res in con_error:
        print(f"ERROR {ruta.name}")
        for e in res.errores:
            print(f"   - {e}")
    pendientes = Counter(c for _, _, res in items for c in res.pendientes)
    print(f"\nArchivos: {len(items)} | con errores: {len(con_error)} | "
          f"con campos pendientes: {sum(1 for _, _, r in items if r.pendientes)}")
    for campo, n in sorted(pendientes.items()):
        print(f"   pendiente {campo}: {n} tablas")
    if args.csv:
        _escribir_csv(args.csv, items)
    if con_error or (args.estricto and pendientes):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
