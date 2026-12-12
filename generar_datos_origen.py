"""NovaRetail · generar_datos_origen.py

Generador sintético de los ficheros de origen de NovaRetail, a la espera
de los ficheros definitivos del proyecto.

Salida en datos_origen/, con los nombres que espera sql/02_bronze.sql:

  pedidos.csv          sistema de pedidos (OMS)
  event_log.csv        sistema de almacén y transporte
  tickets.json         herramienta de soporte
  ventas.csv           TPV de tiendas
  productos.csv        catálogo
  tiendas.csv          maestro de tiendas
  clientes.csv         CRM
  inventario.csv       foto semanal de stock
  fuente_externa.json  meteorología (Open-Meteo) y festivos (Nager.Date)

Todos los ficheros describen la misma empresa: los pedidos del OMS son los
mismos que sigue el event log y los que citan los tickets, y las tiendas de
ventas e inventario pertenecen a las cuatro regiones de los almacenes. Lo
que cambia es cómo los nombra cada sistema, igual que en la empresa real:

  concepto     OMS / soporte      almacén y transporte   tiendas          meteo
  pedido       ORD-000123         NR-00123               -                -
  región       ciudad (Madrid)    código (MAD)           inglés (Centre)  ISO (ES-MD)

La capa silver (sql/04_silver.sql) resuelve esas equivalencias.

Los pedidos llevan errores de calidad deliberados (importes negativos,
costes vacíos, fechas incoherentes, estados contradictorios y duplicados).
El event log lleva un 2 % de eventos duplicados. El resto de conjuntos
llega limpio.

Semillas fijas: cada ejecución produce los mismos ficheros, salvo
fuente_externa.json, que depende de la respuesta de las API. Sin conexión,
se usa una serie sintética con la misma forma, marcada con
origen = 'respaldo'.

Uso:
    python generar_datos_origen.py [carpeta_salida]
"""

import heapq
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

SALIDA = Path("datos_origen")

# Regiones y almacenes. Cada región tiene un almacén de referencia en su ciudad.
REGIONES = [
    # ciudad,      código almacén, región (tiendas), código ISO, latitud, longitud
    ("Barcelona", "BCN", "North",  "ES-CT", 41.3874, 2.1686),
    ("Madrid",    "MAD", "Centre", "ES-MD", 40.4168, -3.7038),
    ("Valencia",  "VLC", "East",   "ES-VC", 39.4699, -0.3763),
    ("Sevilla",   "SVQ", "South",  "ES-AN", 37.3891, -5.9845),
]
CIUDADES = [r[0] for r in REGIONES]
COD_ALMACEN = {r[0]: r[1] for r in REGIONES}

# Capacidad de almacén: preparadores, empaquetadores y minutos medios por tarea.
# Barcelona tiene un solo empaquetador y tareas más largas: es el cuello de botella.
ALMACENES = {
    "Madrid":    {"peso": 0.34, "pick": 2, "pack": 2, "min_pick": 11, "min_pack": 16},
    "Barcelona": {"peso": 0.30, "pick": 2, "pack": 1, "min_pick": 11, "min_pack": 42},
    "Valencia":  {"peso": 0.18, "pick": 1, "pack": 1, "min_pick": 11, "min_pack": 16},
    "Sevilla":   {"peso": 0.18, "pick": 1, "pack": 1, "min_pick": 11, "min_pack": 16},
}
TRANSPORTISTAS = {  # peso, horas de transporte (media, desviación)
    "RapidExpress": (0.45, 16, 4),
    "CityCourier":  (0.30, 19, 5),
    "EcoLogistic":  (0.25, 30, 9),
}
TURNO = (8, 22)          # horario de almacén
REPARTO = (9, 21)        # horario de entrega
RECOGIDAS = (13, 20)     # horas de recogida del transportista
INICIO = pd.Timestamp("2026-08-01")
CORTE = pd.Timestamp("2026-09-01")   # momento de la extracción


# ---------------------------------------------------------------------
# Pedidos y event log
# ---------------------------------------------------------------------
def _laborable(t, h0, h1):
    """Primer instante >= t dentro del horario [h0, h1)."""
    d = t.normalize()
    if t < d + pd.Timedelta(hours=h0):
        return d + pd.Timedelta(hours=h0)
    if t >= d + pd.Timedelta(hours=h1):
        return d + pd.Timedelta(days=1, hours=h0)
    return t


def _cola(listos, servidores, media_min, rng):
    """Cola FIFO con varios servidores en horario de almacén.

    listos: lista de (instante en que la tarea está lista, clave).
    Devuelve {clave: (fin, servidor)}.
    """
    libres = [(INICIO - pd.Timedelta(days=1), s) for s in range(servidores)]
    heapq.heapify(libres)
    salida = {}
    for listo, clave in sorted(listos):
        libre, s = heapq.heappop(libres)
        inicio = _laborable(max(listo, libre), *TURNO)
        duracion = pd.Timedelta(minutes=float(rng.gamma(4.0, media_min / 4.0)))
        fin = inicio + duracion
        if fin.hour >= TURNO[1] or fin.normalize() > inicio.normalize():
            inicio = _laborable(inicio.normalize() + pd.Timedelta(days=1), *TURNO)
            fin = inicio + duracion
        salida[clave] = (fin, s)
        heapq.heappush(libres, (fin, s))
    return salida


def generar_pedidos_y_eventos(n=1500, semilla=42):
    rng = np.random.default_rng(semilla)

    # Llegadas con más actividad a mediodía y por la noche.
    perfil = np.array([1, .6, .4, .3, .3, .4, .7, 1.1, 1.5, 1.8, 2.1, 2.3, 2.4, 2.2, 1.9, 1.8,
                       1.9, 2.1, 2.4, 2.7, 2.9, 2.8, 2.2, 1.5])
    creado = (INICIO + pd.to_timedelta(rng.integers(0, 31, n), "D")
              + pd.to_timedelta(rng.choice(24, n, p=perfil / perfil.sum()), "h")
              + pd.to_timedelta(rng.integers(0, 3600, n), "s"))
    pesos_alm = np.array([ALMACENES[c]["peso"] for c in CIUDADES])
    pesos_tr = np.array([v[0] for v in TRANSPORTISTAS.values()])
    base = pd.DataFrame({
        "num": np.arange(1, n + 1),
        "created_ts": creado,
        "ciudad": rng.choice(CIUDADES, n, p=pesos_alm / pesos_alm.sum()),
        "carrier": rng.choice(list(TRANSPORTISTAS), n, p=pesos_tr / pesos_tr.sum()),
        "channel": rng.choice(["web", "app", "marketplace"], n, p=[0.45, 0.40, 0.15]),
    }).sort_values("created_ts").reset_index(drop=True)
    base["num"] = np.arange(1, n + 1)   # numeración por orden de creación
    base["cancelado"] = rng.random(n) < 0.03

    eventos = []   # (num, activity, event_ts, resource)
    for r in base.itertuples():
        eventos.append((r.num, "created", r.created_ts, None))

    activos = base[~base["cancelado"]]
    empaquetado = {}
    for ciudad, grupo in activos.groupby("ciudad"):
        cap, cod = ALMACENES[ciudad], COD_ALMACEN[ciudad]
        pago = grupo["created_ts"] + pd.to_timedelta(rng.gamma(2, 2.5, len(grupo)), "m")
        pick = _cola(list(zip(pago, grupo["num"])), cap["pick"], cap["min_pick"], rng)
        for num, (fin, s) in pick.items():
            eventos.append((num, "picked", fin, f"{cod}-K{s + 1}"))
        pack = _cola([(pick[k][0], k) for k in grupo["num"]], cap["pack"], cap["min_pack"], rng)
        for num, (fin, s) in pack.items():
            eventos.append((num, "packed", fin, f"{cod}-E{s + 1}"))
            empaquetado[num] = fin

    entregado = {}
    for r in activos.itertuples():
        p = empaquetado[r.num]
        dia = p.normalize()
        candidatas = [dia + pd.Timedelta(hours=h) for h in RECOGIDAS
                      if dia + pd.Timedelta(hours=h) >= p + pd.Timedelta(minutes=15)]
        envio = candidatas[0] if candidatas else dia + pd.Timedelta(days=1, hours=RECOGIDAS[0])
        eventos.append((r.num, "shipped", envio, None))
        _, media, sd = TRANSPORTISTAS[r.carrier]
        entrega = _laborable(envio + pd.Timedelta(hours=float(max(4, rng.normal(media, sd)))), *REPARTO)
        eventos.append((r.num, "delivered", entrega, None))
        entregado[r.num] = entrega
        if rng.random() < 0.06:
            eventos.append((r.num, "returned", entrega + pd.Timedelta(days=float(rng.uniform(2, 10))), None))

    log = pd.DataFrame(eventos, columns=["num", "activity", "event_ts", "resource"])
    log["event_ts"] = log["event_ts"].dt.floor("s")
    log = log[log["event_ts"] < CORTE]   # lo posterior a la extracción aún no ha ocurrido

    # Pedidos tal como los guarda el OMS.
    base["delivered_true"] = base["num"].map(entregado)
    base["promised_ts"] = base["created_ts"] + pd.to_timedelta(rng.integers(24, 97, n), "h")
    entregado_ya = base["delivered_true"].notna() & (base["delivered_true"] < CORTE)
    base["status"] = np.where(base["cancelado"], "cancelled",
                              np.where(entregado_ya, "delivered", "in_transit"))
    revenue = rng.gamma(shape=3.0, scale=28.0, size=n).round(2)
    pedidos = pd.DataFrame({
        "order_id": [f"ORD-{i:06d}" for i in base["num"]],
        "store": base["ciudad"],
        "channel": base["channel"],
        "created_ts": base["created_ts"],
        "promised_ts": base["promised_ts"],
        "delivered_ts": base["delivered_true"].where(entregado_ya).dt.floor("s"),
        "status": base["status"],
        "revenue_eur": revenue,
        "variable_cost_eur": (revenue * rng.uniform(0.48, 0.79, size=n)).round(2),
    })

    # Errores de calidad deliberados en el OMS.
    idx = pedidos.index
    negativos = rng.choice(idx, 14, replace=False)
    pedidos.loc[negativos, "revenue_eur"] *= -1
    sin_coste = rng.choice(idx.difference(negativos), 32, replace=False)
    pedidos.loc[sin_coste, "variable_cost_eur"] = np.nan
    coste_alto = rng.choice(idx.difference(negativos).difference(sin_coste), 18, replace=False)
    pedidos.loc[coste_alto, "variable_cost_eur"] = (pedidos.loc[coste_alto, "revenue_eur"].abs() * 1.35).round(2)
    fecha_mal = rng.choice(idx.difference(negativos).difference(sin_coste), 17, replace=False)
    pedidos.loc[fecha_mal, "delivered_ts"] = pedidos.loc[fecha_mal, "created_ts"] - pd.Timedelta(hours=2)
    pedidos.loc[fecha_mal, "status"] = "delivered"
    estado_mal = rng.choice(idx.difference(fecha_mal), 21, replace=False)
    pedidos.loc[estado_mal, "status"] = "cancelled"
    pedidos.loc[estado_mal, "delivered_ts"] = pedidos.loc[estado_mal, "created_ts"] + pd.Timedelta(hours=40)
    duplicados = pedidos.sample(30, random_state=7)
    pedidos = pd.concat([pedidos, duplicados]).sample(frac=1, random_state=8).reset_index(drop=True)

    # Event log tal como lo guarda el sistema de almacén y transporte.
    log = log.merge(base[["num", "ciudad", "carrier"]], on="num")
    log = pd.DataFrame({
        "order_id": [f"NR-{i:05d}" for i in log["num"]],
        "activity": log["activity"],
        "event_ts": log["event_ts"],
        "resource": log["resource"],
        "warehouse": log["ciudad"].map(COD_ALMACEN),
        "carrier": log["carrier"].where(log["activity"].isin(["shipped", "delivered", "returned"])),
    })
    log = pd.concat([log, log.sample(frac=0.02, random_state=9)])   # entrega "al menos una vez"
    log = log.sort_values("event_ts", kind="stable").reset_index(drop=True)

    tardios = base.loc[(base["delivered_true"] > base["promised_ts"])
                       | (~base["cancelado"] & base["delivered_true"].isna()), "num"].tolist()
    return pedidos, log, base, tardios


# ---------------------------------------------------------------------
# Tickets de soporte
# ---------------------------------------------------------------------
TEMAS = {
    "delivery_delay": [
        "Mi pedido {order} debía llegar ayer y todavía no aparece",
        "El paquete {order} lleva varios días sin moverse",
        "Necesito saber cuándo llegará {order}, voy tarde para un regalo",
        "La entrega está retrasada y el seguimiento no cambia",
        "Prometisteis entrega rápida pero sigo esperando el pedido {order}",
    ],
    "return_refund": [
        "Quiero devolver {order} y no encuentro la etiqueta",
        "Hice una devolución pero el reembolso no ha llegado",
        "Necesito cancelar y recuperar el dinero de {order}",
        "El paquete fue devuelto al almacén, ¿cuándo recibiré el abono?",
        "La talla no me sirve y quiero tramitar la devolución",
    ],
    "payment_charge": [
        "Me habéis cobrado dos veces el pedido {order}",
        "El pago falla aunque mi tarjeta funciona",
        "Veo un cargo que no reconozco en mi cuenta",
        "El descuento no se aplicó y el importe cobrado es incorrecto",
        "La compra aparece pendiente y no sé si repetir el pago",
    ],
    "defective_product": [
        "El producto de {order} llegó roto y no funciona",
        "La pantalla tiene una grieta al abrir la caja",
        "El artículo hace un ruido extraño y parece defectuoso",
        "Falta una pieza y no puedo usar el producto",
        "Recibí el color equivocado y además está dañado",
    ],
    "account_access": [
        "No puedo iniciar sesión y el enlace de contraseña ha caducado",
        "Mi cuenta está bloqueada desde esta mañana",
        "No recibo el código de verificación para entrar",
        "Al acceder veo los datos de otro perfil",
        "Cambió mi correo y ahora no puedo recuperar la cuenta",
    ],
}
PREFIJOS = ["Hola, ", "Buenos días, ", "Necesito ayuda: ", "Por favor, ", "URGENTE: ", ""]
SUFIJOS = [" Gracias.", " ¿Podéis ayudarme?", " Espero respuesta hoy.", "", " Esto es frustrante."]


def generar_tickets(base, tardios, n=900, semilla=2026):
    """Tickets en texto libre. Los que citan un pedido usan su código del OMS.

    Las quejas por retraso se concentran en pedidos que de verdad llegaron
    tarde o siguen sin llegar.
    """
    rng = np.random.default_rng(semilla)
    creados = base.set_index("num")["created_ts"]
    todos = base["num"].tolist()
    filas = []
    for i in range(n):
        tema = rng.choice(list(TEMAS))
        if tema == "delivery_delay" and rng.random() < 0.8:
            num = int(rng.choice(tardios))
        else:
            num = int(rng.choice(todos))
        cuerpo = rng.choice(TEMAS[tema]).format(order=f"ORD-{num:06d}")
        cuerpo = rng.choice(PREFIJOS) + cuerpo + rng.choice(SUFIJOS)
        if rng.random() < 0.34:
            cuerpo += f" Mi correo es cliente{i}@example.com."
        if rng.random() < 0.20:
            cuerpo += f" Llámame al +34 6{rng.integers(0, 100_000_000):08d}."
        if rng.random() < 0.08:
            cuerpo += " Es la tercera vez que contacto y presentaré una reclamación."
        if rng.random() < 0.05:
            cuerpo += " Lo necesito antes de mañana por un viaje."
        # El ticket se abre después del pedido y antes de la extracción.
        margen = (CORTE - creados[num]).total_seconds()
        abierto = creados[num] + pd.Timedelta(seconds=float(rng.uniform(0.05, 0.95) * min(margen, 7 * 86400)))
        filas.append({
            "ticket_id": f"TKT-{i + 1:05d}",
            "created_ts": abierto.floor("s").isoformat(sep=" "),
            "channel": str(rng.choice(["email", "web_form", "chat"], p=[0.38, 0.34, 0.28])),
            "text": cuerpo,
        })
    filas.sort(key=lambda t: t["created_ts"])
    for i, t in enumerate(filas, start=1):   # numeración por orden de apertura
        t["ticket_id"] = f"TKT-{i:05d}"
    return filas


# ---------------------------------------------------------------------
# Ventas en tienda, catálogo, tiendas, clientes e inventario
# ---------------------------------------------------------------------
def generar_ventas(semilla=123):
    rng = np.random.default_rng(semilla)

    n_prod = 80
    categorias = np.array(["Electronics", "Home", "Sports", "Beauty", "Food"])
    productos = pd.DataFrame({
        "product_id": [f"P{i:03d}" for i in range(1, n_prod + 1)],
        "category": rng.choice(categorias, n_prod, p=[0.18, 0.24, 0.18, 0.20, 0.20]),
    })
    precio_base = {"Electronics": 115, "Home": 48, "Sports": 62, "Beauty": 29, "Food": 12}
    productos["price_eur"] = (productos["category"].map(precio_base) * rng.uniform(0.65, 1.45, n_prod)).round(2)
    productos["cost_eur"] = (productos["price_eur"] * rng.uniform(0.42, 0.72, n_prod)).round(2)

    # 12 tiendas, 3 por región. El maestro de tiendas usa los nombres de región en inglés.
    tiendas = pd.DataFrame({
        "store_id": [f"S{i:02d}" for i in range(1, 13)],
        "region": np.repeat([r[2] for r in REGIONES], 3),
        "format": rng.choice(["urban", "mall", "compact"], 12),
    })

    n_cli = 4_000
    clientes = pd.DataFrame({
        "customer_id": [f"C{i:05d}" for i in range(1, n_cli + 1)],
        "acquisition_channel": rng.choice(["organic", "paid_search", "social", "referral"], n_cli,
                                          p=[0.36, 0.28, 0.21, 0.15]),
        "signup_date": (pd.Timestamp("2025-10-01")
                        + pd.to_timedelta(rng.integers(0, 305, n_cli), unit="D")).date,
    })

    n_ventas = 90_000
    ventas = pd.DataFrame({
        "sale_id": [f"L{i:07d}" for i in range(1, n_ventas + 1)],
        "sale_ts": pd.Timestamp("2026-01-01") + pd.to_timedelta(rng.integers(0, 243 * 24 * 60, n_ventas), unit="m"),
        "product_id": rng.choice(productos["product_id"], n_ventas),
        "store_id": rng.choice(tiendas["store_id"], n_ventas),
        "customer_id": rng.choice(clientes["customer_id"], n_ventas),
        "units": rng.choice([1, 2, 3, 4], n_ventas, p=[0.70, 0.20, 0.08, 0.02]),
        "discount_pct": rng.choice([0, 5, 10, 15, 20, 30], n_ventas, p=[0.46, 0.12, 0.16, 0.12, 0.09, 0.05]),
    }).sort_values("sale_ts").reset_index(drop=True)

    semanas = pd.date_range("2026-06-01", "2026-08-31", freq="W-MON")
    inventario = pd.MultiIndex.from_product(
        [tiendas["store_id"], productos["product_id"], semanas], names=["store_id", "product_id", "semana"]
    ).to_frame(index=False)
    inventario["semana"] = inventario["semana"].dt.date
    inventario["on_hand_units"] = rng.poisson(22, len(inventario))
    inventario["on_order_units"] = rng.poisson(5, len(inventario))
    inventario["lead_time_days"] = rng.choice([2, 4, 7, 10, 14], len(inventario), p=[0.12, 0.24, 0.32, 0.20, 0.12])
    # Stock bajo en 85 combinaciones tienda-producto, para el análisis de rotura.
    riesgo = inventario[["store_id", "product_id"]].drop_duplicates().sample(85, random_state=5)
    en_riesgo = pd.MultiIndex.from_frame(inventario[["store_id", "product_id"]]).isin(pd.MultiIndex.from_frame(riesgo))
    inventario.loc[en_riesgo, "on_hand_units"] = rng.poisson(4, en_riesgo.sum())

    return ventas, productos, tiendas, clientes, inventario


# ---------------------------------------------------------------------
# Fuente externa: meteorología y festivos
# ---------------------------------------------------------------------
METEO_URL = "https://archive-api.open-meteo.com/v1/archive"
FESTIVOS_URL = "https://date.nager.at/api/v3/PublicHolidays/2026/ES"
DESDE, HASTA = "2026-01-01", "2026-08-31"

# Festivos de 2026 para el respaldo sin conexión: nacionales y de cada comunidad.
FESTIVOS_RESPALDO = {
    None: ["2026-01-01", "2026-01-06", "2026-04-03", "2026-05-01", "2026-08-15"],
    "ES-MD": ["2026-04-02", "2026-05-02"],
    "ES-CT": ["2026-04-06", "2026-06-24"],
    "ES-VC": ["2026-03-19", "2026-04-06"],
    "ES-AN": ["2026-02-28", "2026-04-02"],
}


def _get_json(url, params=None):
    import requests
    respuesta = requests.get(url, params=params, timeout=20)
    respuesta.raise_for_status()
    return respuesta.json()


def _meteo_respaldo(ciudad, dias, semilla=1):
    """Serie sintética con la forma de Open-Meteo: estacionalidad y lluvia ocasional."""
    rng = np.random.default_rng(CIUDADES.index(ciudad) + semilla)
    media_anual = {"Madrid": 21, "Barcelona": 21, "Valencia": 23, "Sevilla": 25}[ciudad]
    amplitud = {"Madrid": 11, "Barcelona": 7, "Valencia": 7, "Sevilla": 10}[ciudad]
    dia_anio = pd.DatetimeIndex(dias).dayofyear.to_numpy()
    tmax = np.round(media_anual + amplitud * np.sin(2 * np.pi * (dia_anio - 110) / 365)
                    + rng.normal(0, 2.5, len(dias)), 1)
    tmin = np.round(tmax - rng.uniform(8, 13, len(dias)), 1)
    lluvia = np.round(np.where(rng.random(len(dias)) < 0.15, rng.gamma(1.5, 4, len(dias)), 0.0), 1)
    return {"time": list(dias), "temperature_2m_max": tmax.tolist(),
            "temperature_2m_min": tmin.tolist(), "precipitation_sum": lluvia.tolist()}


def generar_fuente_externa():
    """Una fila por día y región (código ISO), con tiempo y festivo."""
    dias = pd.date_range(DESDE, HASTA).strftime("%Y-%m-%d").tolist()

    try:
        festivos_api = _get_json(FESTIVOS_URL)
        festivos = {}
        for f in festivos_api:
            for region in (f.get("counties") or [None]):
                festivos.setdefault(region, set()).add(f["date"])
        origen_festivos = "api"
    except Exception as e:
        print(f"  festivos: API no disponible ({type(e).__name__}), se usa la lista de respaldo")
        festivos = {k: set(v) for k, v in FESTIVOS_RESPALDO.items()}
        origen_festivos = "respaldo"

    filas = []
    for ciudad, _, _, iso, lat, lon in REGIONES:
        try:
            datos = _get_json(METEO_URL, {
                "latitude": lat, "longitude": lon, "start_date": DESDE, "end_date": HASTA,
                "daily": "temperature_2m_max,temperature_2m_min,precipitation_sum",
                "timezone": "Europe/Madrid",
            })["daily"]
            origen = "api"
        except Exception as e:
            print(f"  meteo {ciudad}: API no disponible ({type(e).__name__}), se usa la serie de respaldo")
            datos = _meteo_respaldo(ciudad, dias)
            origen = "respaldo"
        festivos_region = festivos.get(None, set()) | festivos.get(iso, set())
        for i, dia in enumerate(datos["time"]):
            filas.append({
                "fecha": dia,
                "region": iso,
                "tmax_c": datos["temperature_2m_max"][i],
                "tmin_c": datos["temperature_2m_min"][i],
                "lluvia_mm": datos["precipitation_sum"][i],
                "es_festivo": dia in festivos_region,
                "origen": origen if origen == origen_festivos else "mixto",
            })
    return filas


# ---------------------------------------------------------------------
def main(salida=SALIDA):
    salida = Path(salida)
    salida.mkdir(parents=True, exist_ok=True)

    def csv(df, nombre):
        df.to_csv(salida / nombre, index=False)
        print(f"  {nombre}: {len(df):,} filas")

    def js(filas, nombre):
        (salida / nombre).write_text(json.dumps(filas, ensure_ascii=False, indent=1), encoding="utf-8")
        print(f"  {nombre}: {len(filas):,} registros")

    pedidos, log, base, tardios = generar_pedidos_y_eventos()
    csv(pedidos, "pedidos.csv")
    csv(log, "event_log.csv")
    js(generar_tickets(base, tardios), "tickets.json")

    ventas, productos, tiendas, clientes, inventario = generar_ventas()
    csv(ventas, "ventas.csv")
    csv(productos, "productos.csv")
    csv(tiendas, "tiendas.csv")
    csv(clientes, "clientes.csv")
    csv(inventario, "inventario.csv")

    js(generar_fuente_externa(), "fuente_externa.json")


if __name__ == "__main__":
    main(*sys.argv[1:2])
