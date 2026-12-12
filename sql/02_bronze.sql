-- =====================================================================
-- NovaRetail · 02_bronze.sql
--
-- Capa bronze: copia fiel de cada fichero de origen en lake/bronze/, en
-- Parquet. En esta capa no se corrige ni se descarta nada. Se añaden dos
-- columnas de control:
--   _fichero     fichero de origen de la fila
--   _cargado_en  momento de la carga
--
-- Convenciones:
--   · Ficheros de origen en datos_origen/, con el nombre del conjunto
--     (datos_origen/pedidos.csv, datos_origen/tickets.json...).
--   · Facturas: llegan en PDF. facturas_pdf_a_json.py las convierte antes
--     en datos_origen/facturas.json, que es lo que lee este script.
--   · Lectura según formato:
--        CSV      read_csv('ruta', all_varchar = true, filename = true)
--        Parquet  read_parquet('ruta', filename = true)
--        JSON     read_json_auto('ruta', filename = true)
--     Los CSV se leen como texto (all_varchar) para conservar el valor
--     original sin interpretaciones de tipo.
--
-- Bloques independientes: si falta el fichero de un conjunto, solo falla
-- su bloque.
-- =====================================================================

-- pedidos
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/pedidos.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/pedidos.parquet' (FORMAT parquet);

-- ventas
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/ventas.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/ventas.parquet' (FORMAT parquet);

-- productos
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/productos.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/productos.parquet' (FORMAT parquet);

-- tiendas
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/tiendas.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/tiendas.parquet' (FORMAT parquet);

-- clientes
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/clientes.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/clientes.parquet' (FORMAT parquet);

-- inventario
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/inventario.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/inventario.parquet' (FORMAT parquet);

-- tickets
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_json_auto('datos_origen/tickets.json', filename = true)
) TO 'lake/bronze/tickets.parquet' (FORMAT parquet);

-- facturas
-- facturas.json lo genera facturas_pdf_a_json.py a partir de los PDF de
-- datos_origen/facturas_pdf/. La columna pdf_origen indica el PDF de cada fila.
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_json_auto('datos_origen/facturas.json', filename = true)
) TO 'lake/bronze/facturas.parquet' (FORMAT parquet);

-- fuente_externa
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_json_auto('datos_origen/fuente_externa.json', filename = true)
) TO 'lake/bronze/fuente_externa.parquet' (FORMAT parquet);

-- event_log
COPY (
    SELECT * EXCLUDE (filename), filename AS _fichero, now()::TIMESTAMP AS _cargado_en
    FROM read_csv('datos_origen/event_log.csv', all_varchar = true, filename = true)
) TO 'lake/bronze/event_log.parquet' (FORMAT parquet);
