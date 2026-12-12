-- =====================================================================
-- NovaRetail · 01_estructura.sql
--
-- Contrato de datos de NovaRetail: estructura esperada de cada conjunto.
-- Una tabla vacía por conjunto, con columnas y tipos. 03_validacion.sql
-- compara los datos recibidos con estas tablas.
--
-- Marcas:
--   NO NULO         no admite vacíos
--   DATO PERSONAL   requiere enmascarado antes de exponerse
--   PROPUESTA       nombre o tipo pendiente de confirmar con los ficheros de origen
--
-- Esquema "contrato", separado del resto de tablas del proyecto.
-- Sin clave primaria: la clave de cada conjunto figura en su cabecera y
-- los duplicados se controlan en 03_validacion.sql.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS contrato;

-- ---------------------------------------------------------------------
-- pedidos · Pedidos de todos los canales. Estructurado, transaccional.
-- Una fila = un pedido. Clave: order_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.pedidos (
    order_id           VARCHAR,        -- identificador del pedido [NO NULO]
    store              VARCHAR,        -- tienda de origen [NO NULO]
    channel            VARCHAR,        -- canal de venta [NO NULO]
    created_ts         TIMESTAMP,      -- cuándo se creó el pedido [NO NULO]
    promised_ts        TIMESTAMP,      -- cuándo se prometió entregarlo [NO NULO]
    delivered_ts       TIMESTAMP,      -- cuándo se entregó (vacío si no se ha entregado)
    status             VARCHAR,        -- estado del pedido [NO NULO]
    revenue_eur        DECIMAL(12,2),  -- ingreso en euros [NO NULO; >= 0]
    variable_cost_eur  DECIMAL(12,2)   -- coste variable en euros [NO NULO; >= 0]
);

-- ---------------------------------------------------------------------
-- ventas · Ventas. Tabla de hechos que se une con productos, tiendas y clientes.
-- Una fila = una venta. Clave: sale_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.ventas (
    sale_id       VARCHAR,        -- identificador de la venta [NO NULO]
    sale_ts       TIMESTAMP,      -- cuándo se hizo la venta [NO NULO]
    product_id    VARCHAR,        -- enlaza con productos [NO NULO]
    store_id      VARCHAR,        -- enlaza con tiendas [NO NULO]
    customer_id   VARCHAR,        -- enlaza con clientes [NO NULO; DATO PERSONAL]
    units         INTEGER,        -- unidades vendidas [NO NULO; >= 1]
    discount_pct  DECIMAL(12,2)   -- descuento aplicado, en % [NO NULO; >= 0 y <= 100]
);

-- ---------------------------------------------------------------------
-- productos · Catálogo de productos con su categoría, precio y coste vigentes.
-- Una fila = un producto. Clave: product_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.productos (
    product_id  VARCHAR,        -- identificador del producto [NO NULO]
    category    VARCHAR,        -- categoría [NO NULO]
    price_eur   DECIMAL(12,2),  -- precio vigente [NO NULO; >= 0; PROPUESTA]
    cost_eur    DECIMAL(12,2)   -- coste vigente [NO NULO; >= 0; PROPUESTA]
);

-- ---------------------------------------------------------------------
-- tiendas · Tiendas físicas, repartidas en cuatro regiones.
-- Una fila = una tienda. Clave: store_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.tiendas (
    store_id  VARCHAR,        -- identificador de la tienda [NO NULO]
    region    VARCHAR,        -- una de las cuatro regiones [NO NULO]
    format    VARCHAR         -- formato de tienda [NO NULO]
);

-- ---------------------------------------------------------------------
-- clientes · Clientes con su canal de captación y fecha de alta.
-- Una fila = un cliente. Clave: customer_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.clientes (
    customer_id          VARCHAR,        -- identificador del cliente [NO NULO; DATO PERSONAL]
    acquisition_channel  VARCHAR,        -- canal por el que llegó [NO NULO]
    signup_date          DATE            -- fecha de alta [NO NULO]
);

-- ---------------------------------------------------------------------
-- inventario · Foto semanal del stock por tienda y producto.
-- Una fila = una tienda, un producto y una semana. Clave: store_id, product_id, semana.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.inventario (
    store_id        VARCHAR,        -- enlaza con tiendas [NO NULO]
    product_id      VARCHAR,        -- enlaza con productos [NO NULO]
    semana          DATE,           -- fecha de la foto semanal (en origen puede venir como número de semana) [NO NULO; PROPUESTA]
    on_hand_units   INTEGER,        -- unidades disponibles [NO NULO; >= 0]
    on_order_units  INTEGER,        -- unidades pedidas que aún no han llegado [NO NULO; >= 0]
    lead_time_days  INTEGER         -- días que tarda la reposición [NO NULO; >= 1]
);

-- ---------------------------------------------------------------------
-- tickets · Tickets de soporte en texto libre. El texto contiene datos personales.
-- Una fila = un ticket. Clave: ticket_id.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.tickets (
    ticket_id   VARCHAR,        -- identificador del ticket [NO NULO]
    created_ts  TIMESTAMP,      -- cuándo se abrió [NO NULO]
    channel     VARCHAR,        -- canal por el que entró [NO NULO]
    text        VARCHAR         -- mensaje del cliente [NO NULO; DATO PERSONAL]
);

-- ---------------------------------------------------------------------
-- facturas · Facturas de proveedor extraídas de páginas web y PDF.
-- Una fila = una factura. Clave: supplier, invoice_number.
-- Origen: PDF en datos_origen/facturas_pdf/, pasados a datos_origen/facturas.json
-- por facturas_pdf_a_json.py.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.facturas (
    invoice_number  VARCHAR,        -- número de factura [NO NULO; PROPUESTA]
    invoice_date    DATE,           -- fecha de factura [NO NULO; PROPUESTA]
    supplier        VARCHAR,        -- proveedor [NO NULO; PROPUESTA]
    base_eur        DECIMAL(12,2),  -- importe sin IVA [NO NULO; >= 0; PROPUESTA]
    vat_pct         DECIMAL(12,2),  -- tipo de IVA, en % [NO NULO; >= 0 y <= 100; PROPUESTA]
    vat_eur         DECIMAL(12,2),  -- cuota de IVA [NO NULO; >= 0; PROPUESTA]
    total_eur       DECIMAL(12,2),  -- importe total [NO NULO; >= 0; = base_eur + vat_eur; PROPUESTA]
    pdf_origen      VARCHAR         -- PDF del que se extrajo la factura [NO NULO]
);

-- ---------------------------------------------------------------------
-- fuente_externa · Variable externa obtenida de una API en JSON. Variable elegida: meteorología y festivos (PROPUESTA).
-- Una fila = un día en una región. Clave: fecha, region.
-- region llega como código ISO de comunidad (ES-MD...). La equivalencia con las
-- regiones de NovaRetail está en silver.eq_region (sql/04_silver.sql).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.fuente_externa (
    fecha       DATE,           -- día [NO NULO; PROPUESTA]
    region      VARCHAR,        -- región, para unir con tiendas [NO NULO; PROPUESTA]
    tmax_c      DECIMAL(12,2),  -- temperatura máxima, en °C [>= -30 y <= 55; PROPUESTA]
    tmin_c      DECIMAL(12,2),  -- temperatura mínima, en °C [>= -30 y <= 55; PROPUESTA]
    lluvia_mm   DECIMAL(12,2),  -- precipitación, en mm [>= 0; PROPUESTA]
    es_festivo  BOOLEAN,        -- si el día es festivo [NO NULO; PROPUESTA]
    origen      VARCHAR         -- de dónde sale el dato [valores: api, respaldo, mixto]
);

-- ---------------------------------------------------------------------
-- event_log · Eventos del proceso de fulfilment de cada pedido.
-- Una fila = un paso de un pedido. Clave: order_id, activity, event_ts.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE contrato.event_log (
    order_id   VARCHAR,        -- enlaza con pedidos [NO NULO]
    activity   VARCHAR,        -- paso del proceso [NO NULO; valores: created, picked, packed, shipped, delivered, returned]
    event_ts   TIMESTAMP,      -- cuándo ocurrió [NO NULO]
    resource   VARCHAR,        -- persona o equipo que lo hizo [DATO PERSONAL]
    warehouse  VARCHAR,        -- almacén [NO NULO]
    carrier    VARCHAR         -- transportista
);
