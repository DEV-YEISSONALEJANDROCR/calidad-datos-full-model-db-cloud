"""Genera el PDF de la propuesta: une los .md, los convierte a HTML y lo imprime con Edge headless.
Sin dependencias externas. Uso: python build_pdf.py
"""
import datetime
import html
import re
import subprocess
from pathlib import Path

BASE = Path(__file__).resolve().parent
DOCS = BASE.parent
SQL_F1 = DOCS.parent / "sql" / "fase1_usabilidad_tablas_full.sql"
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
TITULO = "Control de calidad de datos: propuesta"

PARTES = [
    BASE / "00_resumen_ejecutivo.md",
    DOCS / "fase1_metodologia_priorizacion.md",
    DOCS / "fase2_arquitectura_calidad.md",
    DOCS / "fase2b_particionamiento_ahorro.md",
    DOCS / "fase3_observabilidad_alertas_agente.md",
    BASE / "90_hoja_de_ruta.md",
]


def inline(t: str) -> str:
    t = html.escape(t, quote=False)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", t)
    t = re.sub(r"(?<![*\w])\*([^*\n]+)\*(?![*\w])", r"<em>\1</em>", t)
    return t


def split_row(line: str):
    line = line.strip()
    if line.startswith("|"):
        line = line[1:]
    if line.endswith("|"):
        line = line[:-1]
    return [c.strip() for c in line.split("|")]


def md_a_html(md: str) -> str:
    out, lines, i = [], md.splitlines(), 0
    lista = None  # 'ul' | 'ol'

    def cerrar_lista():
        nonlocal lista
        if lista:
            out.append(f"</{lista}>")
            lista = None

    while i < len(lines):
        ln = lines[i]
        if ln.startswith("```"):
            cerrar_lista()
            i += 1
            buf = []
            while i < len(lines) and not lines[i].startswith("```"):
                buf.append(lines[i])
                i += 1
            out.append("<pre>" + html.escape("\n".join(buf)) + "</pre>")
            i += 1
            continue
        if ln.lstrip().startswith("|") and i + 1 < len(lines) and re.match(r"^\s*\|?\s*:?-{2,}", lines[i + 1]):
            cerrar_lista()
            cab = split_row(ln)
            i += 2
            filas = []
            while i < len(lines) and lines[i].lstrip().startswith("|"):
                filas.append(split_row(lines[i]))
                i += 1
            h = "<table><thead><tr>" + "".join(f"<th>{inline(c)}</th>" for c in cab) + "</tr></thead><tbody>"
            for f in filas:
                f = (f + [""] * len(cab))[: len(cab)]
                h += "<tr>" + "".join(f"<td>{inline(c)}</td>" for c in f) + "</tr>"
            out.append(h + "</tbody></table>")
            continue
        m = re.match(r"^(#{1,4})\s+(.*)$", ln)
        if m:
            cerrar_lista()
            n = len(m.group(1))
            out.append(f"<h{n}>{inline(m.group(2))}</h{n}>")
            i += 1
            continue
        m = re.match(r"^\s*[-*]\s+(.*)$", ln)
        m2 = re.match(r"^\s*\d+\.\s+(.*)$", ln)
        if m or m2:
            tipo = "ul" if m else "ol"
            if lista != tipo:
                cerrar_lista()
                out.append(f"<{tipo}>")
                lista = tipo
            out.append(f"<li>{inline((m or m2).group(1))}</li>")
            i += 1
            continue
        if ln.strip() == "":
            cerrar_lista()
            i += 1
            continue
        # continuación de un ítem de lista (línea indentada) o párrafo
        if lista and ln.startswith(("  ", "\t")):
            out[-1] = out[-1].replace("</li>", " " + inline(ln.strip()) + "</li>")
            i += 1
            continue
        cerrar_lista()
        buf = [ln.strip()]
        i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r"^(#{1,4}\s|```|\s*[-*]\s|\s*\d+\.\s|\s*\|)", lines[i]):
            buf.append(lines[i].strip())
            i += 1
        out.append(f"<p>{inline(' '.join(buf))}</p>")
    cerrar_lista()
    return "\n".join(out)


CSS = """
@page { size: A4; margin: 18mm 16mm 18mm 16mm; }
body { font-family: 'Segoe UI', Arial, sans-serif; font-size: 10pt; line-height: 1.4; color: #1a1a1a; }
h1 { font-size: 20pt; color: #0b3d2e; border-bottom: 2px solid #0b3d2e; padding-bottom: 4px; margin-top: 0; page-break-before: always; }
h1.primero { page-break-before: auto; }
h2 { font-size: 14pt; color: #0b3d2e; margin-top: 18px; }
h3 { font-size: 11.5pt; color: #333; margin-top: 14px; }
h4 { font-size: 10.5pt; color: #333; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; font-size: 8.5pt; page-break-inside: auto; }
tr { page-break-inside: avoid; }
th { background: #0b3d2e; color: #fff; text-align: left; padding: 4px 6px; }
td { border: 1px solid #c8c8c8; padding: 4px 6px; vertical-align: top; }
tbody tr:nth-child(even) td { background: #f4f7f5; }
code { font-family: Consolas, monospace; font-size: 8.5pt; background: #eef1ef; padding: 0 2px; }
pre { font-family: Consolas, monospace; font-size: 7.5pt; background: #f5f5f5; border: 1px solid #ddd; padding: 6px; white-space: pre-wrap; word-break: break-word; page-break-inside: avoid; }
.portada { height: 240mm; display: flex; flex-direction: column; justify-content: center; }
.portada h1 { border: none; font-size: 30pt; page-break-before: auto; }
.portada .sub { font-size: 14pt; color: #444; }
.portada .meta { margin-top: 40px; font-size: 10.5pt; color: #555; }
"""


def main():
    hoy = datetime.date.today().strftime("%d/%m/%Y")
    cuerpos = []
    for p in PARTES:
        cuerpos.append(md_a_html(p.read_text(encoding="utf-8")))
    sql = SQL_F1.read_text(encoding="utf-8")
    anexo = (
        "<h1>Anexo A. SQL de la Fase 1</h1>"
        "<p>Archivo: <code>control_calidad/sql/fase1_usabilidad_tablas_full.sql</code>. "
        "Solo lectura. Ajustar región (<code>region-us</code>), <code>v_proyecto</code> y <code>v_dias</code>.</p>"
        f"<pre>{html.escape(sql)}</pre>"
        "<h1>Anexo B. Archivos de soporte</h1>"
        "<ul>"
        "<li><code>resultados/fase1_usabilidad_limpio.csv</code>: ranking completo de las 622 tablas con los dos conteos y el Pareto.</li>"
        "<li><code>resultados/zona_a_58.csv</code>: las 58 tablas del MVP.</li>"
        "<li><code>resultados/inventario_zona_a.csv</code>: tamaño, filas, última modificación y cobertura de reglas.</li>"
        "<li><code>resultados/particionamiento_zona_a.csv</code>: partición, clustering y filtro obligatorio.</li>"
        "<li><code>resultados/consumo_vs_particion.csv</code>: consumo de usuarios (bytes, slots) frente al particionamiento.</li>"
        "<li><code>docs/*.md</code>: documentos de cada fase en formato editable.</li>"
        "</ul>"
    )
    portada = (
        '<div class="portada"><h1>' + TITULO + "</h1>"
        '<div class="sub">Priorización, arquitectura de calidad, observabilidad y agente de remediación para las tablas <code>_full</code> en BigQuery</div>'
        f'<div class="meta">Proyecto GCP: sb-ecosistemaanalitico-lago<br>Fecha: {hoy}<br>Estado: propuesta para revisión (solo lectura, sin cambios en producción)</div></div>'
    )
    doc = f"<!doctype html><html lang='es'><head><meta charset='utf-8'><title>{TITULO}</title><style>{CSS}</style></head><body>{portada}{''.join(cuerpos)}{anexo}</body></html>"
    html_path = BASE / "propuesta_control_calidad.html"
    pdf_path = BASE / "propuesta_control_calidad.pdf"
    html_path.write_text(doc, encoding="utf-8")
    r = subprocess.run(
        [EDGE, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
         f"--print-to-pdf={pdf_path}", html_path.as_uri()],
        capture_output=True, text=True, timeout=180,
    )
    print("edge exit:", r.returncode, "| pdf:", pdf_path.exists(), pdf_path.stat().st_size if pdf_path.exists() else 0)


if __name__ == "__main__":
    main()
