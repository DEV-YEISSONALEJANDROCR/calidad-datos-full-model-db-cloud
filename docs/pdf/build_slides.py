"""Genera la presentación de 4 slides (PDF 16:9) con Edge headless. Sin dependencias externas."""
import subprocess
from pathlib import Path

BASE = Path(__file__).resolve().parent
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"

CSS = """
@page { size: 13.333in 7.5in; margin: 0; }
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; }
body { font-family: 'Segoe UI', Arial, sans-serif; color: #1a1a1a; }
.slide { width: 13.333in; height: 7.5in; padding: 0.45in 0.6in 0.35in 0.6in; page-break-after: always; overflow: hidden; position: relative; background: #fff; }
.slide:last-child { page-break-after: auto; }
.bar { position: absolute; left: 0; top: 0; width: 100%; height: 0.14in; background: #0b3d2e; }
h1 { font-size: 25pt; color: #0b3d2e; margin: 0.08in 0 0.04in 0; line-height: 1.15; }
.sub { font-size: 12.5pt; color: #555; margin-bottom: 0.16in; }
.cols { display: flex; gap: 0.28in; }
.col { flex: 1; }
h2 { font-size: 14pt; color: #0b3d2e; margin: 0 0 0.06in 0; border-bottom: 1.5px solid #cfd8d3; padding-bottom: 2px; }
ul { margin: 0 0 0.1in 0; padding-left: 0.22in; font-size: 12pt; line-height: 1.32; }
li { margin-bottom: 3px; }
.kpis { display: flex; gap: 0.2in; margin-bottom: 0.18in; }
.kpi { flex: 1; background: #eef4f0; border-left: 5px solid #0b3d2e; padding: 0.08in 0.14in; }
.kpi .n { font-size: 27pt; font-weight: 700; color: #0b3d2e; line-height: 1.05; }
.kpi .t { font-size: 10.5pt; color: #444; }
table { border-collapse: collapse; width: 100%; font-size: 11pt; margin-bottom: 0.1in; }
th { background: #0b3d2e; color: #fff; text-align: left; padding: 4px 8px; }
td { border: 1px solid #cfd8d3; padding: 4px 8px; }
tr.a td { background: #e3f1e8; font-weight: 600; }
.box { background: #f6f7f6; border: 1px solid #d7dcd9; padding: 0.09in 0.15in; margin-bottom: 0.12in; }
.note { font-size: 10pt; color: #666; }
.lvl { display: flex; gap: 0.12in; margin-bottom: 0.1in; }
.lv { flex: 1; border-top: 5px solid #0b3d2e; background: #f3f6f4; padding: 0.06in 0.1in; font-size: 10.5pt; line-height: 1.28; }
.lv b { color: #0b3d2e; font-size: 12pt; }
.foot { position: absolute; left: 0.6in; bottom: 0.14in; font-size: 9pt; color: #888; }
code { font-family: Consolas, monospace; font-size: 10pt; background: #eef1ef; padding: 0 2px; }
.step { display: flex; gap: 0.1in; margin-bottom: 0.1in; }
.st { flex: 1; background: #0b3d2e; color: #fff; padding: 0.08in 0.12in; font-size: 11pt; line-height: 1.25; }
.st b { font-size: 12.5pt; display: block; }
.st code { background: rgba(255,255,255,0.22); color: #fff; }
.big ul { font-size: 14pt; line-height: 1.38; }
.big table { font-size: 12.5pt; }
.big td, .big th { padding: 6px 10px; }
.big .lv { font-size: 12pt; }
.big .lv b { font-size: 13.5pt; }
.big .box { font-size: 13pt; }
.big h2 { font-size: 15.5pt; }
.big .st { font-size: 12.5pt; }
.big .kpi .t { font-size: 11.5pt; }
"""

S1 = """
<div class="slide big"><div class="bar"></div>
<h1>58 tablas concentran el 80 % del uso: ahí empieza el control de calidad</h1>
<div class="sub">Fase 1 · Priorización por uso real de las tablas <code>_full</code> (180 días, solo lectura)</div>
<div class="kpis">
 <div class="kpi"><div class="n">622</div><div class="t">tablas <code>_full</code> consultadas</div></div>
 <div class="kpi"><div class="n">19.561</div><div class="t">consultas de usuarios</div></div>
 <div class="kpi"><div class="n">58</div><div class="t">tablas del MVP (9,3 % del total)</div></div>
 <div class="kpi"><div class="n">80,24 %</div><div class="t">del uso en esas 58 (15.695 consultas)</div></div>
</div>
<div class="cols">
 <div class="col">
  <h2>Cómo se llegó</h2>
  <ul>
   <li>Fuente: <code>INFORMATION_SCHEMA.JOBS_BY_PROJECT</code> (metadatos, sin leer datos de negocio).</li>
   <li>Se cuentan consultas de usuarios (sin cuentas de servicio) y el total. Consultar una vista cuenta sobre su tabla <code>_full</code>.</li>
   <li>Pareto: orden por consultas, % acumulado; zona A hasta el 80 %.</li>
 </ul>
 </div>
 <div class="col">
  <h2>Resultado del Pareto</h2>
  <table>
   <tr><th>Zona</th><th>Tablas</th><th>% tablas</th><th>% consultas</th></tr>
   <tr class="a"><td>A (MVP)</td><td>58</td><td>9,3 %</td><td>80,24 %</td></tr>
   <tr><td>B</td><td>147</td><td>23,6 %</td><td>14,77 %</td></tr>
   <tr><td>C</td><td>417</td><td>67,0 %</td><td>4,99 %</td></tr>
  </table>
  <div class="box"><b>Top 3 por usuarios:</b> <code>t_facturacion_full</code> 11,0 % · <code>t_polizas_riesgos_endosos_full</code> 8,8 % · <code>t_resultados_comerciales_full</code> 6,6 %</div>
 </div>
</div>
<div class="foot">Control de calidad de datos · sb-ecosistemaanalitico-lago · 1/4</div></div>
"""

S2 = """
<div class="slide"><div class="bar"></div>
<h1>Arquitectura: reglas por tabla, medición barata y bandas dinámicas</h1>
<div class="sub">Fase 2 · Se evoluciona el motor <code>proc_dq_motor_v2</code> que ya existe, sin herramienta nueva</div>
<div class="cols">
 <div class="col">
  <h2>Propuesta</h2>
  <ul>
   <li><b>Reglas por tabla en YAML (Git)</b>, cargadas a la tabla de parametría. Cambios con revisión y historial.</li>
   <li><b>Controles:</b> frescura de carga y de dato, volumen, nulidad, unicidad, esquema y consistencia.</li>
   <li><b>Metadatos primero:</b> <code>TABLE_STORAGE</code>, <code>PARTITIONS</code>, <code>JOBS</code> cuestan casi 0 bytes. Nada de <code>SELECT *</code>.</li>
   <li><b>Volatilidad:</b> banda mediana ± k·MAD del mismo día de la semana (8 semanas), con festivos y piso relativo.</li>
   <li><b>Al final de cada SP:</b> el <code>CALL</code> a <code>proc_dq_tabla_central</code> que ya existe evalúa la paramétrica y los metadatos. Un solo log, sin programación adicional.</li>
  </ul>
  <h2>Opciones comparadas</h2>
  <table>
   <tr><th>Opción</th><th>Esfuerzo</th><th>Decisión</th></tr>
   <tr class="a"><td>Motor v2 + metadatos</td><td>Bajo a medio</td><td>Núcleo del MVP</td></tr>
   <tr><td>Dataplex Auto DQ</td><td>Bajo a medio</td><td>Solo reglas de columna</td></tr>
   <tr><td>Dataform / dbt tests</td><td>Alto</td><td>No: no vigilan SPs</td></tr>
   <tr><td>BigQuery ML (ARIMA_PLUS)</td><td>Medio a alto</td><td>Solo series difíciles</td></tr>
  </table>
 </div>
 <div class="col">
  <h2>Valor agregado: particionamiento y cuota</h2>
  <div class="kpis">
   <div class="kpi"><div class="n">22/58</div><div class="t">ya particionadas</div></div>
   <div class="kpi"><div class="n">89 %</div><div class="t">del consumo, en tablas ya particionadas</div></div>
  </div>
  <ul>
   <li>98 % de las consultas usa reserva de slots: <b>el ahorro se mide en cuota</b>.</li>
   <li>Particionar las 36 restantes ahorra poco: son pequeñas (688 GB en total).</li>
   <li>El potencial real está en tres frentes:
    <ul style="margin-top:3px">
     <li>3 tablas medianas sin partición que se leen casi completas (p. ej. <code>t_cliente_portal_aliados_full</code>).</li>
     <li>Tablas particionadas cuyas consultas no usan la partición (p. ej. <code>t_polizas_tom_ase_ben_vigentes_full</code>).</li>
     <li>4 tablas particionadas por una columna entera, no por fecha (incluye <code>t_facturacion_full</code>).</li>
    </ul></li>
   <li class="note">Cualquier cambio de partición requiere recrear tablas y ajustar SPs: fuera del alcance actual.</li>
  </ul>
 </div>
</div>
<div class="foot">Control de calidad de datos · sb-ecosistemaanalitico-lago · 2/4</div></div>
"""

S3 = """
<div class="slide big"><div class="bar"></div>
<h1>Ver, avisar y remediar: tablero, alertas y agente con autonomía gradual</h1>
<div class="sub">Fase 3 · Observabilidad y remediación sobre las 58 tablas del MVP</div>
<div class="cols">
 <div class="col">
  <h2>Tablero (Looker Studio)</h2>
  <ul>
   <li>Lee solo tablas de auditoría pequeñas: resultados, incidentes, estado diario por tabla y catálogo.</li>
   <li>Páginas: semáforo, tendencia vs banda, incidentes (MTTD: tiempo en detectar; MTTR: tiempo en resolver) y cobertura sobre el Pareto.</li>
  </ul>
 </div>
 <div class="col">
  <h2>Alertas</h2>
  <ul>
   <li>Despachador desacoplado (Cloud Run → Google Chat). El motor solo escribe resultados.</li>
   <li>Crítica: aviso inmediato. Media: resumen diario. Con deduplicación y cierre automático.</li>
   <li>Alerta propia si <b>el control no corrió</b>.</li>
  </ul>
 </div>
</div>
<h2>Agente de remediación (Vertex AI + Workflows + Cloud Run)</h2>
<ul style="margin-bottom:0.08in"><li>Investiga en solo lectura: ¿corrió el SP?, error del job, fuentes vacías o tardías, cambio de esquema, contención de recursos. Un runbook reúne la evidencia y Gemini la resume.</li></ul>
<div class="lvl">
 <div class="lv"><b>N0 · Informar</b><br>Diagnóstico y recomendación. Único nivel en el piloto.</div>
 <div class="lv"><b>N1 · Automático</b><br>Reintento controlado (máx. 2) si el error es transitorio, las fuentes están sanas y el dueño marcó la tabla como reintentable.</div>
 <div class="lv"><b>N2 · Aprobación humana</b><br>Propone el fix y espera aprobación en Chat. El agente no edita SPs.</div>
 <div class="lv"><b>N3 · Escalar</b><br>Causa desconocida o reintentos agotados: avisa al responsable.</div>
</div>
<div class="box"><b>Salvaguardas:</b> mínimo privilegio · al modelo solo van metadatos, nunca datos de negocio · acciones y herramientas de una lista permitida · interruptor global · bitácora completa · primero 4 semanas en modo sombra.</div>
<div class="foot">Control de calidad de datos · sb-ecosistemaanalitico-lago · 3/4</div></div>
"""

S4 = """
<div class="slide big"><div class="bar"></div>
<h1>MVP en etapas y decisiones que necesitamos</h1>
<div class="sub">Todo lo hecho hasta ahora es de solo lectura: no se modificó ningún esquema, dato ni SP</div>
<div class="step">
 <div class="st"><b>1 · Reglas base</b>Snapshots de metadatos y reglas de frescura y volumen para las 58 tablas (2 a 3 semanas, una persona)</div>
 <div class="st"><b>2 · En paralelo</b>2 semanas en modo <code>SIMULAR</code> frente al motor actual para medir falsos positivos</div>
 <div class="st"><b>3 · Alertas y tablero</b>Despachador a Chat y semáforo, activados por grupos de tablas</div>
 <div class="st"><b>4 · Reglas de negocio</b>Nulidad, unicidad y reglas propias en las 10 a 15 tablas más críticas</div>
 <div class="st"><b>5 · Agente</b>4 semanas en sombra; luego N1 en piloto y N2 con aprobación</div>
</div>
<div class="cols">
 <div class="col">
  <h2>Decisiones para el equipo</h2>
  <ul>
   <li>¿YAML en Git como fuente de verdad de las reglas?</li>
   <li>Responsable de cada tabla y aprobadores de acciones N2.</li>
   <li>¿Qué tablas son reintentables (carga idempotente)?</li>
   <li>¿Se aprueba un LLM (Vertex AI) con las salvaguardas, o se parte con runbook determinista?</li>
 </ul>
 </div>
 <div class="col">
  <h2>Dependencias y límites</h2>
  <ul>
   <li>APIs y permisos de GCP: Scheduler, Workflows, Pub/Sub, Cloud Run, Vertex AI, Data Transfer.</li>
   <li>Reutiliza <code>proc_dq_motor_v2</code> y la parametría actual.</li>
   <li>Normas internas: retención de 90 días, entornos separados, JFrog, FastAPI.</li>
   <li class="note">El uso excluye cuentas de servicio; el consumo de slots cubre solo consultas de una tabla. Los costos de las opciones son cualitativos y se validan con una prueba piloto.</li>
  </ul>
 </div>
</div>
<div class="foot">Control de calidad de datos · sb-ecosistemaanalitico-lago · 4/4</div></div>
"""


def main():
    doc = f"<!doctype html><html lang='es'><head><meta charset='utf-8'><title>Control de calidad: propuesta</title><style>{CSS}</style></head><body>{S1}{S2}{S3}{S4}</body></html>"
    h = BASE / "propuesta_slides.html"
    p = BASE / "propuesta_slides.pdf"
    h.write_text(doc, encoding="utf-8")
    r = subprocess.run([EDGE, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                        f"--print-to-pdf={p}", h.as_uri()], capture_output=True, text=True, timeout=180)
    print("edge exit:", r.returncode, "| pdf:", p.exists())


if __name__ == "__main__":
    main()
