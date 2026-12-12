# NovaRetail · plataforma de datos

Pipeline que recoge los datos de los sistemas de NovaRetail, los valida, los traduce a códigos comunes y los publica en tablas preparadas para el análisis y el cuadro de mando.

Hoy los sistemas de NovaRetail no se entienden entre sí. El sistema de pedidos registra un pedido como `ORD-000123` y el de almacén como `NR-00123`. La región Centro aparece como `Madrid`, `MAD`, `Centre` o `ES-MD` según quién la escriba. Este pipeline resuelve esas diferencias en un único sitio, de forma que cada indicador se calcula una sola vez y sobre datos comprobados.

## Ejecución

Requisitos: Python 3.10 o posterior.

Con [uv](https://docs.astral.sh/uv/), desde la carpeta del proyecto:

```
uv sync
uv run jupyter notebook ejecutar_sql.ipynb
```

Sin uv, la primera celda del notebook instala las librerías con `%pip install duckdb pandas pdfplumber requests`. Con uv no hace falta: las dependencias exactas están fijadas en `uv.lock`.

En el notebook: *Run All*. La ejecución completa tarda unos segundos y deja el resultado en `novaretail.duckdb`.

Los scripts SQL también se ejecutan desde la CLI de DuckDB, en orden y desde esta carpeta:

```
duckdb novaretail.duckdb < sql/01_estructura.sql
```

## Estructura

```
datos_origen/            ficheros tal como llegan de cada sistema
  facturas_pdf/          facturas de proveedor en PDF
lake/bronze/             copia fiel en Parquet (generada)
sql/
  01_estructura.sql      contrato de datos
  02_bronze.sql          carga en bronze
  03_validacion.sql      reglas de calidad
  04_silver.sql          limpieza, equivalencias y cuarentena
  05_tests.sql           tests críticos
  06_gold.sql            tablas de explotación
generar_datos_origen.py  datos sintéticos de origen (provisional)
facturas_pdf_a_json.py   extracción de facturas PDF a JSON
ejecutar_sql.ipynb       ejecución de todos los pasos en orden
```

## Flujo

```
datos_origen ─► bronze ─► validación ─► silver ─► tests ─► gold
 (CSV, JSON,    (Parquet,   (anota       (limpio,   (para si   (cruzado,
  PDF)           sin tocar)  errores)     códigos    algo       listo para
                                          comunes)   falla)     usar)
```

| Paso | Script | Qué hace |
|---|---|---|
| 0 | `generar_datos_origen.py` | Genera los ficheros de origen de todos los conjuntos. Es provisional: con los ficheros definitivos en `datos_origen/`, este paso se omite. |
| 1 | `01_estructura.sql` | Define el contrato: una tabla vacía por conjunto, con las columnas y los tipos esperados. Marca los campos obligatorios y los datos personales. |
| 2 | `facturas_pdf_a_json.py` | Lee las facturas en PDF y extrae número, fecha, proveedor, base, IVA y total a `datos_origen/facturas.json`. |
| 3 | `02_bronze.sql` | Copia cada fichero a Parquet sin modificarlo y añade `_fichero` y `_cargado_en`. Si algo falla más adelante, el dato original sigue disponible. |
| 4 | `03_validacion.sql` | Compara bronze con el contrato y anota cada problema en `incumplimientos`. No corrige nada. |
| 5 | `04_silver.sql` | Aparta en cuarentena las filas con errores, elimina duplicados, aplica tipos, traduce los códigos de cada sistema a uno común y enmascara correos y teléfonos en los tickets. |
| 6 | `05_tests.sql` | Comprueba los mínimos sobre silver. Si un test falla, la ejecución se detiene y gold no se construye. |
| 7 | `06_gold.sql` | Construye las tablas que cruzan pedidos, logística, soporte, ventas, tiempo y festivos. |

## Calidad de datos

**Reglas de validación** (`03_validacion.sql`). Cada incumplimiento queda registrado con el conjunto, la fila, la columna, la regla y el valor.

| Regla | Ejemplo |
|---|---|
| columnas | el fichero no trae `revenue_eur` |
| vacío | pedido sin `created_ts` |
| tipo | `delivered_ts` que no es una fecha |
| rango | ingreso negativo, descuento superior al 100 % |
| valores | actividad del event log fuera de la lista permitida |
| duplicado | el mismo `order_id` dos veces |
| coherencia | entrega anterior a la creación, pedido cancelado con fecha de entrega, coste mayor que el ingreso |
| cuadre | factura en la que base + IVA no da el total |
| equivalencia | código de origen sin traducción en `silver.eq_region` |
| referencia | ticket que cita un pedido que no está en silver |

**Cuarentena.** Las filas con algún incumplimiento (salvo duplicados, que se resuelven conservando la primera) no pasan a silver. Quedan listadas en `silver.cuarentena` con el motivo.

**Tests críticos** (`05_tests.sql`). Paran el pipeline si:

- falta alguna columna del contrato;
- queda algún código sin traducir;
- hay claves repetidas o vacías en pedidos, ventas o event log;
- alguna fila de pedidos, event log, tiendas o fuente externa no tiene región;
- alguna venta no encuentra su producto en el catálogo;
- quedan importes negativos o entregas anteriores a la creación en silver;
- algún ticket muestra un correo o un teléfono;
- un conjunto supera el 15 % de filas en cuarentena;
- falta el tiempo de algún día con pedidos.

El resultado de cada test queda en `resultados_tests`.

## Códigos comunes

| Concepto | Pedidos y tickets | Almacén y transporte | Tiendas | Meteorología | Código común |
|---|---|---|---|---|---|
| Pedido | `ORD-000123` | `NR-00123` | – | – | `ORD-000123` |
| Región | `Madrid` | `MAD` | `Centre` | `ES-MD` | `Centro` |

- `silver.eq_region`: una fila por región (Norte, Centro, Este, Sur) con el código de cada sistema. Añadir un sistema nuevo supone añadir una columna a esta tabla.
- `id_pedido()`: convierte cualquiera de los dos formatos de pedido al código común.
- En los tickets, el pedido se extrae del texto libre con una expresión regular.

## Tablas gold

| Tabla | Una fila es | Uso principal |
|---|---|---|
| `gold.pedidos_360` | un pedido | Seguimiento operativo: qué pedidos van tarde, en qué etapa están y si generan tickets. |
| `gold.flujo_por_region` | una región | Tiempos por etapa (P50 y P90) y % de entregas a tiempo. Localiza el cuello de botella. |
| `gold.wip_diario` | una región, un día y una etapa | Pedidos abiertos al cierre del día. Muestra dónde se acumula el trabajo. |
| `gold.region_dia` | una región y un día | Ventas en tienda, pedidos online, tickets, tiempo y festivos. Base para la previsión de demanda. |
| `gold.kpi_ingenuo_vs_validado` | un KPI | El mismo indicador calculado sobre el fichero bruto y sobre el dato validado. |

## Linaje de los indicadores

| Indicador | Cálculo | Tabla gold | Procedencia |
|---|---|---|---|
| Pedidos | recuento de pedidos validados | `pedidos_360` | `silver.pedidos` ← `bronze/pedidos` ← `pedidos.csv` |
| Ingresos online (€) | suma de `revenue_eur` | `pedidos_360`, `region_dia` | `silver.pedidos` ← `pedidos.csv` |
| Margen online (€ y %) | `revenue_eur − variable_cost_eur`; % sobre ingresos | `pedidos_360` | `silver.pedidos` ← `pedidos.csv` |
| Entregas a tiempo (%) | `delivered_ts <= promised_ts` sobre pedidos entregados | `pedidos_360`, `flujo_por_region` | `silver.pedidos` ← `pedidos.csv` |
| Horas hasta la entrega (P50, P90) | `delivered_ts − created_ts` | `pedidos_360`, `flujo_por_region` | `silver.pedidos` ← `pedidos.csv` |
| Horas por etapa (P50, P90) | diferencia entre actividades consecutivas: creación → picking → empaquetado → envío → entrega | `pedidos_360`, `flujo_por_region` | `silver.event_log` (código traducido con `id_pedido`) ← `event_log.csv` |
| WIP por etapa | pedidos creados y no cerrados en la etapa al final de cada día | `wip_diario` | `gold.pedidos_360` ← `silver.event_log` ← `event_log.csv` |
| Entrega no cuadra | la fecha de entrega del sistema de pedidos y la del de logística difieren más de 1 minuto | `pedidos_360` | `silver.pedidos` y `silver.event_log` |
| Devoluciones | pedido con actividad `returned` | `pedidos_360` | `silver.event_log` ← `event_log.csv` |
| Tickets por pedido | tickets cuyo texto cita el pedido | `pedidos_360`, `region_dia` | `silver.tickets` (pedido extraído del texto) ← `tickets.json` |
| Ventas en tienda (€) | `units × price_eur × (1 − discount_pct / 100)` | `region_dia` | `silver.ventas` + `silver.productos` + `silver.tiendas` (región vía `eq_region`) ← `ventas.csv`, `productos.csv`, `tiendas.csv` |
| Margen en tienda (€) | ventas en tienda − `units × cost_eur` | `region_dia` | igual que la fila anterior |
| Temperatura, lluvia y festivo | valor diario por región | `pedidos_360`, `region_dia` | `silver.fuente_externa` (región vía `eq_region`) ← `fuente_externa.json` ← Open-Meteo y Nager.Date |
| Desviación ingenuo frente a validado (%) | `(ingenuo − validado) / validado` para pedidos, ingresos, margen, entregas a tiempo, horas de entrega y cancelados | `kpi_ingenuo_vs_validado` | ingenuo: `bronze/pedidos`; validado: `silver.pedidos` y `gold.pedidos_360` |

## Supuestos y límites

- **Datos de origen provisionales.** `generar_datos_origen.py` sustituye a los ficheros definitivos. Con los ficheros reales, puede que haya que ajustar los nombres de columna marcados como PROPUESTA en el contrato.
- **Facturas PDF.** Las reglas de extracción (`PATRONES`, en `facturas_pdf_a_json.py`) se basan en el diseño de factura más habitual. Cada proveedor con un diseño distinto requiere añadir su etiqueta.
- **Fuente externa.** Si las API no responden, se usa una serie sintética con la misma forma, marcada con `origen = 'respaldo'`. Conviene revisar esa columna antes de usar el tiempo en un modelo.
- **Región de los pedidos online.** Se asigna por el almacén que los sirve, no por la dirección del cliente.
- **Alcance.** Este repositorio cubre ingesta, calidad y modelo de datos en local con DuckDB. La carga en un warehouse en la nube, los roles de acceso y el cuadro de mando parten de las tablas gold.
