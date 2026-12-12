-- =====================================================================
-- NovaRetail · 04_silver.sql
--
-- Capa silver: datos limpios, con tipos y con un único código para cada
-- concepto, de forma que todos los sistemas se puedan cruzar.
--
-- Cada sistema de origen nombra las cosas a su manera:
--
--   concepto  pedidos / tickets   event log        tiendas         meteo
--   pedido    ORD-000123          NR-00123         -               -
--   región    ciudad (Madrid)     almacén (MAD)    inglés (Centre) ISO (ES-MD)
--
-- Códigos comunes en silver:
--   pedido   formato del sistema de pedidos: ORD- + 6 dígitos
--   región   Norte, Centro, Este, Sur (tabla silver.eq_region)
--
-- Reglas de paso de bronze a silver:
--   · Las filas con algún incumplimiento de 03_validacion.sql (salvo
--     duplicado) quedan fuera y se listan en silver.cuarentena.
--   · De cada grupo de duplicados se conserva la primera fila.
--   · El texto de los tickets pasa con correos y teléfonos enmascarados.
--     El texto original solo queda en bronze.
--
-- Al final, las comprobaciones de equivalencia y referencia (códigos sin
-- equivalencia, pedidos citados que no existen...) se añaden a
-- incumplimientos con las reglas "equivalencia" y "referencia".
--
-- Requiere haber ejecutado antes 02_bronze.sql y 03_validacion.sql.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS silver;

-- ---------------------------------------------------------------------
-- Equivalencias
-- ---------------------------------------------------------------------

-- Región: una fila por región de NovaRetail, con el código que usa cada sistema.
-- Cada región tiene un almacén de referencia en su ciudad.
CREATE OR REPLACE TABLE silver.eq_region (
    region          VARCHAR,   -- código común
    ciudad          VARCHAR,   -- pedidos.store
    cod_almacen     VARCHAR,   -- event_log.warehouse
    region_tiendas  VARCHAR,   -- tiendas.region
    cod_iso         VARCHAR    -- fuente_externa.region
);
INSERT INTO silver.eq_region VALUES
    ('Norte',  'Barcelona', 'BCN', 'North',  'ES-CT'),
    ('Centro', 'Madrid',    'MAD', 'Centre', 'ES-MD'),
    ('Este',   'Valencia',  'VLC', 'East',   'ES-VC'),
    ('Sur',    'Sevilla',   'SVQ', 'South',  'ES-AN');

-- Pedido: ORD-000123 y NR-00123 son el mismo pedido (mismo número, distinto
-- prefijo y relleno). Devuelve el código común o NULL si no tiene ese formato.
CREATE OR REPLACE MACRO id_pedido(x) AS (
    CASE WHEN regexp_matches(CAST(x AS VARCHAR), '^(ORD|NR)-[0-9]+$')
         THEN 'ORD-' || lpad(CAST(CAST(regexp_extract(CAST(x AS VARCHAR), '([0-9]+)$', 1) AS INTEGER) AS VARCHAR), 6, '0')
    END
);

-- Filas de un conjunto que no pasan a silver.
CREATE OR REPLACE MACRO filas_cuarentena(c) AS TABLE
    SELECT DISTINCT fila FROM incumplimientos
    WHERE conjunto = c AND fila IS NOT NULL AND regla NOT IN ('duplicado', 'equivalencia', 'referencia');

-- ---------------------------------------------------------------------
-- Cuarentena: filas de bronze apartadas y motivo
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.cuarentena AS
SELECT conjunto, fila, string_agg(DISTINCT regla || ' (' || columna || ')', '; ') AS motivos
FROM incumplimientos
WHERE fila IS NOT NULL AND regla NOT IN ('duplicado', 'equivalencia', 'referencia')
GROUP BY conjunto, fila
ORDER BY conjunto, fila;

-- ---------------------------------------------------------------------
-- pedidos · una fila por pedido
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.pedidos AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/pedidos.parquet')
SELECT
    id_pedido(b.order_id)                    AS order_id,
    r.region,
    CAST(b.channel AS VARCHAR)               AS channel,
    CAST(b.created_ts AS TIMESTAMP)          AS created_ts,
    CAST(b.promised_ts AS TIMESTAMP)         AS promised_ts,
    CAST(b.delivered_ts AS TIMESTAMP)        AS delivered_ts,
    CAST(b.status AS VARCHAR)                AS status,
    CAST(b.revenue_eur AS DECIMAL(12,2))     AS revenue_eur,
    CAST(b.variable_cost_eur AS DECIMAL(12,2)) AS variable_cost_eur
FROM b
LEFT JOIN silver.eq_region r ON CAST(b.store AS VARCHAR) = r.ciudad
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('pedidos'))
QUALIFY row_number() OVER (PARTITION BY b.order_id ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- event_log · una fila por paso de un pedido
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.event_log AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/event_log.parquet')
SELECT
    id_pedido(b.order_id)            AS order_id,
    CAST(b.order_id AS VARCHAR)      AS order_id_logistica,   -- código original, para trazabilidad
    CAST(b.activity AS VARCHAR)      AS activity,
    CAST(b.event_ts AS TIMESTAMP)    AS event_ts,
    CAST(b.resource AS VARCHAR)      AS resource,
    r.region,
    CAST(b.carrier AS VARCHAR)       AS carrier
FROM b
LEFT JOIN silver.eq_region r ON CAST(b.warehouse AS VARCHAR) = r.cod_almacen
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('event_log'))
QUALIFY row_number() OVER (PARTITION BY b.order_id, b.activity, b.event_ts ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- tickets · una fila por ticket, con el pedido citado y el texto enmascarado
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.tickets AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/tickets.parquet')
SELECT
    CAST(b.ticket_id AS VARCHAR)     AS ticket_id,
    CAST(b.created_ts AS TIMESTAMP)  AS created_ts,
    CAST(b.channel AS VARCHAR)       AS channel,
    -- pedido citado en el texto, en cualquiera de los dos formatos
    id_pedido(nullif(regexp_extract(CAST(b.text AS VARCHAR), '(ORD-[0-9]{6}|NR-[0-9]{5})', 1), '')) AS order_id,
    regexp_replace(
        regexp_replace(CAST(b.text AS VARCHAR), '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[CORREO]', 'g'),
        '(\+34[ ]?)?[6-9][0-9]{8}', '[TELÉFONO]', 'g'
    )                                AS text_enmascarado
FROM b
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('tickets'))
QUALIFY row_number() OVER (PARTITION BY b.ticket_id ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- Tiendas, productos, clientes
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.tiendas AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/tiendas.parquet')
SELECT CAST(b.store_id AS VARCHAR) AS store_id, r.region, CAST(b.format AS VARCHAR) AS format
FROM b
LEFT JOIN silver.eq_region r ON CAST(b.region AS VARCHAR) = r.region_tiendas
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('tiendas'))
QUALIFY row_number() OVER (PARTITION BY b.store_id ORDER BY b.fila) = 1;

CREATE OR REPLACE TABLE silver.productos AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/productos.parquet')
SELECT CAST(product_id AS VARCHAR) AS product_id, CAST(category AS VARCHAR) AS category,
       CAST(price_eur AS DECIMAL(12,2)) AS price_eur, CAST(cost_eur AS DECIMAL(12,2)) AS cost_eur
FROM b
WHERE fila NOT IN (SELECT fila FROM filas_cuarentena('productos'))
QUALIFY row_number() OVER (PARTITION BY product_id ORDER BY fila) = 1;

CREATE OR REPLACE TABLE silver.clientes AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/clientes.parquet')
SELECT CAST(customer_id AS VARCHAR) AS customer_id, CAST(acquisition_channel AS VARCHAR) AS acquisition_channel,
       CAST(signup_date AS DATE) AS signup_date
FROM b
WHERE fila NOT IN (SELECT fila FROM filas_cuarentena('clientes'))
QUALIFY row_number() OVER (PARTITION BY customer_id ORDER BY fila) = 1;

-- ---------------------------------------------------------------------
-- ventas · una fila por venta, con región e importes calculados
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.ventas AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/ventas.parquet')
SELECT
    CAST(b.sale_id AS VARCHAR)           AS sale_id,
    CAST(b.sale_ts AS TIMESTAMP)         AS sale_ts,
    CAST(b.product_id AS VARCHAR)        AS product_id,
    CAST(b.store_id AS VARCHAR)          AS store_id,
    t.region,
    CAST(b.customer_id AS VARCHAR)       AS customer_id,
    CAST(b.units AS INTEGER)             AS units,
    CAST(b.discount_pct AS DECIMAL(12,2)) AS discount_pct,
    -- precio y coste vigentes del catálogo
    CAST(CAST(b.units AS INTEGER) * p.price_eur * (1 - CAST(b.discount_pct AS DECIMAL(12,2)) / 100) AS DECIMAL(12,2)) AS importe_neto_eur,
    CAST(CAST(b.units AS INTEGER) * p.cost_eur AS DECIMAL(12,2)) AS coste_eur
FROM b
LEFT JOIN silver.tiendas t ON CAST(b.store_id AS VARCHAR) = t.store_id
LEFT JOIN silver.productos p ON CAST(b.product_id AS VARCHAR) = p.product_id
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('ventas'))
QUALIFY row_number() OVER (PARTITION BY b.sale_id ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- inventario · una fila por tienda, producto y semana
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.inventario AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/inventario.parquet')
SELECT CAST(b.store_id AS VARCHAR) AS store_id, t.region, CAST(b.product_id AS VARCHAR) AS product_id,
       CAST(b.semana AS DATE) AS semana, CAST(b.on_hand_units AS INTEGER) AS on_hand_units,
       CAST(b.on_order_units AS INTEGER) AS on_order_units, CAST(b.lead_time_days AS INTEGER) AS lead_time_days
FROM b
LEFT JOIN silver.tiendas t ON CAST(b.store_id AS VARCHAR) = t.store_id
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('inventario'))
QUALIFY row_number() OVER (PARTITION BY b.store_id, b.product_id, b.semana ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- fuente_externa · una fila por día y región
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.fuente_externa AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/fuente_externa.parquet')
SELECT CAST(b.fecha AS DATE) AS fecha, r.region, CAST(b.tmax_c AS DECIMAL(12,2)) AS tmax_c,
       CAST(b.tmin_c AS DECIMAL(12,2)) AS tmin_c, CAST(b.lluvia_mm AS DECIMAL(12,2)) AS lluvia_mm,
       CAST(b.es_festivo AS BOOLEAN) AS es_festivo, CAST(b.origen AS VARCHAR) AS origen
FROM b
LEFT JOIN silver.eq_region r ON CAST(b.region AS VARCHAR) = r.cod_iso
WHERE b.fila NOT IN (SELECT fila FROM filas_cuarentena('fuente_externa'))
QUALIFY row_number() OVER (PARTITION BY b.fecha, b.region ORDER BY b.fila) = 1;

-- ---------------------------------------------------------------------
-- facturas · una fila por factura
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.facturas AS
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/facturas.parquet')
SELECT CAST(invoice_number AS VARCHAR) AS invoice_number, CAST(invoice_date AS DATE) AS invoice_date,
       CAST(supplier AS VARCHAR) AS supplier, CAST(base_eur AS DECIMAL(12,2)) AS base_eur,
       CAST(vat_pct AS DECIMAL(12,2)) AS vat_pct, CAST(vat_eur AS DECIMAL(12,2)) AS vat_eur,
       CAST(total_eur AS DECIMAL(12,2)) AS total_eur, CAST(pdf_origen AS VARCHAR) AS pdf_origen
FROM b
WHERE fila NOT IN (SELECT fila FROM filas_cuarentena('facturas'))
QUALIFY row_number() OVER (PARTITION BY supplier, invoice_number ORDER BY fila) = 1;

-- ---------------------------------------------------------------------
-- Comprobaciones de equivalencia y referencia
--   equivalencia  un código de origen no está en silver.eq_region o no tiene
--                 el formato de pedido esperado
--   referencia    un código apunta a algo que no está en silver (por no
--                 existir o por estar en cuarentena)
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE regla IN ('equivalencia', 'referencia');

INSERT INTO incumplimientos
SELECT 'pedidos', NULL, 'store', 'equivalencia', store
FROM (SELECT DISTINCT CAST(store AS VARCHAR) AS store FROM 'lake/bronze/pedidos.parquet')
WHERE store NOT IN (SELECT ciudad FROM silver.eq_region);

INSERT INTO incumplimientos
SELECT 'event_log', NULL, 'warehouse', 'equivalencia', warehouse
FROM (SELECT DISTINCT CAST(warehouse AS VARCHAR) AS warehouse FROM 'lake/bronze/event_log.parquet')
WHERE warehouse NOT IN (SELECT cod_almacen FROM silver.eq_region);

INSERT INTO incumplimientos
SELECT 'event_log', NULL, 'order_id', 'equivalencia', order_id
FROM (SELECT DISTINCT CAST(order_id AS VARCHAR) AS order_id FROM 'lake/bronze/event_log.parquet')
WHERE id_pedido(order_id) IS NULL;

INSERT INTO incumplimientos
SELECT 'tiendas', NULL, 'region', 'equivalencia', region
FROM (SELECT DISTINCT CAST(region AS VARCHAR) AS region FROM 'lake/bronze/tiendas.parquet')
WHERE region NOT IN (SELECT region_tiendas FROM silver.eq_region);

INSERT INTO incumplimientos
SELECT 'fuente_externa', NULL, 'region', 'equivalencia', region
FROM (SELECT DISTINCT CAST(region AS VARCHAR) AS region FROM 'lake/bronze/fuente_externa.parquet')
WHERE region NOT IN (SELECT cod_iso FROM silver.eq_region);

-- Pedidos del event log que no están en silver.pedidos
INSERT INTO incumplimientos
SELECT 'event_log', NULL, 'order_id', 'referencia', order_id_logistica || ' → ' || order_id || ' no está en silver.pedidos'
FROM (SELECT DISTINCT order_id, order_id_logistica FROM silver.event_log)
WHERE order_id NOT IN (SELECT order_id FROM silver.pedidos);

-- Pedidos citados en tickets que no están en silver.pedidos
INSERT INTO incumplimientos
SELECT 'tickets', NULL, 'text', 'referencia', ticket_id || ': ' || order_id || ' no está en silver.pedidos'
FROM silver.tickets
WHERE order_id IS NOT NULL AND order_id NOT IN (SELECT order_id FROM silver.pedidos);

-- Ventas con producto, tienda o cliente que no está en su maestro
INSERT INTO incumplimientos
SELECT 'ventas', NULL, 'product_id', 'referencia', product_id FROM (SELECT DISTINCT product_id FROM silver.ventas)
WHERE product_id NOT IN (SELECT product_id FROM silver.productos)
UNION ALL
SELECT 'ventas', NULL, 'store_id', 'referencia', store_id FROM (SELECT DISTINCT store_id FROM silver.ventas)
WHERE store_id NOT IN (SELECT store_id FROM silver.tiendas)
UNION ALL
SELECT 'ventas', NULL, 'customer_id', 'referencia', customer_id FROM (SELECT DISTINCT customer_id FROM silver.ventas)
WHERE customer_id NOT IN (SELECT customer_id FROM silver.clientes);
