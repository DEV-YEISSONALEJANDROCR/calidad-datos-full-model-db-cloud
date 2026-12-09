"""Lector de un subconjunto de YAML, sin dependencias externas.

Subconjunto soportado (el que usan los archivos de reglas):
  * mapas `clave: valor` con sangría de 2 espacios (sin tabuladores)
  * listas de bloque `- item` (el item puede ser escalar o mapa)
  * listas en línea `[a, b, c]`
  * escalares: texto sin comillas, "texto" (JSON), 'texto', números, true/false, null
  * comentarios con `#`
No soporta anclas, etiquetas, bloques `|` o `>`, ni mapas en línea `{a: 1}`.
Si el equipo adopta PyYAML desde JFrog (versión fija), basta reemplazar `cargar()`.
"""
import json
import re

RE_CLAVE = re.compile(r"^([A-Za-z_][\w-]*):(?:\s+(.*))?$")
RE_ENTERO = re.compile(r"^-?\d+$")
RE_DECIMAL = re.compile(r"^-?\d+\.\d+$")


class ErrorYaml(ValueError):
    """Error de formato en un archivo YAML."""


def _quitar_comentario(linea: str) -> str:
    comilla = None
    i = 0
    while i < len(linea):
        c = linea[i]
        if comilla:
            if c == "\\" and comilla == '"':
                i += 1
            elif c == comilla:
                comilla = None
        elif c in "\"'":
            comilla = c
        elif c == "#" and (i == 0 or linea[i - 1].isspace()):
            return linea[:i].rstrip()
        i += 1
    return linea.rstrip()


def _dividir_comas(texto: str) -> list[str]:
    partes, actual, comilla, i = [], [], None, 0
    while i < len(texto):
        c = texto[i]
        if comilla:
            actual.append(c)
            if c == "\\" and comilla == '"' and i + 1 < len(texto):
                i += 1
                actual.append(texto[i])
            elif c == comilla:
                comilla = None
        elif c in "\"'":
            comilla = c
            actual.append(c)
        elif c == ",":
            partes.append("".join(actual))
            actual = []
        else:
            actual.append(c)
        i += 1
    partes.append("".join(actual))
    return partes


def _escalar(texto: str, n: int):
    t = texto.strip()
    if t in ("", "null", "~"):
        return None
    if t in ("true", "false"):
        return t == "true"
    if t.startswith('"'):
        try:
            return json.loads(t)
        except json.JSONDecodeError as e:
            raise ErrorYaml(f"línea {n}: texto entre comillas inválido ({e.msg})") from e
    if t.startswith("'"):
        if len(t) < 2 or not t.endswith("'"):
            raise ErrorYaml(f"línea {n}: comilla simple sin cerrar")
        return t[1:-1].replace("''", "'")
    if t.startswith("{"):
        raise ErrorYaml(f"línea {n}: los mapas en línea no están soportados")
    if t.startswith("["):
        return _lista_en_linea(t, n)
    if RE_ENTERO.match(t):
        return int(t)
    if RE_DECIMAL.match(t):
        return float(t)
    return t


def _lista_en_linea(t: str, n: int) -> list:
    if not t.endswith("]"):
        raise ErrorYaml(f"línea {n}: lista en línea sin cerrar")
    interior = t[1:-1].strip()
    if not interior:
        return []
    return [_escalar(p, n) for p in _dividir_comas(interior)]


def _es_item(contenido: str) -> bool:
    return contenido == "-" or contenido.startswith("- ")


def _separar(contenido: str, n: int) -> tuple[str, str]:
    m = RE_CLAVE.match(contenido)
    if not m:
        raise ErrorYaml(f"línea {n}: se esperaba 'clave: valor'")
    return m.group(1), (m.group(2) or "").strip()


def _hijo(lineas: list, i: int, sangria: int):
    if i < len(lineas) and lineas[i][1] > sangria:
        return _bloque(lineas, i, lineas[i][1])
    return None, i


def _mapa(lineas: list, i: int, sangria: int):
    datos = {}
    while i < len(lineas):
        n, s, c = lineas[i]
        if s < sangria or _es_item(c):
            break
        if s > sangria:
            raise ErrorYaml(f"línea {n}: sangría inesperada")
        clave, resto = _separar(c, n)
        if clave in datos:
            raise ErrorYaml(f"línea {n}: clave repetida '{clave}'")
        i += 1
        if resto:
            datos[clave] = _escalar(resto, n)
        else:
            datos[clave], i = _hijo(lineas, i, sangria)
    return datos, i


def _lista(lineas: list, i: int, sangria: int):
    items = []
    while i < len(lineas):
        n, s, c = lineas[i]
        if s < sangria:
            break
        if s != sangria or not _es_item(c):
            raise ErrorYaml(f"línea {n}: sangría inesperada en lista")
        resto = c[1:].strip()
        if not resto:
            item, i = _hijo(lineas, i + 1, sangria)
        elif RE_CLAVE.match(resto):
            lineas[i] = (n, sangria + 2, resto)
            item, i = _mapa(lineas, i, sangria + 2)
        else:
            item, i = _escalar(resto, n), i + 1
        items.append(item)
    return items, i


def _bloque(lineas: list, i: int, sangria: int):
    if _es_item(lineas[i][2]):
        return _lista(lineas, i, sangria)
    return _mapa(lineas, i, sangria)


def _preparar(texto: str) -> list:
    lineas = []
    for n, cruda in enumerate(texto.splitlines(), 1):
        limpia = _quitar_comentario(cruda)
        if not limpia.strip():
            continue
        sangria = len(limpia) - len(limpia.lstrip(" "))
        if limpia[sangria:sangria + 1] == "\t":
            raise ErrorYaml(f"línea {n}: no se permiten tabuladores")
        lineas.append((n, sangria, limpia.strip()))
    return lineas


def cargar(texto: str):
    """Convierte el texto YAML en dict/list/escalares de Python."""
    lineas = _preparar(texto)
    if not lineas:
        return {}
    valor, i = _bloque(lineas, 0, lineas[0][1])
    if i != len(lineas):
        raise ErrorYaml(f"línea {lineas[i][0]}: sangría inesperada")
    return valor
