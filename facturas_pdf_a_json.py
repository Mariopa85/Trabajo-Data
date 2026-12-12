"""NovaRetail · facturas_pdf_a_json.py

Extracción de facturas de proveedor en PDF a JSON.

Entrada:  datos_origen/facturas_pdf/*.pdf   (una factura por fichero)
Salida:   datos_origen/facturas.json        (una entrada por factura)

El JSON tiene las columnas de contrato.facturas (sql/01_estructura.sql) y
lo carga sql/02_bronze.sql. Un campo que no se encuentra en el PDF queda
vacío (null) y sql/03_validacion.sql lo registra como incumplimiento: aquí
no se descarta ninguna factura.

Formatos normalizados para que DuckDB los convierta sin ambigüedad:
  fechas   dd/mm/aaaa      -> aaaa-mm-dd
  importes 1.234,56 €      -> 1234.56

Las reglas de búsqueda (PATRONES) dependen del diseño de la factura. Si
un proveedor usa otras etiquetas ("Núm.", "Importe total"...), se añaden
como alternativa en la expresión regular correspondiente.

Uso:
    python facturas_pdf_a_json.py
    python facturas_pdf_a_json.py <carpeta_pdf> <fichero_json>
"""

import json
import re
import sys
from pathlib import Path

import pdfplumber

CARPETA_PDF = Path("datos_origen/facturas_pdf")
FICHERO_JSON = Path("datos_origen/facturas.json")

# Importe en formato español: 1.234,56 (el símbolo € es opcional)
IMPORTE = r"(-?\d{1,3}(?:\.\d{3})*,\d{2}|-?\d+,\d{2})\s*€?"

# Una expresión regular por campo. El grupo 1 es el valor buscado.
PATRONES = {
    "invoice_number": r"(?:N[ºo°]\.?\s*(?:de\s*)?factura|Factura\s*n[ºo°]\.?|N[úu]mero\s*de\s*factura)\s*:?\s*([A-Z0-9][A-Z0-9/\-\.]*)",
    "invoice_date": r"Fecha(?:\s*de\s*(?:factura|emisi[óo]n))?\s*:?\s*(\d{1,2}/\d{1,2}/\d{4})",
    "base_eur": r"Base\s*imponible\s*:?\s*" + IMPORTE,
    "vat_pct": r"IVA\s*\(?\s*(\d{1,2}(?:,\d+)?)\s*%",
    "vat_eur": r"IVA\s*\(?\s*\d{1,2}(?:,\d+)?\s*%\s*\)?\s*:?\s*" + IMPORTE,
    "total_eur": r"Total(?:\s*factura)?\s*:?\s*" + IMPORTE,
}


def leer_texto(pdf):
    """Texto de todas las páginas del PDF, unido por saltos de línea."""
    with pdfplumber.open(pdf) as documento:
        return "\n".join(pagina.extract_text() or "" for pagina in documento.pages)


def a_numero(valor):
    """'1.234,56' -> '1234.56'."""
    return valor.replace(".", "").replace(",", ".")


def a_fecha(valor):
    """'3/11/2026' -> '2026-11-03'."""
    dia, mes, anio = valor.split("/")
    return f"{anio}-{int(mes):02d}-{int(dia):02d}"


def buscar_proveedor(texto):
    """Proveedor: la línea anterior al primer CIF/NIF del documento.

    Supuesto: el emisor aparece en la cabecera, con su CIF debajo del
    nombre, antes que los datos del cliente.
    """
    lineas = [l.strip() for l in texto.splitlines() if l.strip()]
    for i, linea in enumerate(lineas):
        if re.match(r"(CIF|NIF)\s*:", linea, re.IGNORECASE) and i > 0:
            return lineas[i - 1]
    return None


def extraer_factura(pdf):
    """Campos de contrato.facturas a partir de un PDF."""
    texto = leer_texto(pdf)
    factura = {}
    for campo, patron in PATRONES.items():
        encontrado = re.search(patron, texto, re.IGNORECASE)
        factura[campo] = encontrado.group(1) if encontrado else None

    if factura["invoice_date"]:
        factura["invoice_date"] = a_fecha(factura["invoice_date"])
    for campo in ("base_eur", "vat_pct", "vat_eur", "total_eur"):
        if factura[campo]:
            factura[campo] = a_numero(factura[campo])

    return {
        "invoice_number": factura["invoice_number"],
        "invoice_date": factura["invoice_date"],
        "supplier": buscar_proveedor(texto),
        "base_eur": factura["base_eur"],
        "vat_pct": factura["vat_pct"],
        "vat_eur": factura["vat_eur"],
        "total_eur": factura["total_eur"],
        "pdf_origen": pdf.name,
    }


def main(carpeta=CARPETA_PDF, salida=FICHERO_JSON):
    carpeta, salida = Path(carpeta), Path(salida)
    pdfs = sorted(carpeta.glob("*.pdf"))
    if not pdfs:
        print(f"Sin PDF en {carpeta}: no se genera {salida}.")
        return []

    facturas = []
    for pdf in pdfs:
        try:
            factura = extraer_factura(pdf)
        except Exception as e:  # PDF dañado o protegido: se anota y se sigue
            print(f"  {pdf.name}: no se puede leer ({e})")
            continue
        vacios = [k for k, v in factura.items() if v is None]
        estado = f"sin {', '.join(vacios)}" if vacios else "completa"
        print(f"  {pdf.name}: {estado}")
        facturas.append(factura)

    salida.write_text(json.dumps(facturas, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"{salida}: {len(facturas)} facturas de {len(pdfs)} PDF")
    return facturas


if __name__ == "__main__":
    main(*sys.argv[1:3])
