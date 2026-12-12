-- =====================================================================
-- NovaRetail · 03_validacion.sql
--
-- Validación de lake/bronze/ contra el contrato de 01_estructura.sql.
-- No modifica los datos: registra cada incumplimiento en la tabla
-- "incumplimientos" (conjunto, fila, columna, regla y valor).
--
-- Reglas:
--   columnas   el fichero no trae una columna esperada, o trae una de más
--   vacío      una columna NO NULO viene vacía
--   tipo       el valor no se puede convertir al tipo esperado
--   rango      el número está fuera del rango permitido
--   valores    el valor no está en la lista permitida
--   duplicado  la clave del conjunto se repite
--   cuadre     los importes no cuadran entre sí (facturas: base + IVA = total)
--   coherencia los valores de una fila se contradicen (pedidos: entrega
--              anterior a la creación, cancelado con entrega, coste mayor
--              que el ingreso, entregado sin fecha de entrega)
--
-- Dos pasos por conjunto: columnas y reglas fila a fila. Si falta una
-- columna, el paso 2 falla, pero el paso 1 ya la ha registrado. Los
-- conjuntos que no están en bronze se saltan sin afectar al resto.
-- =====================================================================

CREATE TABLE IF NOT EXISTS incumplimientos (
    conjunto  VARCHAR,   -- conjunto de datos
    fila      BIGINT,    -- número de fila en bronze (vacío en las reglas de columnas)
    columna   VARCHAR,   -- columna afectada
    regla     VARCHAR,   -- regla que no se cumple
    valor     VARCHAR    -- valor que la incumple
);

-- Macros auxiliares. Reciben el valor tal como está en bronze.
CREATE OR REPLACE MACRO vacio(x)            AS (x IS NULL OR trim(CAST(x AS VARCHAR)) = '');
CREATE OR REPLACE MACRO no_es_numero(x)     AS (TRY_CAST(CAST(x AS VARCHAR) AS DOUBLE) IS NULL);
CREATE OR REPLACE MACRO no_es_entero(x)     AS (TRY_CAST(CAST(x AS VARCHAR) AS BIGINT) IS NULL);
CREATE OR REPLACE MACRO no_es_fecha(x)      AS (TRY_CAST(CAST(x AS VARCHAR) AS DATE) IS NULL);
CREATE OR REPLACE MACRO no_es_fecha_hora(x) AS (TRY_CAST(CAST(x AS VARCHAR) AS TIMESTAMP) IS NULL);
CREATE OR REPLACE MACRO no_es_booleano(x)   AS (TRY_CAST(CAST(x AS VARCHAR) AS BOOLEAN) IS NULL);
CREATE OR REPLACE MACRO numero(x)           AS (TRY_CAST(CAST(x AS VARCHAR) AS DOUBLE));

-- ---------------------------------------------------------------------
-- pedidos
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'pedidos';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'pedidos', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.pedidos)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/pedidos.parquet'))
UNION ALL
SELECT 'pedidos', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/pedidos.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.pedidos))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/pedidos.parquet')
SELECT 'pedidos', fila, 'order_id', 'vacío', NULL FROM b WHERE vacio(order_id)
UNION ALL
SELECT 'pedidos', fila, 'store', 'vacío', NULL FROM b WHERE vacio(store)
UNION ALL
SELECT 'pedidos', fila, 'channel', 'vacío', NULL FROM b WHERE vacio(channel)
UNION ALL
SELECT 'pedidos', fila, 'created_ts', 'vacío', NULL FROM b WHERE vacio(created_ts)
UNION ALL
SELECT 'pedidos', fila, 'created_ts', 'tipo', CAST(created_ts AS VARCHAR) FROM b WHERE NOT vacio(created_ts) AND no_es_fecha_hora(created_ts)
UNION ALL
SELECT 'pedidos', fila, 'promised_ts', 'vacío', NULL FROM b WHERE vacio(promised_ts)
UNION ALL
SELECT 'pedidos', fila, 'promised_ts', 'tipo', CAST(promised_ts AS VARCHAR) FROM b WHERE NOT vacio(promised_ts) AND no_es_fecha_hora(promised_ts)
UNION ALL
SELECT 'pedidos', fila, 'delivered_ts', 'tipo', CAST(delivered_ts AS VARCHAR) FROM b WHERE NOT vacio(delivered_ts) AND no_es_fecha_hora(delivered_ts)
UNION ALL
SELECT 'pedidos', fila, 'status', 'vacío', NULL FROM b WHERE vacio(status)
UNION ALL
SELECT 'pedidos', fila, 'revenue_eur', 'vacío', NULL FROM b WHERE vacio(revenue_eur)
UNION ALL
SELECT 'pedidos', fila, 'revenue_eur', 'tipo', CAST(revenue_eur AS VARCHAR) FROM b WHERE NOT vacio(revenue_eur) AND no_es_numero(revenue_eur)
UNION ALL
SELECT 'pedidos', fila, 'revenue_eur', 'rango', CAST(revenue_eur AS VARCHAR) FROM b WHERE numero(revenue_eur) < 0
UNION ALL
SELECT 'pedidos', fila, 'variable_cost_eur', 'vacío', NULL FROM b WHERE vacio(variable_cost_eur)
UNION ALL
SELECT 'pedidos', fila, 'variable_cost_eur', 'tipo', CAST(variable_cost_eur AS VARCHAR) FROM b WHERE NOT vacio(variable_cost_eur) AND no_es_numero(variable_cost_eur)
UNION ALL
SELECT 'pedidos', fila, 'variable_cost_eur', 'rango', CAST(variable_cost_eur AS VARCHAR) FROM b WHERE numero(variable_cost_eur) < 0
UNION ALL
SELECT 'pedidos', fila, 'delivered_ts', 'coherencia', 'entrega anterior a la creación'
FROM b WHERE TRY_CAST(CAST(delivered_ts AS VARCHAR) AS TIMESTAMP) < TRY_CAST(CAST(created_ts AS VARCHAR) AS TIMESTAMP)
UNION ALL
SELECT 'pedidos', fila, 'status', 'coherencia', 'cancelado con fecha de entrega'
FROM b WHERE CAST(status AS VARCHAR) = 'cancelled' AND NOT vacio(delivered_ts)
UNION ALL
SELECT 'pedidos', fila, 'status', 'coherencia', 'entregado sin fecha de entrega'
FROM b WHERE CAST(status AS VARCHAR) = 'delivered' AND vacio(delivered_ts)
UNION ALL
SELECT 'pedidos', fila, 'variable_cost_eur', 'coherencia', 'coste mayor que el ingreso: ' || CAST(variable_cost_eur AS VARCHAR) || ' > ' || CAST(revenue_eur AS VARCHAR)
FROM b WHERE numero(variable_cost_eur) > numero(revenue_eur) AND numero(revenue_eur) >= 0
UNION ALL
SELECT 'pedidos', fila, 'order_id', 'duplicado', coalesce(CAST(order_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY order_id) > 1;

-- ---------------------------------------------------------------------
-- ventas
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'ventas';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'ventas', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.ventas)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/ventas.parquet'))
UNION ALL
SELECT 'ventas', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/ventas.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.ventas))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/ventas.parquet')
SELECT 'ventas', fila, 'sale_id', 'vacío', NULL FROM b WHERE vacio(sale_id)
UNION ALL
SELECT 'ventas', fila, 'sale_ts', 'vacío', NULL FROM b WHERE vacio(sale_ts)
UNION ALL
SELECT 'ventas', fila, 'sale_ts', 'tipo', CAST(sale_ts AS VARCHAR) FROM b WHERE NOT vacio(sale_ts) AND no_es_fecha_hora(sale_ts)
UNION ALL
SELECT 'ventas', fila, 'product_id', 'vacío', NULL FROM b WHERE vacio(product_id)
UNION ALL
SELECT 'ventas', fila, 'store_id', 'vacío', NULL FROM b WHERE vacio(store_id)
UNION ALL
SELECT 'ventas', fila, 'customer_id', 'vacío', NULL FROM b WHERE vacio(customer_id)
UNION ALL
SELECT 'ventas', fila, 'units', 'vacío', NULL FROM b WHERE vacio(units)
UNION ALL
SELECT 'ventas', fila, 'units', 'tipo', CAST(units AS VARCHAR) FROM b WHERE NOT vacio(units) AND no_es_entero(units)
UNION ALL
SELECT 'ventas', fila, 'units', 'rango', CAST(units AS VARCHAR) FROM b WHERE numero(units) < 1
UNION ALL
SELECT 'ventas', fila, 'discount_pct', 'vacío', NULL FROM b WHERE vacio(discount_pct)
UNION ALL
SELECT 'ventas', fila, 'discount_pct', 'tipo', CAST(discount_pct AS VARCHAR) FROM b WHERE NOT vacio(discount_pct) AND no_es_numero(discount_pct)
UNION ALL
SELECT 'ventas', fila, 'discount_pct', 'rango', CAST(discount_pct AS VARCHAR) FROM b WHERE numero(discount_pct) < 0 OR numero(discount_pct) > 100
UNION ALL
SELECT 'ventas', fila, 'sale_id', 'duplicado', coalesce(CAST(sale_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY sale_id) > 1;

-- ---------------------------------------------------------------------
-- productos
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'productos';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'productos', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.productos)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/productos.parquet'))
UNION ALL
SELECT 'productos', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/productos.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.productos))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/productos.parquet')
SELECT 'productos', fila, 'product_id', 'vacío', NULL FROM b WHERE vacio(product_id)
UNION ALL
SELECT 'productos', fila, 'category', 'vacío', NULL FROM b WHERE vacio(category)
UNION ALL
SELECT 'productos', fila, 'price_eur', 'vacío', NULL FROM b WHERE vacio(price_eur)
UNION ALL
SELECT 'productos', fila, 'price_eur', 'tipo', CAST(price_eur AS VARCHAR) FROM b WHERE NOT vacio(price_eur) AND no_es_numero(price_eur)
UNION ALL
SELECT 'productos', fila, 'price_eur', 'rango', CAST(price_eur AS VARCHAR) FROM b WHERE numero(price_eur) < 0
UNION ALL
SELECT 'productos', fila, 'cost_eur', 'vacío', NULL FROM b WHERE vacio(cost_eur)
UNION ALL
SELECT 'productos', fila, 'cost_eur', 'tipo', CAST(cost_eur AS VARCHAR) FROM b WHERE NOT vacio(cost_eur) AND no_es_numero(cost_eur)
UNION ALL
SELECT 'productos', fila, 'cost_eur', 'rango', CAST(cost_eur AS VARCHAR) FROM b WHERE numero(cost_eur) < 0
UNION ALL
SELECT 'productos', fila, 'product_id', 'duplicado', coalesce(CAST(product_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY product_id) > 1;

-- ---------------------------------------------------------------------
-- tiendas
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'tiendas';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'tiendas', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.tiendas)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/tiendas.parquet'))
UNION ALL
SELECT 'tiendas', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/tiendas.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.tiendas))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/tiendas.parquet')
SELECT 'tiendas', fila, 'store_id', 'vacío', NULL FROM b WHERE vacio(store_id)
UNION ALL
SELECT 'tiendas', fila, 'region', 'vacío', NULL FROM b WHERE vacio(region)
UNION ALL
SELECT 'tiendas', fila, 'format', 'vacío', NULL FROM b WHERE vacio(format)
UNION ALL
SELECT 'tiendas', fila, 'store_id', 'duplicado', coalesce(CAST(store_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY store_id) > 1;

-- ---------------------------------------------------------------------
-- clientes
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'clientes';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'clientes', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.clientes)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/clientes.parquet'))
UNION ALL
SELECT 'clientes', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/clientes.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.clientes))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/clientes.parquet')
SELECT 'clientes', fila, 'customer_id', 'vacío', NULL FROM b WHERE vacio(customer_id)
UNION ALL
SELECT 'clientes', fila, 'acquisition_channel', 'vacío', NULL FROM b WHERE vacio(acquisition_channel)
UNION ALL
SELECT 'clientes', fila, 'signup_date', 'vacío', NULL FROM b WHERE vacio(signup_date)
UNION ALL
SELECT 'clientes', fila, 'signup_date', 'tipo', CAST(signup_date AS VARCHAR) FROM b WHERE NOT vacio(signup_date) AND no_es_fecha(signup_date)
UNION ALL
SELECT 'clientes', fila, 'customer_id', 'duplicado', coalesce(CAST(customer_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY customer_id) > 1;

-- ---------------------------------------------------------------------
-- inventario
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'inventario';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'inventario', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.inventario)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/inventario.parquet'))
UNION ALL
SELECT 'inventario', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/inventario.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.inventario))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/inventario.parquet')
SELECT 'inventario', fila, 'store_id', 'vacío', NULL FROM b WHERE vacio(store_id)
UNION ALL
SELECT 'inventario', fila, 'product_id', 'vacío', NULL FROM b WHERE vacio(product_id)
UNION ALL
SELECT 'inventario', fila, 'semana', 'vacío', NULL FROM b WHERE vacio(semana)
UNION ALL
SELECT 'inventario', fila, 'semana', 'tipo', CAST(semana AS VARCHAR) FROM b WHERE NOT vacio(semana) AND no_es_fecha(semana)
UNION ALL
SELECT 'inventario', fila, 'on_hand_units', 'vacío', NULL FROM b WHERE vacio(on_hand_units)
UNION ALL
SELECT 'inventario', fila, 'on_hand_units', 'tipo', CAST(on_hand_units AS VARCHAR) FROM b WHERE NOT vacio(on_hand_units) AND no_es_entero(on_hand_units)
UNION ALL
SELECT 'inventario', fila, 'on_hand_units', 'rango', CAST(on_hand_units AS VARCHAR) FROM b WHERE numero(on_hand_units) < 0
UNION ALL
SELECT 'inventario', fila, 'on_order_units', 'vacío', NULL FROM b WHERE vacio(on_order_units)
UNION ALL
SELECT 'inventario', fila, 'on_order_units', 'tipo', CAST(on_order_units AS VARCHAR) FROM b WHERE NOT vacio(on_order_units) AND no_es_entero(on_order_units)
UNION ALL
SELECT 'inventario', fila, 'on_order_units', 'rango', CAST(on_order_units AS VARCHAR) FROM b WHERE numero(on_order_units) < 0
UNION ALL
SELECT 'inventario', fila, 'lead_time_days', 'vacío', NULL FROM b WHERE vacio(lead_time_days)
UNION ALL
SELECT 'inventario', fila, 'lead_time_days', 'tipo', CAST(lead_time_days AS VARCHAR) FROM b WHERE NOT vacio(lead_time_days) AND no_es_entero(lead_time_days)
UNION ALL
SELECT 'inventario', fila, 'lead_time_days', 'rango', CAST(lead_time_days AS VARCHAR) FROM b WHERE numero(lead_time_days) < 1
UNION ALL
SELECT 'inventario', fila, 'store_id, product_id, semana', 'duplicado', coalesce(CAST(store_id AS VARCHAR), '') || ' | ' || coalesce(CAST(product_id AS VARCHAR), '') || ' | ' || coalesce(CAST(semana AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY store_id, product_id, semana) > 1;

-- ---------------------------------------------------------------------
-- tickets
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'tickets';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'tickets', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.tickets)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/tickets.parquet'))
UNION ALL
SELECT 'tickets', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/tickets.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.tickets))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/tickets.parquet')
SELECT 'tickets', fila, 'ticket_id', 'vacío', NULL FROM b WHERE vacio(ticket_id)
UNION ALL
SELECT 'tickets', fila, 'created_ts', 'vacío', NULL FROM b WHERE vacio(created_ts)
UNION ALL
SELECT 'tickets', fila, 'created_ts', 'tipo', CAST(created_ts AS VARCHAR) FROM b WHERE NOT vacio(created_ts) AND no_es_fecha_hora(created_ts)
UNION ALL
SELECT 'tickets', fila, 'channel', 'vacío', NULL FROM b WHERE vacio(channel)
UNION ALL
SELECT 'tickets', fila, 'text', 'vacío', NULL FROM b WHERE vacio(text)
UNION ALL
SELECT 'tickets', fila, 'ticket_id', 'duplicado', coalesce(CAST(ticket_id AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY ticket_id) > 1;

-- ---------------------------------------------------------------------
-- facturas
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'facturas';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'facturas', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.facturas)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/facturas.parquet'))
UNION ALL
SELECT 'facturas', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/facturas.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.facturas))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/facturas.parquet')
SELECT 'facturas', fila, 'invoice_number', 'vacío', NULL FROM b WHERE vacio(invoice_number)
UNION ALL
SELECT 'facturas', fila, 'invoice_date', 'vacío', NULL FROM b WHERE vacio(invoice_date)
UNION ALL
SELECT 'facturas', fila, 'invoice_date', 'tipo', CAST(invoice_date AS VARCHAR) FROM b WHERE NOT vacio(invoice_date) AND no_es_fecha(invoice_date)
UNION ALL
SELECT 'facturas', fila, 'supplier', 'vacío', NULL FROM b WHERE vacio(supplier)
UNION ALL
SELECT 'facturas', fila, 'base_eur', 'vacío', NULL FROM b WHERE vacio(base_eur)
UNION ALL
SELECT 'facturas', fila, 'base_eur', 'tipo', CAST(base_eur AS VARCHAR) FROM b WHERE NOT vacio(base_eur) AND no_es_numero(base_eur)
UNION ALL
SELECT 'facturas', fila, 'base_eur', 'rango', CAST(base_eur AS VARCHAR) FROM b WHERE numero(base_eur) < 0
UNION ALL
SELECT 'facturas', fila, 'vat_pct', 'vacío', NULL FROM b WHERE vacio(vat_pct)
UNION ALL
SELECT 'facturas', fila, 'vat_pct', 'tipo', CAST(vat_pct AS VARCHAR) FROM b WHERE NOT vacio(vat_pct) AND no_es_numero(vat_pct)
UNION ALL
SELECT 'facturas', fila, 'vat_pct', 'rango', CAST(vat_pct AS VARCHAR) FROM b WHERE numero(vat_pct) < 0 OR numero(vat_pct) > 100
UNION ALL
SELECT 'facturas', fila, 'vat_eur', 'vacío', NULL FROM b WHERE vacio(vat_eur)
UNION ALL
SELECT 'facturas', fila, 'vat_eur', 'tipo', CAST(vat_eur AS VARCHAR) FROM b WHERE NOT vacio(vat_eur) AND no_es_numero(vat_eur)
UNION ALL
SELECT 'facturas', fila, 'vat_eur', 'rango', CAST(vat_eur AS VARCHAR) FROM b WHERE numero(vat_eur) < 0
UNION ALL
SELECT 'facturas', fila, 'total_eur', 'vacío', NULL FROM b WHERE vacio(total_eur)
UNION ALL
SELECT 'facturas', fila, 'total_eur', 'tipo', CAST(total_eur AS VARCHAR) FROM b WHERE NOT vacio(total_eur) AND no_es_numero(total_eur)
UNION ALL
SELECT 'facturas', fila, 'total_eur', 'rango', CAST(total_eur AS VARCHAR) FROM b WHERE numero(total_eur) < 0
UNION ALL
-- Cuadre: total = base + IVA (margen de 1 céntimo por redondeo) y cuota = base × tipo
SELECT 'facturas', fila, 'total_eur', 'cuadre', CAST(total_eur AS VARCHAR) || ' ≠ ' || CAST(round(numero(base_eur) + numero(vat_eur), 2) AS VARCHAR)
FROM b WHERE abs(numero(total_eur) - (numero(base_eur) + numero(vat_eur))) > 0.01
UNION ALL
SELECT 'facturas', fila, 'vat_eur', 'cuadre', CAST(vat_eur AS VARCHAR) || ' ≠ ' || CAST(round(numero(base_eur) * numero(vat_pct) / 100, 2) AS VARCHAR)
FROM b WHERE abs(numero(vat_eur) - numero(base_eur) * numero(vat_pct) / 100) > 0.01
UNION ALL
SELECT 'facturas', fila, 'pdf_origen', 'vacío', NULL FROM b WHERE vacio(pdf_origen)
UNION ALL
SELECT 'facturas', fila, 'supplier, invoice_number', 'duplicado', coalesce(CAST(supplier AS VARCHAR), '') || ' | ' || coalesce(CAST(invoice_number AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY supplier, invoice_number) > 1;

-- ---------------------------------------------------------------------
-- fuente_externa
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'fuente_externa';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'fuente_externa', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.fuente_externa)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/fuente_externa.parquet'))
UNION ALL
SELECT 'fuente_externa', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/fuente_externa.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.fuente_externa))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/fuente_externa.parquet')
SELECT 'fuente_externa', fila, 'fecha', 'vacío', NULL FROM b WHERE vacio(fecha)
UNION ALL
SELECT 'fuente_externa', fila, 'fecha', 'tipo', CAST(fecha AS VARCHAR) FROM b WHERE NOT vacio(fecha) AND no_es_fecha(fecha)
UNION ALL
SELECT 'fuente_externa', fila, 'region', 'vacío', NULL FROM b WHERE vacio(region)
UNION ALL
SELECT 'fuente_externa', fila, 'tmax_c', 'tipo', CAST(tmax_c AS VARCHAR) FROM b WHERE NOT vacio(tmax_c) AND no_es_numero(tmax_c)
UNION ALL
SELECT 'fuente_externa', fila, 'tmax_c', 'rango', CAST(tmax_c AS VARCHAR) FROM b WHERE numero(tmax_c) < -30 OR numero(tmax_c) > 55
UNION ALL
SELECT 'fuente_externa', fila, 'tmin_c', 'tipo', CAST(tmin_c AS VARCHAR) FROM b WHERE NOT vacio(tmin_c) AND no_es_numero(tmin_c)
UNION ALL
SELECT 'fuente_externa', fila, 'tmin_c', 'rango', CAST(tmin_c AS VARCHAR) FROM b WHERE numero(tmin_c) < -30 OR numero(tmin_c) > 55
UNION ALL
SELECT 'fuente_externa', fila, 'lluvia_mm', 'tipo', CAST(lluvia_mm AS VARCHAR) FROM b WHERE NOT vacio(lluvia_mm) AND no_es_numero(lluvia_mm)
UNION ALL
SELECT 'fuente_externa', fila, 'lluvia_mm', 'rango', CAST(lluvia_mm AS VARCHAR) FROM b WHERE numero(lluvia_mm) < 0
UNION ALL
SELECT 'fuente_externa', fila, 'es_festivo', 'vacío', NULL FROM b WHERE vacio(es_festivo)
UNION ALL
SELECT 'fuente_externa', fila, 'es_festivo', 'tipo', CAST(es_festivo AS VARCHAR) FROM b WHERE NOT vacio(es_festivo) AND no_es_booleano(es_festivo)
UNION ALL
SELECT 'fuente_externa', fila, 'origen', 'valores', CAST(origen AS VARCHAR) FROM b WHERE NOT vacio(origen) AND CAST(origen AS VARCHAR) NOT IN ('api', 'respaldo', 'mixto')
UNION ALL
SELECT 'fuente_externa', fila, 'fecha, region', 'duplicado', coalesce(CAST(fecha AS VARCHAR), '') || ' | ' || coalesce(CAST(region AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY fecha, region) > 1;

-- ---------------------------------------------------------------------
-- event_log
-- ---------------------------------------------------------------------
DELETE FROM incumplimientos WHERE conjunto = 'event_log';

-- Paso 1: columnas que faltan o sobran
INSERT INTO incumplimientos
SELECT 'event_log', NULL, column_name, 'columnas', 'falta en el fichero'
FROM (DESCRIBE contrato.event_log)
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE SELECT * FROM 'lake/bronze/event_log.parquet'))
UNION ALL
SELECT 'event_log', NULL, column_name, 'columnas', 'no está en la estructura'
FROM (DESCRIBE SELECT * FROM 'lake/bronze/event_log.parquet')
WHERE column_name NOT IN (SELECT column_name FROM (DESCRIBE contrato.event_log))
  AND column_name NOT IN ('_fichero', '_cargado_en');

-- Paso 2: reglas fila a fila
INSERT INTO incumplimientos
WITH b AS (SELECT row_number() OVER () AS fila, * FROM 'lake/bronze/event_log.parquet')
SELECT 'event_log', fila, 'order_id', 'vacío', NULL FROM b WHERE vacio(order_id)
UNION ALL
SELECT 'event_log', fila, 'activity', 'vacío', NULL FROM b WHERE vacio(activity)
UNION ALL
SELECT 'event_log', fila, 'activity', 'valores', CAST(activity AS VARCHAR) FROM b WHERE NOT vacio(activity) AND CAST(activity AS VARCHAR) NOT IN ('created', 'picked', 'packed', 'shipped', 'delivered', 'returned')
UNION ALL
SELECT 'event_log', fila, 'event_ts', 'vacío', NULL FROM b WHERE vacio(event_ts)
UNION ALL
SELECT 'event_log', fila, 'event_ts', 'tipo', CAST(event_ts AS VARCHAR) FROM b WHERE NOT vacio(event_ts) AND no_es_fecha_hora(event_ts)
UNION ALL
SELECT 'event_log', fila, 'warehouse', 'vacío', NULL FROM b WHERE vacio(warehouse)
UNION ALL
SELECT 'event_log', fila, 'order_id, activity, event_ts', 'duplicado', coalesce(CAST(order_id AS VARCHAR), '') || ' | ' || coalesce(CAST(activity AS VARCHAR), '') || ' | ' || coalesce(CAST(event_ts AS VARCHAR), '')
FROM b QUALIFY count(*) OVER (PARTITION BY order_id, activity, event_ts) > 1;

-- ---------------------------------------------------------------------
-- Resumen de incumplimientos por conjunto, regla y columna
-- ---------------------------------------------------------------------
SELECT conjunto, regla, columna, COUNT(*) AS casos
FROM incumplimientos
GROUP BY ALL
ORDER BY conjunto, regla, columna;
