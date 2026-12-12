-- =====================================================================
-- NovaRetail · 05_tests.sql
--
-- Tests críticos sobre silver. Si alguno falla, el script termina con
-- error y la capa gold no se construye: es preferible no publicar
-- indicadores a publicarlos sobre datos que no cumplen lo mínimo.
--
-- Cada test cuenta los casos que lo incumplen (fallos). Un test pasa con
-- 0 fallos. El detalle de todos los tests, pasen o no, queda en la tabla
-- resultados_tests.
--
-- Umbral de cuarentena: si más del 15 % de las filas de un conjunto queda
-- apartada, el problema está en el origen y no en filas sueltas.
--
-- Requiere haber ejecutado antes 04_silver.sql.
-- =====================================================================

CREATE OR REPLACE TABLE resultados_tests AS

-- Estructura: todos los conjuntos traen las columnas del contrato
SELECT 'estructura: no faltan columnas del contrato' AS test,
       count(*) AS fallos,
       string_agg(conjunto || '.' || columna, ', ') AS detalle
FROM incumplimientos WHERE regla = 'columnas' AND valor = 'falta en el fichero'

UNION ALL
-- Equivalencias: todos los códigos de origen tienen traducción
SELECT 'equivalencias: todos los códigos se traducen',
       count(*), string_agg(conjunto || '.' || columna || ' = ' || valor, ', ')
FROM incumplimientos WHERE regla = 'equivalencia'

UNION ALL
-- Claves: únicas y sin vacíos en silver
SELECT 'pedidos: order_id único y no vacío',
       count(*) FILTER (WHERE order_id IS NULL) + (count(*) - count(DISTINCT order_id)), NULL
FROM silver.pedidos

UNION ALL
SELECT 'ventas: sale_id único y no vacío',
       count(*) FILTER (WHERE sale_id IS NULL) + (count(*) - count(DISTINCT sale_id)), NULL
FROM silver.ventas

UNION ALL
SELECT 'event_log: un único evento por pedido, actividad y momento',
       count(*) - count(DISTINCT (order_id, activity, event_ts)), NULL
FROM silver.event_log

UNION ALL
-- Región resuelta en todas las tablas que la usan para cruzarse
SELECT 'región: resuelta en pedidos, event_log, tiendas y fuente_externa',
       (SELECT count(*) FROM silver.pedidos WHERE region IS NULL)
     + (SELECT count(*) FROM silver.event_log WHERE region IS NULL)
     + (SELECT count(*) FROM silver.tiendas WHERE region IS NULL)
     + (SELECT count(*) FROM silver.fuente_externa WHERE region IS NULL),
       NULL

UNION ALL
-- Ventas valoradas: cada venta encuentra su producto en el catálogo
SELECT 'ventas: todas con importe calculado',
       count(*) FILTER (WHERE importe_neto_eur IS NULL OR coste_eur IS NULL), NULL
FROM silver.ventas

UNION ALL
-- Pedidos en silver coherentes (la validación debe haber apartado los incoherentes)
SELECT 'pedidos: importes no negativos y entrega posterior a la creación',
       count(*) FILTER (WHERE revenue_eur < 0 OR variable_cost_eur < 0 OR delivered_ts < created_ts), NULL
FROM silver.pedidos

UNION ALL
-- Privacidad: ningún correo ni teléfono sin enmascarar en los tickets
SELECT 'privacidad: tickets sin correos ni teléfonos visibles',
       count(*), NULL
FROM silver.tickets
WHERE regexp_matches(text_enmascarado, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')
   OR regexp_matches(text_enmascarado, '(\+34[ ]?)?[6-9][0-9]{8}')

UNION ALL
-- Cuarentena por debajo del umbral en cada conjunto
SELECT 'cuarentena: ningún conjunto supera el 15 % de filas apartadas',
       count(*), string_agg(conjunto || ' (' || pct || ' %)', ', ')
FROM (
    SELECT c.conjunto, round(100.0 * c.filas / b.filas, 1) AS pct
    FROM (SELECT conjunto, count(*) AS filas FROM silver.cuarentena GROUP BY conjunto) c
    JOIN (
        SELECT 'pedidos' AS conjunto, count(*) AS filas FROM 'lake/bronze/pedidos.parquet'
        UNION ALL SELECT 'ventas', count(*) FROM 'lake/bronze/ventas.parquet'
        UNION ALL SELECT 'event_log', count(*) FROM 'lake/bronze/event_log.parquet'
        UNION ALL SELECT 'tickets', count(*) FROM 'lake/bronze/tickets.parquet'
        UNION ALL SELECT 'inventario', count(*) FROM 'lake/bronze/inventario.parquet'
        UNION ALL SELECT 'fuente_externa', count(*) FROM 'lake/bronze/fuente_externa.parquet'
    ) b USING (conjunto)
    WHERE 100.0 * c.filas / b.filas > 15
)

UNION ALL
-- Fuente externa: cubre todos los días con pedidos en cada región
SELECT 'fuente_externa: tiempo disponible para todos los días con pedidos',
       count(*), NULL
FROM (SELECT DISTINCT region, CAST(created_ts AS DATE) AS fecha FROM silver.pedidos) p
ANTI JOIN silver.fuente_externa fe USING (region, fecha);

-- Resultado de cada test
SELECT test, fallos, CASE WHEN fallos = 0 THEN 'OK' ELSE 'FALLA' END AS resultado, detalle
FROM resultados_tests;

-- Parada: si algún test falla, el script termina aquí con error
SELECT CASE WHEN count(*) > 0
            THEN error('Tests críticos fallidos: ' || string_agg(test || ' (' || fallos || ')', '; '))
       END
FROM resultados_tests
WHERE fallos > 0;
