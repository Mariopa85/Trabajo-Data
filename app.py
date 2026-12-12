"""
NovaRetail · Dashboard Ejecutivo y Operativo (Streamlit + DuckDB)

Conecta en modo solo lectura a `novaretail.duckdb` (capas Gold, Silver y Calidad)
y complementa con las tablas analíticas exportadas en `lake/gold/*.parquet`
(inventario, cohortes y clasificación de tickets).

Ejecución recomendada:
    streamlit run app.py
"""

from __future__ import annotations

from pathlib import Path
import duckdb
import pandas as pd
import plotly.express as px
import plotly.graph_objects as go
import streamlit as st

# ---------------------------------------------------------------------
# Configuración de página y estilo
# ---------------------------------------------------------------------
st.set_page_config(
    page_title="NovaRetail · Cuadro de Mando",
    page_icon="🛒",
    layout="wide",
    initial_sidebar_state="expanded",
)

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "novaretail.duckdb"
GOLD_PARQUET_DIR = BASE_DIR / "lake" / "gold"

COLOR_PALETTE = ["#2563EB", "#0EA5E9", "#10B981", "#F59E0B", "#EF4444", "#8B5CF6"]
REGION_COLORS = {
    "Centro": "#2563EB",
    "Norte": "#0EA5E9",
    "Este": "#10B981",
    "Sur": "#F59E0B",
}


# ---------------------------------------------------------------------
# Carga de datos (DuckDB + Parquet Gold complementarios)
# ---------------------------------------------------------------------
def _to_numeric_cols(df: pd.DataFrame, cols: list[str]) -> pd.DataFrame:
    """Convierte columnas DECIMAL/object de DuckDB a float64."""
    for col in cols:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors="coerce")
    return df


def _read_duckdb_table(con: duckdb.DuckDBPyConnection, query: str) -> pd.DataFrame:
    try:
        return con.execute(query).fetchdf()
    except Exception:
        return pd.DataFrame()


def _read_gold_parquet(filename: str) -> pd.DataFrame:
    path = GOLD_PARQUET_DIR / filename
    if path.exists():
        try:
            return pd.read_parquet(path)
        except Exception:
            return pd.DataFrame()
    return pd.DataFrame()


@st.cache_data(ttl=600, show_spinner="Cargando datos desde DuckDB...")
def load_all_data() -> dict[str, pd.DataFrame]:
    """Extrae las tablas Gold, Silver y de Calidad desde novaretail.duckdb."""
    if not DB_PATH.exists():
        st.error(f"No se encontró la base de datos en `{DB_PATH}`.")
        st.stop()

    con = duckdb.connect(str(DB_PATH), read_only=True)
    try:
        pedidos_360 = _read_duckdb_table(con, "SELECT * FROM gold.pedidos_360")
        flujo_por_region = _read_duckdb_table(con, "SELECT * FROM gold.flujo_por_region")
        region_dia = _read_duckdb_table(con, "SELECT * FROM gold.region_dia")
        wip_diario = _read_duckdb_table(con, "SELECT * FROM gold.wip_diario")
        kpi_ingenuo_vs_validado = _read_duckdb_table(
            con, "SELECT * FROM gold.kpi_ingenuo_vs_validado"
        )

        # Tablas Silver y Calidad útiles para segmentación y gobernanza
        clientes = _read_duckdb_table(con, "SELECT * FROM silver.clientes")
        cuarentena = _read_duckdb_table(con, "SELECT * FROM silver.cuarentena")
        incumplimientos = _read_duckdb_table(con, "SELECT * FROM main.incumplimientos")
        resultados_tests = _read_duckdb_table(con, "SELECT * FROM main.resultados_tests")
    finally:
        con.close()

    # Normalización de tipos en pedidos_360
    if not pedidos_360.empty:
        for ts_col in [
            "created_ts",
            "promised_ts",
            "delivered_ts",
            "ts_picked",
            "ts_packed",
            "ts_shipped",
            "ts_delivered_logistica",
            "ts_returned",
        ]:
            if ts_col in pedidos_360.columns:
                pedidos_360[ts_col] = pd.to_datetime(pedidos_360[ts_col], errors="coerce")
        pedidos_360["fecha"] = pedidos_360["created_ts"].dt.normalize()
        pedidos_360 = _to_numeric_cols(
            pedidos_360,
            [
                "h_preparacion",
                "h_empaquetado",
                "h_espera_recogida",
                "h_transporte",
                "h_total",
                "revenue_eur",
                "variable_cost_eur",
                "margen_eur",
                "n_tickets",
                "tmax_c",
                "lluvia_mm",
            ],
        )
        pedidos_360["carrier"] = pedidos_360["carrier"].fillna("Sin asignar")

    # Normalización de tipos en region_dia
    if not region_dia.empty:
        region_dia["fecha"] = pd.to_datetime(region_dia["fecha"], errors="coerce")
        region_dia = _to_numeric_cols(
            region_dia,
            [
                "ventas_tienda",
                "unidades_tienda",
                "importe_tienda_eur",
                "margen_tienda_eur",
                "pedidos_online",
                "importe_online_eur",
                "tickets_con_pedido",
                "tmax_c",
                "tmin_c",
                "lluvia_mm",
            ],
        )
        region_dia["importe_total_eur"] = (
            region_dia["importe_tienda_eur"].fillna(0)
            + region_dia["importe_online_eur"].fillna(0)
        )

    # Normalización de tipos en wip_diario
    if not wip_diario.empty:
        wip_diario["fecha"] = pd.to_datetime(wip_diario["fecha"], errors="coerce")

    if not clientes.empty and "signup_date" in clientes.columns:
        clientes["signup_date"] = pd.to_datetime(clientes["signup_date"], errors="coerce")

    # Tablas Gold generadas por los notebooks 07, 08 y 09
    riesgo_rotura = _read_gold_parquet("riesgo_rotura.parquet")
    resumen_riesgo_rotura = _read_gold_parquet("resumen_riesgo_rotura.parquet")
    cohortes = _read_gold_parquet("cohortes.parquet")
    sensibilidad_cohortes = _read_gold_parquet("sensibilidad_cohortes.parquet")
    tickets_clasificados = _read_gold_parquet("tickets_clasificados.parquet")
    resumen_tickets = _read_gold_parquet("resumen_tickets.parquet")
    metricas_clasificacion = _read_gold_parquet("metricas_clasificacion.parquet")

    if not tickets_clasificados.empty and "created_ts" in tickets_clasificados.columns:
        tickets_clasificados["created_ts"] = pd.to_datetime(
            tickets_clasificados["created_ts"], errors="coerce"
        )
        tickets_clasificados["fecha"] = tickets_clasificados["created_ts"].dt.normalize()

    if not cohortes.empty and "cohort_month" in cohortes.columns:
        cohortes["cohort_month"] = pd.to_datetime(cohortes["cohort_month"], errors="coerce")

    return {
        "pedidos_360": pedidos_360,
        "flujo_por_region": flujo_por_region,
        "region_dia": region_dia,
        "wip_diario": wip_diario,
        "kpi_ingenuo_vs_validado": kpi_ingenuo_vs_validado,
        "clientes": clientes,
        "cuarentena": cuarentena,
        "incumplimientos": incumplimientos,
        "resultados_tests": resultados_tests,
        "riesgo_rotura": riesgo_rotura,
        "resumen_riesgo_rotura": resumen_riesgo_rotura,
        "cohortes": cohortes,
        "sensibilidad_cohortes": sensibilidad_cohortes,
        "tickets_clasificados": tickets_clasificados,
        "resumen_tickets": resumen_tickets,
        "metricas_clasificacion": metricas_clasificacion,
    }


def fmt_eur(val: float) -> str:
    return f"{val:,.2f} €".replace(",", "X").replace(".", ",").replace("X", ".")


def fmt_int(val: float | int) -> str:
    return f"{int(round(val)):,}".replace(",", ".")


def _bucket_date(series: pd.Series, granularity: str) -> pd.Series:
    """Agrupa una serie datetime según la granularidad seleccionada."""
    s = pd.to_datetime(series, errors="coerce")
    if granularity == "Semanal":
        return s.dt.to_period("W-MON").dt.start_time
    if granularity == "Mensual":
        return s.dt.to_period("M").dt.start_time
    return s.dt.normalize()


def _filter_by_time(
    df: pd.DataFrame,
    date_col: str,
    ts_start: pd.Timestamp,
    ts_end: pd.Timestamp,
    sel_months: list[str] | None,
) -> pd.DataFrame:
    """Filtra un DataFrame por rango de fechas y, opcionalmente, por meses YYYY-MM."""
    if df.empty or date_col not in df.columns:
        return df.copy()
    mask = (df[date_col] >= ts_start) & (df[date_col] <= ts_end)
    if sel_months is not None:
        mask = mask & df[date_col].dt.strftime("%Y-%m").isin(sel_months)
    return df[mask].copy()


# ---------------------------------------------------------------------
# Inicio de la aplicación
# ---------------------------------------------------------------------
data = load_all_data()
pedidos_360 = data["pedidos_360"]
region_dia = data["region_dia"]
wip_diario = data["wip_diario"]
flujo_por_region = data["flujo_por_region"]
kpi_comp = data["kpi_ingenuo_vs_validado"]

# ---------------------------------------------------------------------
# Sidebar: Filtros Globales
# ---------------------------------------------------------------------
st.sidebar.title("🛒 NovaRetail")
st.sidebar.caption("Panel conectado a `novaretail.duckdb`")

all_regions = sorted(
    set(region_dia["region"].dropna().unique()).union(
        set(pedidos_360["region"].dropna().unique())
    )
)
sel_regions = st.sidebar.multiselect(
    "Región",
    options=all_regions,
    default=all_regions,
)

# Revisión temporal: rango de fechas, meses y granularidad global
st.sidebar.divider()
st.sidebar.subheader("📅 Revisión Temporal")

if not region_dia.empty:
    min_date = region_dia["fecha"].min().date()
    max_date = region_dia["fecha"].max().date()
    avail_months = sorted(region_dia["fecha"].dropna().dt.strftime("%Y-%m").unique())
else:
    min_date = pedidos_360["fecha"].min().date()
    max_date = pedidos_360["fecha"].max().date()
    avail_months = sorted(pedidos_360["fecha"].dropna().dt.strftime("%Y-%m").unique())

date_preset = st.sidebar.radio(
    "Modo de filtro temporal",
    options=[
        "Todo el histórico",
        "Seleccionar mes(es)",
        "Solo Agosto 2026 (Online + Tienda)",
        "Rango personalizado",
    ],
    index=0,
)

sel_months: list[str] | None = None
if date_preset == "Todo el histórico":
    start_date, end_date = min_date, max_date
elif date_preset == "Seleccionar mes(es)":
    sel_months = st.sidebar.multiselect(
        "Meses a revisar (AAAA-MM)",
        options=avail_months,
        default=avail_months[-2:] if len(avail_months) >= 2 else avail_months,
    )
    start_date, end_date = min_date, max_date
elif date_preset == "Solo Agosto 2026 (Online + Tienda)":
    aug_start = pd.Timestamp("2026-08-01").date()
    start_date = max(min_date, aug_start)
    end_date = max_date
else:
    date_range = st.sidebar.date_input(
        "Rango de fechas",
        value=(min_date, max_date),
        min_value=min_date,
        max_value=max_date,
    )
    if isinstance(date_range, (tuple, list)) and len(date_range) == 2:
        start_date, end_date = date_range[0], date_range[1]
    else:
        start_date, end_date = min_date, max_date

sel_granularity = st.sidebar.selectbox(
    "Granularidad de series temporales",
    options=["Diaria", "Semanal", "Mensual"],
    index=0,
)

st.sidebar.divider()
st.sidebar.subheader("Filtros de Operación Online")

all_channels = sorted(pedidos_360["channel"].dropna().unique()) if not pedidos_360.empty else []
sel_channels = st.sidebar.multiselect("Canal online", options=all_channels, default=all_channels)

all_statuses = sorted(pedidos_360["status"].dropna().unique()) if not pedidos_360.empty else []
sel_statuses = st.sidebar.multiselect("Estado de pedido", options=all_statuses, default=all_statuses)

all_carriers = sorted(pedidos_360["carrier"].dropna().unique()) if not pedidos_360.empty else []
sel_carriers = st.sidebar.multiselect("Transportista", options=all_carriers, default=all_carriers)

st.sidebar.divider()
st.sidebar.caption(
    "Nota: las ventas en tienda cubren **Ene–Ago 2026**, mientras que los pedidos online, "
    "WIP y tickets cubren **Agosto 2026**."
)

# ---------------------------------------------------------------------
# Aplicación de filtros
# ---------------------------------------------------------------------
ts_start = pd.Timestamp(start_date)
ts_end = pd.Timestamp(end_date)

f_region_dia = _filter_by_time(
    region_dia[region_dia["region"].isin(sel_regions)],
    "fecha",
    ts_start,
    ts_end,
    sel_months,
)

f_pedidos = _filter_by_time(
    pedidos_360[
        (pedidos_360["region"].isin(sel_regions))
        & (pedidos_360["channel"].isin(sel_channels))
        & (pedidos_360["status"].isin(sel_statuses))
        & (pedidos_360["carrier"].isin(sel_carriers))
    ],
    "fecha",
    ts_start,
    ts_end,
    sel_months,
)

f_wip = _filter_by_time(
    wip_diario[wip_diario["region"].isin(sel_regions)],
    "fecha",
    ts_start,
    ts_end,
    sel_months,
)

# ---------------------------------------------------------------------
# Encabezado principal
# ---------------------------------------------------------------------
st.title("NovaRetail · Cuadro de Mando Analítico")
periodo_txt = (
    f"Meses: **{', '.join(sel_months) if sel_months else 'Ninguno'}**"
    if sel_months is not None
    else f"Del **{start_date.strftime('%d/%m/%Y')}** al **{end_date.strftime('%d/%m/%Y')}**"
)
st.markdown(
    f"{periodo_txt} · Granularidad: **{sel_granularity}** "
    f"· Regiones activas: **{', '.join(sel_regions) if sel_regions else 'Ninguna'}**"
)

if not sel_regions:
    st.warning("Selecciona al menos una región en la barra lateral para visualizar los datos.")
    st.stop()

# ---------------------------------------------------------------------
# Pestañas principales
# ---------------------------------------------------------------------
tab_exec, tab_log, tab_inv, tab_coh, tab_tkt, tab_qual = st.tabs(
    [
        "📊 Resumen Omnicanal",
        "🚚 Logística y WIP",
        "📦 Inventario y Rotura",
        "👥 Clientes y Cohortes",
        "🎫 Soporte y Tickets",
        "🛡️ Calidad de Datos",
    ]
)

# =====================================================================
# TAB 1: RESUMEN EJECUTIVO Y OMNICANAL
# =====================================================================
with tab_exec:
    ventas_tienda_eur = f_region_dia["importe_tienda_eur"].sum()
    margen_tienda_eur = f_region_dia["margen_tienda_eur"].sum()
    unidades_tienda = f_region_dia["unidades_tienda"].sum()

    ventas_online_eur = f_pedidos["revenue_eur"].sum()
    margen_online_eur = f_pedidos["margen_eur"].sum()
    total_ingresos = ventas_tienda_eur + ventas_online_eur
    total_margen = margen_tienda_eur + margen_online_eur
    margen_pct = (100 * total_margen / total_ingresos) if total_ingresos > 0 else 0.0

    entregados_eval = f_pedidos["a_tiempo"].dropna()
    pct_on_time = (100 * entregados_eval.astype(bool).mean()) if len(entregados_eval) > 0 else 0.0

    c1, c2, c3, c4, c5 = st.columns(5)
    c1.metric("Ingresos Totales", fmt_eur(total_ingresos), f"Online: {fmt_eur(ventas_online_eur)}")
    c2.metric("Margen Bruto Total", fmt_eur(total_margen), f"{margen_pct:.1f}% s/ ingresos")
    c3.metric("Unidades Tienda", fmt_int(unidades_tienda), f"{fmt_int(f_region_dia['ventas_tienda'].sum())} tickets")
    c4.metric("Pedidos Online", fmt_int(len(f_pedidos)), f"Entregados a tiempo: {pct_on_time:.1f}%")
    c5.metric(
        "Tickets c/ Pedido",
        fmt_int(f_region_dia["tickets_con_pedido"].sum()),
        f"En periodo filtrado",
    )

    st.divider()

    col_left, col_right = st.columns([2, 1])

    with col_left:
        st.subheader(f"Evolución {sel_granularity} de Ingresos (Tienda vs Online)")
        ts_df = f_region_dia.copy()
        ts_df["periodo"] = _bucket_date(ts_df["fecha"], sel_granularity)
        ts_df = ts_df.groupby("periodo", as_index=False)[
            ["importe_tienda_eur", "importe_online_eur"]
        ].sum()
        ts_melt = ts_df.melt(
            id_vars="periodo",
            value_vars=["importe_tienda_eur", "importe_online_eur"],
            var_name="Canal",
            value_name="Ingresos (€)",
        )
        ts_melt["Canal"] = ts_melt["Canal"].map(
            {"importe_tienda_eur": "Tienda física", "importe_online_eur": "Online"}
        )
        fig_ts = px.area(
            ts_melt,
            x="periodo",
            y="Ingresos (€)",
            color="Canal",
            color_discrete_map={"Tienda física": "#2563EB", "Online": "#10B981"},
            labels={"periodo": "Fecha"},
        )
        fig_ts.update_layout(height=360, margin=dict(l=10, r=10, t=20, b=10), legend_title_text="")
        st.plotly_chart(fig_ts, width="stretch")

    with col_right:
        st.subheader("Ingresos por Región y Canal")
        reg_tienda = f_region_dia.groupby("region", as_index=False)["importe_tienda_eur"].sum()
        reg_online = f_pedidos.groupby("region", as_index=False)["revenue_eur"].sum()
        reg_df = pd.merge(reg_tienda, reg_online, on="region", how="outer").fillna(0)
        reg_melt = reg_df.melt(
            id_vars="region",
            value_vars=["importe_tienda_eur", "revenue_eur"],
            var_name="Canal",
            value_name="Ingresos (€)",
        )
        reg_melt["Canal"] = reg_melt["Canal"].map(
            {"importe_tienda_eur": "Tienda física", "revenue_eur": "Online"}
        )
        fig_reg = px.bar(
            reg_melt,
            x="region",
            y="Ingresos (€)",
            color="Canal",
            barmode="group",
            color_discrete_map={"Tienda física": "#2563EB", "Online": "#10B981"},
            labels={"region": "Región"},
        )
        fig_reg.update_layout(height=360, margin=dict(l=10, r=10, t=20, b=10), legend_title_text="")
        st.plotly_chart(fig_reg, width="stretch")

    st.subheader("Contexto Externo: Meteorología y Festivos")
    c_w1, c_w2 = st.columns(2)
    with c_w1:
        fest_df = f_region_dia.copy()
        fest_df["Tipo día"] = fest_df["es_festivo"].map({True: "Festivo", False: "Laborable / Fin de semana"})
        fest_agg = fest_df.groupby("Tipo día", as_index=False)[
            ["importe_tienda_eur", "importe_online_eur"]
        ].mean()
        fest_melt = fest_agg.melt(
            id_vars="Tipo día",
            value_vars=["importe_tienda_eur", "importe_online_eur"],
            var_name="Canal",
            value_name="Ingreso medio diario por región (€)",
        )
        fest_melt["Canal"] = fest_melt["Canal"].map(
            {"importe_tienda_eur": "Tienda física", "importe_online_eur": "Online"}
        )
        fig_fest = px.bar(
            fest_melt,
            x="Tipo día",
            y="Ingreso medio diario por región (€)",
            color="Canal",
            barmode="group",
            color_discrete_map={"Tienda física": "#2563EB", "Online": "#10B981"},
            title="Impacto de Festivos en Ingreso Medio Diario",
        )
        fig_fest.update_layout(height=320, margin=dict(l=10, r=10, t=40, b=10))
        st.plotly_chart(fig_fest, width="stretch")

    with c_w2:
        weather_df = f_region_dia.dropna(subset=["tmax_c", "lluvia_mm"]).copy()
        weather_df["Con lluvia"] = weather_df["lluvia_mm"] > 0.5
        fig_wx = px.scatter(
            weather_df,
            x="tmax_c",
            y="importe_tienda_eur",
            color="region",
            color_discrete_map=REGION_COLORS,
            opacity=0.65,
            labels={
                "tmax_c": "Temperatura máxima (°C)",
                "importe_tienda_eur": "Ventas en tienda (€)",
                "region": "Región",
            },
            title="Relación Temperatura Máxima vs Ventas en Tienda",
        )
        fig_wx.update_layout(height=320, margin=dict(l=10, r=10, t=40, b=10))
        st.plotly_chart(fig_wx, width="stretch")

# =====================================================================
# TAB 2: LOGÍSTICA, CUELLOS DE BOTELLA Y WIP
# =====================================================================
with tab_log:
    if f_pedidos.empty:
        st.info("No hay pedidos online para los filtros seleccionados (recuerda que los pedidos online son de Agosto 2026).")
    else:
        valid_orders = f_pedidos[f_pedidos["status"] != "cancelled"]
        p50_tot = valid_orders["h_total"].median()
        p90_tot = valid_orders["h_total"].quantile(0.9)
        ret_rate = 100 * f_pedidos["devuelto"].mean()
        mismatch_cnt = int(f_pedidos["entrega_no_cuadra"].fillna(False).sum())

        k1, k2, k3, k4, k5 = st.columns(5)
        k1.metric("Pedidos Filtrados", fmt_int(len(f_pedidos)))
        k2.metric("Mediana Entrega (P50)", f"{p50_tot:.1f} h" if pd.notna(p50_tot) else "—")
        k3.metric("Percentil 90 (P90)", f"{p90_tot:.1f} h" if pd.notna(p90_tot) else "—")
        k4.metric("Tasa Devoluciones", f"{ret_rate:.1f}%")
        k5.metric("Descuadres OMS/Logística", fmt_int(mismatch_cnt))

        st.divider()

        col_l1, col_l2 = st.columns(2)

        with col_l1:
            st.subheader("Cuellos de Botella por Etapa y Región")
            stat_mode = st.radio("Métrica", ["Mediana (P50)", "Percentil 90 (P90)"], horizontal=True)
            q = 0.5 if stat_mode == "Mediana (P50)" else 0.9
            stage_cols = {
                "h_preparacion": "1. Preparación",
                "h_empaquetado": "2. Empaquetado",
                "h_espera_recogida": "3. Espera recogida",
                "h_transporte": "4. Transporte",
            }
            stage_rows = []
            for reg, grp in valid_orders.groupby("region"):
                for col_name, label in stage_cols.items():
                    stage_rows.append(
                        {
                            "Región": reg,
                            "Etapa": label,
                            "Horas": round(grp[col_name].quantile(q), 2)
                            if grp[col_name].notna().any()
                            else 0.0,
                        }
                    )
            stage_df = pd.DataFrame(stage_rows)
            fig_stage = px.bar(
                stage_df,
                x="Horas",
                y="Región",
                color="Etapa",
                orientation="h",
                color_discrete_sequence=COLOR_PALETTE,
                title=f"Desglose de Tiempos por Etapa ({stat_mode})",
            )
            fig_stage.update_layout(height=360, margin=dict(l=10, r=10, t=40, b=10))
            st.plotly_chart(fig_stage, width="stretch")

        with col_l2:
            st.subheader("Desempeño por Transportista y Canal")
            carrier_df = (
                valid_orders.groupby("carrier", as_index=False)
                .agg(
                    pedidos=("order_id", "count"),
                    pct_a_tiempo=("a_tiempo", lambda s: 100 * s.dropna().astype(bool).mean() if len(s.dropna()) else 0),
                    mediana_transporte_h=("h_transporte", "median"),
                )
                .sort_values("pedidos", ascending=False)
            )
            fig_carrier = px.bar(
                carrier_df,
                x="carrier",
                y="pct_a_tiempo",
                color="mediana_transporte_h",
                text=carrier_df["pct_a_tiempo"].map(lambda x: f"{x:.1f}%"),
                color_continuous_scale="Blues",
                labels={
                    "carrier": "Transportista",
                    "pct_a_tiempo": "% Entregas a tiempo",
                    "mediana_transporte_h": "P50 Transporte (h)",
                },
                title="Puntualidad (%) y Tiempo de Transporte por Carrier",
            )
            fig_carrier.update_traces(textposition="outside")
            fig_carrier.update_layout(height=360, margin=dict(l=10, r=10, t=40, b=10), yaxis_range=[0, 108])
            st.plotly_chart(fig_carrier, width="stretch")

        st.subheader(f"Evolución {sel_granularity} de Pedidos Online y Puntualidad")
        log_ts = f_pedidos.copy()
        log_ts["periodo"] = _bucket_date(log_ts["fecha"], sel_granularity)
        log_ts = (
            log_ts.groupby("periodo", as_index=False)
            .agg(
                pedidos=("order_id", "count"),
                pct_a_tiempo=(
                    "a_tiempo",
                    lambda s: 100 * s.dropna().astype(bool).mean() if len(s.dropna()) else None,
                ),
            )
            .sort_values("periodo")
        )
        fig_log_ts = go.Figure()
        fig_log_ts.add_bar(
            x=log_ts["periodo"],
            y=log_ts["pedidos"],
            name="Pedidos",
            marker_color="#2563EB",
            yaxis="y",
        )
        fig_log_ts.add_trace(
            go.Scatter(
                x=log_ts["periodo"],
                y=log_ts["pct_a_tiempo"],
                name="% A tiempo",
                mode="lines+markers",
                line=dict(color="#10B981", width=2.5),
                yaxis="y2",
            )
        )
        fig_log_ts.update_layout(
            height=300,
            margin=dict(l=10, r=10, t=20, b=10),
            yaxis=dict(title="Pedidos"),
            yaxis2=dict(title="% A tiempo", overlaying="y", side="right", range=[0, 105]),
            legend=dict(orientation="h", yanchor="bottom", y=1.02, xanchor="right", x=1),
        )
        st.plotly_chart(fig_log_ts, width="stretch")

        st.subheader("Trabajo en Curso Diario (WIP al cierre del día)")
        if not f_wip.empty:
            wip_agg = f_wip.groupby(["fecha", "etapa"], as_index=False)["pedidos_abiertos"].sum()
            etapa_labels = {
                "en_preparacion": "En preparación",
                "espera_recogida": "Espera recogida",
                "en_transporte": "En transporte",
            }
            wip_agg["Etapa"] = wip_agg["etapa"].map(etapa_labels).fillna(wip_agg["etapa"])
            fig_wip = px.area(
                wip_agg,
                x="fecha",
                y="pedidos_abiertos",
                color="Etapa",
                color_discrete_sequence=["#F59E0B", "#0EA5E9", "#2563EB"],
                labels={"fecha": "Fecha", "pedidos_abiertos": "Pedidos abiertos"},
            )
            fig_wip.update_layout(height=320, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_wip, width="stretch")

        with st.expander("🔍 Explorador de Pedidos (`gold.pedidos_360`)"):
            col_f1, col_f2, col_f3 = st.columns(3)
            only_late = col_f1.checkbox("Solo entregas fuera de plazo")
            only_ret = col_f2.checkbox("Solo devueltos")
            only_tkt = col_f3.checkbox("Solo con tickets asociados")

            table_df = f_pedidos.copy()
            if only_late:
                table_df = table_df[table_df["a_tiempo"] == False]  # noqa: E712
            if only_ret:
                table_df = table_df[table_df["devuelto"] == True]  # noqa: E712
            if only_tkt:
                table_df = table_df[table_df["n_tickets"] > 0]

            cols_show = [
                "order_id",
                "region",
                "channel",
                "status",
                "carrier",
                "created_ts",
                "h_total",
                "a_tiempo",
                "devuelto",
                "revenue_eur",
                "margen_eur",
                "n_tickets",
            ]
            st.dataframe(table_df[cols_show].head(200), width="stretch", hide_index=True)
            st.download_button(
                "Descargar pedidos filtrados (CSV)",
                data=table_df[cols_show].to_csv(index=False).encode("utf-8"),
                file_name="pedidos_360_filtrados.csv",
                mime="text/csv",
            )

# =====================================================================
# TAB 3: INVENTARIO Y RIESGO DE ROTURA
# =====================================================================
with tab_inv:
    riesgo_df = data["riesgo_rotura"]
    resumen_riesgo_df = data["resumen_riesgo_rotura"]

    if riesgo_df.empty:
        st.info("No se encontraron los ficheros Gold de inventario (`lake/gold/riesgo_rotura.parquet`).")
    else:
        f_riesgo = riesgo_df[riesgo_df["region"].isin(sel_regions)].copy()
        cats = sorted(f_riesgo["category"].dropna().unique())
        sel_cats = st.multiselect("Categoría de producto", options=cats, default=cats, key="inv_cats")
        f_riesgo = f_riesgo[f_riesgo["category"].isin(sel_cats)]

        n_pairs = len(f_riesgo)
        n_risk = int(f_riesgo["at_risk"].sum()) if n_pairs else 0
        risk_pct = (100 * n_risk / n_pairs) if n_pairs else 0.0
        med_cover = f_riesgo["days_of_cover"].median() if n_pairs else 0.0
        margin_risk = f_riesgo.loc[f_riesgo["at_risk"], "margin_28d"].sum() if n_pairs else 0.0

        i1, i2, i3, i4 = st.columns(4)
        i1.metric("Pares SKU-Tienda", fmt_int(n_pairs))
        i2.metric("Pares en Riesgo", fmt_int(n_risk), f"{risk_pct:.1f}% tasa de riesgo")
        i3.metric("Mediana Cobertura", f"{med_cover:.1f} días")
        i4.metric("Margen 28d en Riesgo", fmt_eur(margin_risk))

        st.divider()

        col_i1, col_i2 = st.columns(2)
        with col_i1:
            st.subheader("Tasa de Riesgo (%) por Región y Categoría")
            if not resumen_riesgo_df.empty:
                f_res_r = resumen_riesgo_df[
                    (resumen_riesgo_df["region"].isin(sel_regions))
                    & (resumen_riesgo_df["category"].isin(sel_cats))
                ]
                piv = f_res_r.pivot(index="category", columns="region", values="risk_rate_pct").fillna(0)
                fig_hm = px.imshow(
                    piv,
                    text_auto=".1f",
                    color_continuous_scale="YlOrRd",
                    labels=dict(x="Región", y="Categoría", color="Riesgo (%)"),
                )
                fig_hm.update_layout(height=360, margin=dict(l=10, r=10, t=20, b=10))
                st.plotly_chart(fig_hm, width="stretch")

        with col_i2:
            st.subheader("Cobertura vs Margen 28d (Priorización)")
            f_riesgo["Estado"] = f_riesgo["at_risk"].map({True: "En riesgo", False: "Cobertura OK"})
            fig_sc = px.scatter(
                f_riesgo,
                x="days_of_cover",
                y="margin_28d",
                color="Estado",
                size="units_28d",
                hover_data=["store_id", "region", "product_id", "category", "lead_time_days"],
                color_discrete_map={"En riesgo": "#EF4444", "Cobertura OK": "#10B981"},
                labels={
                    "days_of_cover": "Días de cobertura",
                    "margin_28d": "Margen últimos 28 días (€)",
                },
            )
            fig_sc.update_layout(height=360, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_sc, width="stretch")

        st.subheader("Top SKU-Tienda Prioritarios para Reposición")
        top_risk = (
            f_riesgo[f_riesgo["at_risk"]]
            .sort_values("priority_score", ascending=False)
            .head(25)
        )
        if top_risk.empty:
            st.success("No hay pares SKU-tienda en riesgo de rotura para los filtros actuales.")
        else:
            show_inv = [
                "store_id",
                "region",
                "product_id",
                "category",
                "available_units",
                "lead_time_days",
                "days_of_cover",
                "risk_gap_days",
                "margin_28d",
                "priority_score",
            ]
            st.dataframe(top_risk[show_inv], width="stretch", hide_index=True)

# =====================================================================
# TAB 4: CLIENTES Y COHORTES
# =====================================================================
with tab_coh:
    cohortes_df = data["cohortes"]
    sens_df = data["sensibilidad_cohortes"]
    clientes_df = data["clientes"]

    if cohortes_df.empty:
        st.info("No se encontraron los ficheros Gold de cohortes (`lake/gold/cohortes.parquet`).")
    else:
        escenarios = sorted(cohortes_df["escenario"].dropna().unique())
        sel_esc = st.radio(
            "Escenario de análisis de cohortes",
            options=escenarios,
            horizontal=True,
        )
        f_coh = cohortes_df[cohortes_df["escenario"] == sel_esc].copy()
        f_coh["Cohorte"] = f_coh["cohort_month"].dt.strftime("%Y-%m")

        col_c1, col_c2 = st.columns([1.4, 1])
        with col_c1:
            st.subheader("Mapa de Calor de Retención (%)")
            piv_coh = f_coh.pivot(index="Cohorte", columns="month_index", values="retention_pct")
            fig_coh = px.imshow(
                piv_coh,
                text_auto=".1f",
                color_continuous_scale="Blues",
                labels=dict(x="Mes desde alta (month_index)", y="Mes de cohorte", color="Retención (%)"),
            )
            fig_coh.update_layout(height=380, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_coh, width="stretch")

        with col_c2:
            st.subheader("Curvas de Retención por Cohorte")
            fig_line_coh = px.line(
                f_coh,
                x="month_index",
                y="retention_pct",
                color="Cohorte",
                markers=True,
                labels={"month_index": "Meses desde el alta", "retention_pct": "Retención (%)"},
            )
            fig_line_coh.update_layout(height=380, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_line_coh, width="stretch")

        c_b1, c_b2 = st.columns(2)
        with c_b1:
            if not sens_df.empty:
                st.subheader("Sensibilidad de Cohortes (Original vs Filtrado)")
                st.dataframe(sens_df, width="stretch", hide_index=True)

        with c_b2:
            if not clientes_df.empty:
                f_clientes = _filter_by_time(clientes_df, "signup_date", ts_start, ts_end, sel_months)
                st.subheader("Captación de Clientes (`silver.clientes`)")
                if f_clientes.empty:
                    st.info("No hay altas de clientes en el rango temporal seleccionado.")
                else:
                    ch_cnt = (
                        f_clientes.groupby("acquisition_channel", as_index=False)["customer_id"]
                        .count()
                        .rename(columns={"customer_id": "Clientes", "acquisition_channel": "Canal"})
                        .sort_values("Clientes", ascending=False)
                    )
                    fig_acq = px.bar(
                        ch_cnt,
                        x="Canal",
                        y="Clientes",
                        color="Canal",
                        color_discrete_sequence=COLOR_PALETTE,
                    )
                    fig_acq.update_layout(height=260, showlegend=False, margin=dict(l=10, r=10, t=20, b=10))
                    st.plotly_chart(fig_acq, width="stretch")

                    f_clientes["periodo"] = _bucket_date(f_clientes["signup_date"], sel_granularity)
                    altas_ts = (
                        f_clientes.groupby("periodo", as_index=False)["customer_id"]
                        .count()
                        .rename(columns={"customer_id": "Altas"})
                        .sort_values("periodo")
                    )
                    fig_altas = px.area(
                        altas_ts,
                        x="periodo",
                        y="Altas",
                        color_discrete_sequence=["#2563EB"],
                        labels={"periodo": "Fecha de alta", "Altas": "Nuevos clientes"},
                        title=f"Altas de Clientes ({sel_granularity})",
                    )
                    fig_altas.update_layout(height=240, margin=dict(l=10, r=10, t=35, b=10))
                    st.plotly_chart(fig_altas, width="stretch")

# =====================================================================
# TAB 5: SOPORTE Y CLASIFICACIÓN DE TICKETS
# =====================================================================
with tab_tkt:
    tkt_df = data["tickets_clasificados"]
    res_tkt_df = data["resumen_tickets"]
    met_tkt_df = data["metricas_clasificacion"]

    if tkt_df.empty:
        st.info("No se encontraron los ficheros Gold de tickets (`lake/gold/tickets_clasificados.parquet`).")
    else:
        f_tkt = _filter_by_time(tkt_df, "fecha", ts_start, ts_end, sel_months)
        t_channels = sorted(f_tkt["channel"].dropna().unique())
        sel_t_ch = st.multiselect("Canal de soporte", options=t_channels, default=t_channels, key="tkt_ch")
        f_tkt = f_tkt[f_tkt["channel"].isin(sel_t_ch)]

        t1, t2, t3, t4 = st.columns(4)
        t1.metric("Tickets Analizados", fmt_int(len(f_tkt)))
        rev_pct = (100 * f_tkt["requires_human_review"].mean()) if len(f_tkt) else 0.0
        t2.metric("Requieren Revisión Humana", f"{rev_pct:.1f}%")
        t3.metric("Urgencia Media", f"{f_tkt['urgency_score'].mean():.2f}" if len(f_tkt) else "—")
        t4.metric("Confianza Media Modelo", f"{f_tkt['model_confidence'].mean():.2f}" if len(f_tkt) else "—")

        st.divider()

        col_t1, col_t2 = st.columns(2)
        with col_t1:
            st.subheader("Volumen y Urgencia por Tema")
            topic_agg = (
                f_tkt.groupby("assigned_topic", as_index=False)
                .agg(tickets=("ticket_id", "count"), urgencia_media=("urgency_score", "mean"))
                .sort_values("tickets", ascending=True)
            )
            fig_topic = px.bar(
                topic_agg,
                x="tickets",
                y="assigned_topic",
                color="urgencia_media",
                orientation="h",
                color_continuous_scale="OrRd",
                labels={"assigned_topic": "Tema", "tickets": "Tickets", "urgencia_media": "Urgencia media"},
            )
            fig_topic.update_layout(height=340, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_topic, width="stretch")

        with col_t2:
            st.subheader("Acciones de Enrutamiento por Canal")
            route_agg = (
                f_tkt.groupby(["routing_action", "channel"], as_index=False)["ticket_id"]
                .count()
                .rename(columns={"ticket_id": "Tickets"})
            )
            fig_route = px.bar(
                route_agg,
                x="routing_action",
                y="Tickets",
                color="channel",
                color_discrete_sequence=COLOR_PALETTE,
                labels={"routing_action": "Acción de enrutamiento", "channel": "Canal"},
            )
            fig_route.update_layout(height=340, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_route, width="stretch")

        if not f_tkt.empty:
            st.subheader(f"Evolución {sel_granularity} de Tickets por Tema")
            tkt_ts = f_tkt.copy()
            tkt_ts["periodo"] = _bucket_date(tkt_ts["fecha"], sel_granularity)
            tkt_ts = (
                tkt_ts.groupby(["periodo", "assigned_topic"], as_index=False)["ticket_id"]
                .count()
                .rename(columns={"ticket_id": "Tickets"})
            )
            fig_tkt_ts = px.area(
                tkt_ts,
                x="periodo",
                y="Tickets",
                color="assigned_topic",
                color_discrete_sequence=COLOR_PALETTE,
                labels={"periodo": "Fecha", "assigned_topic": "Tema"},
            )
            fig_tkt_ts.update_layout(height=300, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_tkt_ts, width="stretch")

        col_m1, col_m2 = st.columns([1, 1.3])
        with col_m1:
            if not met_tkt_df.empty:
                st.subheader("Evaluación de Modelos NLP")
                st.caption("Fuente: `lake/gold/metricas_clasificacion.parquet` (notebook `09_clasificacion_tickets.ipynb`).")
                st.dataframe(met_tkt_df, width="stretch", hide_index=True)
        with col_m2:
            st.subheader("Cola de Tickets Prioritarios")
            prio_df = f_tkt.sort_values(["queue_priority", "urgency_score"], ascending=[True, False]).head(50)
            st.dataframe(
                prio_df[
                    [
                        "ticket_id",
                        "created_ts",
                        "channel",
                        "assigned_topic",
                        "urgency_score",
                        "routing_action",
                        "model_confidence",
                    ]
                ],
                width="stretch",
                hide_index=True,
            )

# =====================================================================
# TAB 6: CALIDAD DE DATOS Y GOBERNANZA
# =====================================================================
with tab_qual:
    st.subheader("Impacto de la Limpieza: KPIs Ingenuos (Bronze) vs Validados (Silver/Gold)")
    if not kpi_comp.empty:
        st.dataframe(kpi_comp, width="stretch", hide_index=True)
        fig_kpi = px.bar(
            kpi_comp,
            x="kpi",
            y="desviacion_pct",
            color="desviacion_pct",
            color_continuous_scale="RdBu_r",
            text=kpi_comp["desviacion_pct"].map(lambda x: f"{x:+.1f}%"),
            labels={"kpi": "Indicador", "desviacion_pct": "Desviación Ingenuo vs Validado (%)"},
        )
        fig_kpi.update_traces(textposition="outside")
        fig_kpi.update_layout(height=340, margin=dict(l=10, r=10, t=20, b=10))
        st.plotly_chart(fig_kpi, width="stretch")

    col_q1, col_q2 = st.columns(2)
    with col_q1:
        st.subheader("Tests Críticos del Pipeline (`resultados_tests`)")
        tests_df = data["resultados_tests"]
        if not tests_df.empty:
            tests_show = tests_df.copy()
            tests_show["estado"] = tests_show["fallos"].map(lambda x: "✅ PASS" if x == 0 else "❌ FAIL")
            st.dataframe(tests_show, width="stretch", hide_index=True)

    with col_q2:
        st.subheader("Filas en Cuarentena por Conjunto (`silver.cuarentena`)")
        cuar_df = data["cuarentena"]
        if not cuar_df.empty:
            cuar_agg = (
                cuar_df.groupby("conjunto", as_index=False)["fila"]
                .count()
                .rename(columns={"fila": "Filas en cuarentena"})
                .sort_values("Filas en cuarentena", ascending=False)
            )
            fig_cuar = px.bar(
                cuar_agg,
                x="conjunto",
                y="Filas en cuarentena",
                color="conjunto",
                color_discrete_sequence=COLOR_PALETTE,
            )
            fig_cuar.update_layout(height=320, showlegend=False, margin=dict(l=10, r=10, t=20, b=10))
            st.plotly_chart(fig_cuar, width="stretch")
