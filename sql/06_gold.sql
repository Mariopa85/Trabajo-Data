-- =====================================================================
-- NovaRetail · 06_gold.sql
--
-- Capa gold: tablas que cruzan los sistemas de NovaRetail con los códigos
-- comunes de silver. Son la base del dashboard y del modelo.
--
--   gold.pedidos_360        un pedido con todo lo que se sabe de él: OMS,
--                           pasos de almacén y transporte, tickets y el
--                           tiempo del día en su región
--   gold.flujo_por_region   tiempos por etapa (P50 y P90) por región y
--                           almacén, para localizar el cuello de botella
--   gold.region_dia         ventas en tienda, pedidos online, tickets y
--                           tiempo por región y día
--   gold.wip_diario         pedidos abiertos al cierre de cada día, por
--                           región y etapa (trabajo en curso)
--   gold.kpi_ingenuo_vs_validado
--                           los KPI de pedidos calculados sobre el dato
--                           bruto (bronze) y sobre el dato validado (silver)
--
-- Linaje:
--   pedidos_360       silver.pedidos + silver.event_log + silver.tickets + silver.fuente_externa
--   flujo_por_region  gold.pedidos_360
--   region_dia        silver.ventas + silver.pedidos + silver.tickets + silver.fuente_externa
--   wip_diario        gold.pedidos_360
--   kpi_ingenuo_vs_validado  lake/bronze/pedidos.parquet (ingenuo) y silver.pedidos + gold.pedidos_360 (validado)
--
-- Requiere haber ejecutado antes 05_tests.sql sin fallos.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS gold;

-- ---------------------------------------------------------------------
-- pedidos_360 · una fila por pedido
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.pedidos_360 AS
WITH pasos AS (
    SELECT
        order_id,
        min(event_ts) FILTER (WHERE activity = 'picked')    AS ts_picked,
        min(event_ts) FILTER (WHERE activity = 'packed')    AS ts_packed,
        min(event_ts) FILTER (WHERE activity = 'shipped')   AS ts_shipped,
        min(event_ts) FILTER (WHERE activity = 'delivered') AS ts_delivered_logistica,
        min(event_ts) FILTER (WHERE activity = 'returned')  AS ts_returned,
        any_value(carrier) FILTER (WHERE carrier IS NOT NULL) AS carrier
    FROM silver.event_log
    GROUP BY order_id
),
tickets AS (
    SELECT order_id, count(*) AS n_tickets
    FROM silver.tickets
    WHERE order_id IS NOT NULL
    GROUP BY order_id
)
SELECT
    p.order_id,
    p.region,
    p.channel,
    p.status,
    pa.carrier,
    p.created_ts,
    p.promised_ts,
    p.delivered_ts,
    pa.ts_picked,
    pa.ts_packed,
    pa.ts_shipped,
    pa.ts_delivered_logistica,
    pa.ts_returned,
    -- horas en cada etapa
    round(date_diff('second', p.created_ts, pa.ts_picked) / 3600, 2)              AS h_preparacion,
    round(date_diff('second', pa.ts_picked, pa.ts_packed) / 3600, 2)              AS h_empaquetado,
    round(date_diff('second', pa.ts_packed, pa.ts_shipped) / 3600, 2)             AS h_espera_recogida,
    round(date_diff('second', pa.ts_shipped, pa.ts_delivered_logistica) / 3600, 2) AS h_transporte,
    round(date_diff('second', p.created_ts, p.delivered_ts) / 3600, 2)            AS h_total,
    -- servicio
    CASE WHEN p.delivered_ts IS NOT NULL THEN p.delivered_ts <= p.promised_ts END AS a_tiempo,
    -- el OMS y la logística no coinciden en la fecha de entrega (más de 1 minuto)
    abs(date_diff('second', p.delivered_ts, pa.ts_delivered_logistica)) > 60      AS entrega_no_cuadra,
    pa.ts_returned IS NOT NULL                                                    AS devuelto,
    -- importes
    p.revenue_eur,
    p.variable_cost_eur,
    p.revenue_eur - p.variable_cost_eur                                           AS margen_eur,
    -- soporte
    coalesce(t.n_tickets, 0)                                                      AS n_tickets,
    -- contexto externo del día de creación
    fe.tmax_c,
    fe.lluvia_mm,
    fe.es_festivo
FROM silver.pedidos p
LEFT JOIN pasos pa USING (order_id)
LEFT JOIN tickets t USING (order_id)
LEFT JOIN silver.fuente_externa fe ON fe.region = p.region AND fe.fecha = CAST(p.created_ts AS DATE);

-- ---------------------------------------------------------------------
-- flujo_por_region · tiempos por etapa, en horas
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.flujo_por_region AS
SELECT
    region,
    count(*)                                                AS pedidos,
    round(quantile_cont(h_preparacion, 0.5), 1)             AS p50_preparacion,
    round(quantile_cont(h_preparacion, 0.9), 1)             AS p90_preparacion,
    round(quantile_cont(h_empaquetado, 0.5), 1)             AS p50_empaquetado,
    round(quantile_cont(h_empaquetado, 0.9), 1)             AS p90_empaquetado,
    round(quantile_cont(h_espera_recogida, 0.5), 1)         AS p50_espera_recogida,
    round(quantile_cont(h_espera_recogida, 0.9), 1)         AS p90_espera_recogida,
    round(quantile_cont(h_transporte, 0.5), 1)              AS p50_transporte,
    round(quantile_cont(h_transporte, 0.9), 1)              AS p90_transporte,
    round(quantile_cont(h_total, 0.5), 1)                   AS p50_total,
    round(quantile_cont(h_total, 0.9), 1)                   AS p90_total,
    round(100 * avg(CASE WHEN a_tiempo THEN 1 ELSE 0 END) FILTER (WHERE a_tiempo IS NOT NULL), 1) AS pct_a_tiempo
FROM gold.pedidos_360
WHERE status <> 'cancelled'
GROUP BY region
ORDER BY region;

-- ---------------------------------------------------------------------
-- region_dia · una fila por región y día
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.region_dia AS
WITH limites AS (
    SELECT min(f) AS desde, max(f) AS hasta
    FROM (
        SELECT CAST(sale_ts AS DATE) AS f FROM silver.ventas
        UNION ALL
        SELECT CAST(created_ts AS DATE) FROM silver.pedidos
    )
),
calendario AS (
    SELECT r.region, CAST(d.fecha AS DATE) AS fecha
    FROM silver.eq_region r,
         (SELECT unnest(generate_series(CAST(desde AS TIMESTAMP), CAST(hasta AS TIMESTAMP), INTERVAL 1 DAY)) AS fecha
          FROM limites) d
),
tienda AS (
    SELECT region, CAST(sale_ts AS DATE) AS fecha,
           count(*) AS ventas_tienda, sum(units) AS unidades_tienda,
           sum(importe_neto_eur) AS importe_tienda_eur, sum(importe_neto_eur - coste_eur) AS margen_tienda_eur
    FROM silver.ventas GROUP BY ALL
),
online AS (
    SELECT region, CAST(created_ts AS DATE) AS fecha,
           count(*) AS pedidos_online, sum(revenue_eur) AS importe_online_eur
    FROM silver.pedidos GROUP BY ALL
),
soporte AS (
    SELECT p.region, CAST(t.created_ts AS DATE) AS fecha, count(*) AS tickets
    FROM silver.tickets t JOIN silver.pedidos p USING (order_id)
    GROUP BY ALL
)
SELECT
    c.region,
    c.fecha,
    coalesce(ti.ventas_tienda, 0)       AS ventas_tienda,
    coalesce(ti.unidades_tienda, 0)     AS unidades_tienda,
    coalesce(ti.importe_tienda_eur, 0)  AS importe_tienda_eur,
    coalesce(ti.margen_tienda_eur, 0)   AS margen_tienda_eur,
    coalesce(o.pedidos_online, 0)       AS pedidos_online,
    coalesce(o.importe_online_eur, 0)   AS importe_online_eur,
    coalesce(s.tickets, 0)              AS tickets_con_pedido,
    fe.tmax_c,
    fe.tmin_c,
    fe.lluvia_mm,
    fe.es_festivo
FROM calendario c
LEFT JOIN tienda ti USING (region, fecha)
LEFT JOIN online o USING (region, fecha)
LEFT JOIN soporte s USING (region, fecha)
LEFT JOIN silver.fuente_externa fe USING (region, fecha)
ORDER BY c.region, c.fecha;

-- ---------------------------------------------------------------------
-- wip_diario · una fila por región, día y etapa
--
-- Pedidos abiertos a las 23:59:59 de cada día según la última actividad
-- registrada. Etapas:
--   en_preparacion     creado y aún sin empaquetar
--   espera_recogida    empaquetado y aún sin salir del almacén
--   en_transporte      enviado y aún sin entregar
-- Solo días con actividad de pedidos. Los cancelados no cuentan.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.wip_diario AS
WITH dias AS (
    SELECT DISTINCT CAST(created_ts AS DATE) AS fecha FROM gold.pedidos_360
),
corte AS (
    SELECT fecha, CAST(fecha AS TIMESTAMP) + INTERVAL 1 DAY - INTERVAL 1 SECOND AS ts FROM dias
),
estado AS (
    SELECT c.fecha, p.region,
        CASE
            WHEN p.ts_packed IS NULL OR p.ts_packed > c.ts THEN 'en_preparacion'
            WHEN p.ts_shipped IS NULL OR p.ts_shipped > c.ts THEN 'espera_recogida'
            WHEN coalesce(p.ts_delivered_logistica, p.delivered_ts) IS NULL
                 OR coalesce(p.ts_delivered_logistica, p.delivered_ts) > c.ts THEN 'en_transporte'
        END AS etapa
    FROM corte c
    JOIN gold.pedidos_360 p ON p.created_ts <= c.ts
    WHERE p.status <> 'cancelled'
)
SELECT region, fecha, etapa, count(*) AS pedidos_abiertos
FROM estado
WHERE etapa IS NOT NULL
GROUP BY ALL
ORDER BY region, fecha, etapa;

-- ---------------------------------------------------------------------
-- kpi_ingenuo_vs_validado · una fila por KPI
--
-- Ingenuo: lo que sale al sumar el fichero tal como llega, con duplicados,
-- importes negativos, costes vacíos y fechas imposibles.
-- Validado: lo que sale de silver, después de la validación y la
-- cuarentena.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.kpi_ingenuo_vs_validado AS
WITH bruto AS (
    SELECT
        CAST(order_id AS VARCHAR) AS order_id,
        TRY_CAST(created_ts AS TIMESTAMP)        AS created_ts,
        TRY_CAST(promised_ts AS TIMESTAMP)       AS promised_ts,
        TRY_CAST(delivered_ts AS TIMESTAMP)      AS delivered_ts,
        CAST(status AS VARCHAR)                  AS status,
        TRY_CAST(revenue_eur AS DOUBLE)          AS revenue_eur,
        TRY_CAST(variable_cost_eur AS DOUBLE)    AS variable_cost_eur
    FROM 'lake/bronze/pedidos.parquet'
),
ingenuo AS (
    SELECT
        count(*)                                                        AS pedidos,
        sum(revenue_eur)                                                AS ingresos_eur,
        sum(revenue_eur) - sum(variable_cost_eur)                       AS margen_eur,
        100 * (sum(revenue_eur) - sum(variable_cost_eur)) / sum(revenue_eur) AS margen_pct,
        100 * avg(CASE WHEN delivered_ts <= promised_ts THEN 1 ELSE 0 END) FILTER (WHERE delivered_ts IS NOT NULL) AS a_tiempo_pct,
        avg(date_diff('second', created_ts, delivered_ts) / 3600)       AS horas_entrega_media,
        100 * avg(CASE WHEN status = 'cancelled' THEN 1 ELSE 0 END)     AS cancelados_pct
    FROM bruto
),
validado AS (
    SELECT
        count(*)                                                        AS pedidos,
        sum(revenue_eur)                                                AS ingresos_eur,
        sum(margen_eur)                                                 AS margen_eur,
        100 * sum(margen_eur) / sum(revenue_eur)                        AS margen_pct,
        100 * avg(CASE WHEN a_tiempo THEN 1 ELSE 0 END) FILTER (WHERE a_tiempo IS NOT NULL) AS a_tiempo_pct,
        avg(h_total)                                                    AS horas_entrega_media,
        100 * avg(CASE WHEN status = 'cancelled' THEN 1 ELSE 0 END)     AS cancelados_pct
    FROM gold.pedidos_360
),
kpis AS (
    SELECT 1 AS orden, 'pedidos' AS kpi, i.pedidos::DOUBLE AS ingenuo, v.pedidos::DOUBLE AS validado FROM ingenuo i, validado v
    UNION ALL SELECT 2, 'ingresos (€)', i.ingresos_eur, v.ingresos_eur FROM ingenuo i, validado v
    UNION ALL SELECT 3, 'margen (€)', i.margen_eur, v.margen_eur FROM ingenuo i, validado v
    UNION ALL SELECT 4, 'margen (%)', i.margen_pct, v.margen_pct FROM ingenuo i, validado v
    UNION ALL SELECT 5, 'entregas a tiempo (%)', i.a_tiempo_pct, v.a_tiempo_pct FROM ingenuo i, validado v
    UNION ALL SELECT 6, 'horas medias hasta la entrega', i.horas_entrega_media, v.horas_entrega_media FROM ingenuo i, validado v
    UNION ALL SELECT 7, 'cancelados (%)', i.cancelados_pct, v.cancelados_pct FROM ingenuo i, validado v
)
SELECT kpi,
       round(ingenuo, 2)  AS ingenuo,
       round(validado, 2) AS validado,
       round(100 * (ingenuo - validado) / nullif(validado, 0), 1) AS desviacion_pct
FROM kpis
ORDER BY orden;
