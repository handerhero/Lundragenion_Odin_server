#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Визуализация вековой истории планеты и анализ причин упадка/доминирования
Запуск: python3 plot_history.py [planet_sim.csv] [planet_states.csv]
"""

import sys
import os
import pandas as pd
import numpy as np
import matplotlib.pyplot as plt


def add_headroom(ax, frac=0.22):
    ax.margins(y=frac)


def plot_global_dashboard(df: pd.DataFrame, roll_window: int):
    days = df["day"].values
    years = days / 360.0
    total_days = len(days)
    total_years = total_days / 360.0

    fig, axes = plt.subplots(3, 3, figsize=(19, 12.5), dpi=140)

    # 1. Инфляция и ВВП
    ax = axes[0, 0]
    ax2 = ax.twinx()
    l1 = ax.plot(years, df["global_GDP"].rolling(roll_window, min_periods=1).mean(),
                 color="#1b5e20", lw=2.2, label="Реальный ВВП (тренд)")
    l2 = ax2.plot(years, df["global_CPI"].rolling(roll_window, min_periods=1).mean(),
                  color="#0d4b75", lw=2.0, ls="--", label="CPI планеты (правая ось)")
    add_headroom(ax, 0.24)
    add_headroom(ax2, 0.24)
    ax.set_title("1. Реальный ВВП и Инфляция (CPI)", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("ВВП", color="#1b5e20")
    ax2.set_ylabel("CPI (база=100)", color="#0d4b75")
    lines = l1 + l2
    ax.legend(lines, [l.get_label() for l in lines], loc="upper right", fontsize=8, framealpha=0.88)

    # 2. Мальтузианское давление: Население vs Реальный доход (w_real)
    ax = axes[0, 1]
    if "global_pop" in df.columns and "mean_w_real" in df.columns:
        ax2 = ax.twinx()
        l1 = ax.plot(years, df["global_pop"], color="#2e7d32", lw=2.0, label="Население мира (тыс.)")
        l2 = ax2.plot(years, df["mean_w_real"].rolling(roll_window, min_periods=1).mean(),
                      color="#c62828", lw=2.0, label="Реальный доход w_real")
        ax2.axhline(1.0, color="#c62828", ls=":", alpha=0.7, lw=1.2)
        add_headroom(ax, 0.24)
        add_headroom(ax2, 0.24)
        ax.set_title("2. Мальтузианский пресс (Население vs Доход)", fontweight="bold")
        ax.set_xlabel("Игровые годы")
        ax.set_ylabel("Население (k)", color="#2e7d32")
        ax2.set_ylabel("w_real (<1.0 = дефицит)", color="#c62828")
        lines = l1 + l2
        ax.legend(lines, [l.get_label() for l in lines], loc="upper right", fontsize=8, framealpha=0.88)
    else:
        ax.text(0.5, 0.5, "Нет колонок global_pop/mean_w_real", ha="center", va="center")

    # 3. Клиодинамика упадка: Перепроизводство элит и Индекс стресса (PSI)
    ax = axes[0, 2]
    if "mean_PSI" in df.columns and "mean_elite_over" in df.columns:
        ax2 = ax.twinx()
        l1 = ax.plot(years, df["mean_PSI"].rolling(roll_window, min_periods=1).mean(),
                     color="#880e4f", lw=2.2, label="Средний PSI")
        l2 = ax.plot(years, df["max_PSI"].rolling(roll_window, min_periods=1).mean(),
                     color="#e91e63", lw=1.2, alpha=0.65, label="Макс. PSI (очаги кризиса)")
        l3 = ax2.plot(years, df["mean_elite_over"].rolling(roll_window, min_periods=1).mean(),
                      color="#ef6c00", lw=1.8, ls="--", label="Перепроизв. элит (прав.)")
        ax2.axhline(1.0, color="#ef6c00", ls=":", alpha=0.6)
        add_headroom(ax, 0.26)
        add_headroom(ax2, 0.26)
        ax.set_title("3. Драйверы коллапса: Элиты и PSI", fontweight="bold")
        ax.set_xlabel("Игровые годы")
        ax.set_ylabel("PSI", color="#880e4f")
        ax2.set_ylabel("Elite Overprod", color="#ef6c00")
        lines = l1 + l2 + l3
        ax.legend(lines, [l.get_label() for l in lines], loc="upper left", fontsize=8, framealpha=0.88)
    else:
        ax.text(0.5, 0.5, "Нет колонок PSI/elite_over", ha="center", va="center")

    # 4. Социальная стабильность: Легитимность, Беспорядки, Преступность
    ax = axes[1, 0]
    if "mean_legit" in df.columns and "mean_unrest" in df.columns:
        ax.plot(years, df["mean_legit"].rolling(roll_window, min_periods=1).mean(),
                color="#1565c0", lw=2.0, label="Легитимность (%)")
        ax.plot(years, df["mean_unrest"].rolling(roll_window, min_periods=1).mean(),
                color="#d84315", lw=2.0, label="Беспорядки (%)")
    ax.plot(years, df["global_crime"].rolling(roll_window, min_periods=1).mean(),
            color="#212121", lw=1.6, ls="--", label="Преступность (%)")
    add_headroom(ax, 0.18)
    ax.set_title("4. Социальная стабильность и порядок", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("%")
    ax.legend(loc="upper right", fontsize=8, framealpha=0.88)

# 5. Геополитика: Активные войны, Оборонительные союзы и Живые державы
    ax = axes[1, 1]
    ax2 = ax.twinx()
    l1 = ax.plot(years, df["wars_active"].rolling(max(7, roll_window // 4), min_periods=1).mean(),
                 color="#b71c1c", lw=1.8, label="Активные войны")
    lines = l1
    if "alliances_active" in df.columns:
        l_al = ax.plot(years, df["alliances_active"], color="#00897b", lw=1.8, ls="--", label="Оборонительные союзы")
        lines = lines + l_al
    l2 = ax2.plot(years, df["alive_states"], color="#0d47a1", lw=2.0, label="Живых держав (прав.)")
    lines = lines + l2
    add_headroom(ax, 0.28)
    add_headroom(ax2, 0.28)
    ax.set_title("5. Геополитика: Войны, Союзы и Державы", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("Войн / Союзов", color="#b71c1c")
    ax2.set_ylabel("Держав", color="#0d47a1")
    ax.legend(lines, [l.get_label() for l in lines], loc="upper left", fontsize=7.5, framealpha=0.88)
    # 6. Концентрация доминирования (Циклы гегемонии)
    ax = axes[1, 2]
    if "hegemon_power_pct" in df.columns:
        ax.plot(years, df["top3_power_pct"].rolling(roll_window, min_periods=1).mean(),
                color="#4a148c", lw=2.0, label="Топ-3 державы (% силы)")
        ax.plot(years, df["hegemon_power_pct"].rolling(roll_window, min_periods=1).mean(),
                color="#ab47bc", lw=2.0, label="Гегемон #1 (% силы)")
        ax.plot(years, df["hegemon_provs_pct"].rolling(roll_window, min_periods=1).mean(),
                color="#00897b", lw=1.8, ls="--", label="Лидер по территории (% пров.)")
        add_headroom(ax, 0.22)
        ax.set_title("6. Концентрация власти и циклы гегемонии", fontweight="bold")
        ax.set_xlabel("Игровые годы")
        ax.set_ylabel("Доля мира (%)")
        ax.legend(loc="upper left", fontsize=8, framealpha=0.88)
    else:
        ax.text(0.5, 0.5, "Нет колонок гегемонии", ha="center", va="center")

    # 7. Естественный отбор институтов (Доля провинций по строям)
    ax = axes[2, 0]
    if "provs_monarchy" in df.columns:
        ax.stackplot(
            years,
            df["provs_monarchy"],
            df["provs_republic"],
            df["provs_junta"],
            df["provs_theocracy"],
            df["provs_magocracy"],
            labels=["Монархии/Олигарх.", "Торг. республики", "Воен. хунты", "Теократии", "Магократии"],
            colors=["#5c6bc0", "#26a69a", "#ef5350", "#ffca28", "#ab47bc"],
            alpha=0.88,
        )
        ax.set_ylim(0, 124)
        ax.set_yticks([0, 20, 40, 60, 80, 100])
        ax.set_title("7. Институциональное доминирование (% провинций)", fontweight="bold")
        ax.set_xlabel("Игровые годы")
        ax.set_ylabel("% территории суши")
        ax.legend(loc="upper center", fontsize=7.5, ncol=3, framealpha=0.92)
    else:
        ax.text(0.5, 0.5, "Нет колонок строя", ha="center", va="center")

    # 8. Торговля и технологическая эпоха
    ax = axes[2, 1]
    ax2 = ax.twinx()
    l1 = ax.plot(years, df["global_trade"].rolling(roll_window, min_periods=1).mean(),
                 color="#00838f", lw=2.0, label="Товарооборот (тренд)")
    lines = l1
    if "mean_tech" in df.columns:
        l2 = ax2.plot(years, df["mean_tech"], color="#6d4c41", lw=2.0, ls="--", label="Средн. тех. эра (прав.)")
        lines = l1 + l2
    add_headroom(ax, 0.24)
    add_headroom(ax2, 0.24)
    ax.set_title("8. Мировая торговля и технологический рост", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("Товаров / день", color="#00838f")
    ax2.set_ylabel("Tech Era", color="#6d4c41")
    ax.legend(lines, [l.get_label() for l in lines], loc="upper left", fontsize=8, framealpha=0.88)

    # 9. Контроль инварианта денег
    ax = axes[2, 2]
    ax.semilogy(years, df["cons_err"] + 1e-15, color="#455a64", lw=1.2, label="|ΔM| ошибка баланса")
    ymin, ymax = ax.get_ylim()
    ax.set_ylim(ymin, max(ymax * 100.0, 1e-6))
    ax.set_title("9. Закон сохранения денежной массы", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("Погрешность")
    ax.legend(loc="upper right", fontsize=8, framealpha=0.88)

    plt.suptitle(
        f"Хроники Планеты: {total_years:.1f} лет ({total_days:,} дней) — Макро-история и причины кризисов",
        fontsize=14, fontweight="bold", y=0.995
    )
    plt.tight_layout()
    out_png = "simulation_century_dashboard.png"
    plt.savefig(out_png, dpi=150)
    print(f"[+] Сохранено: {out_png}")


def plot_states_analysis(sdf: pd.DataFrame, global_df: pd.DataFrame):
    sdf = sdf.copy()
    sdf["year"] = sdf["day"] / 360.0
    max_day = sdf["day"].max()

    tot_pow = sdf.groupby("day")["power"].transform("sum").clip(lower=1e-6)
    tot_prv = sdf.groupby("day")["provs"].transform("sum").clip(lower=1)
    sdf["power_share"] = sdf["power"] / tot_pow * 100.0
    sdf["provs_share"] = sdf["provs"] / tot_prv * 100.0

    sdf["uid"] = sdf["state_id"].astype(str) + "_" + sdf["code"]
    stats = sdf.groupby("uid").agg(
        code=("code", "first"),
        name=("name", "first"),
        gov_last=("gov_type", "last"),
        first_day=("day", "min"),
        last_day=("day", "max"),
        peak_power_share=("power_share", "max"),
        peak_provs=("provs", "max"),
        mean_psi=("psi", "mean"),
        mean_w=("w_real", "mean"),
        mean_eo=("elite_over", "mean"),
    ).reset_index()

    fallen = stats[stats["last_day"] < max_day - 30]
    survivors = stats[stats["last_day"] >= max_day - 30]

    fig, axes = plt.subplots(2, 2, figsize=(18, 11.5), dpi=140)

    # 1. Траектории Топ-8 держав по пиковой доле мировой силы
    ax = axes[0, 0]
    top_uids = stats.sort_values("peak_power_share", ascending=False).head(8)["uid"].tolist()
    cmap = plt.get_cmap("tab10")
    for idx, uid in enumerate(top_uids):
        sub = sdf[sdf["uid"] == uid].sort_values("day")
        lbl = f"{sub['code'].iloc[0]} ({sub['name'].iloc[0][:18]})"
        ax.plot(sub["year"], sub["power_share"], lw=2.0, color=cmap(idx % 10), label=lbl)
    add_headroom(ax, 0.25)
    ax.set_title("1. Траектории Топ-8 держав (Доля мировой военной мощи, %)", fontweight="bold")
    ax.set_xlabel("Игровые годы")
    ax.set_ylabel("Доля мировой мощи (%)")
    ax.legend(loc="upper left", fontsize=7.5, ncol=2, framealpha=0.88)

    # 2. Анатомия краха: средние метрики за 30 лет до гибели державы
    ax = axes[0, 1]
    if len(fallen) > 0:
        f_df = sdf.merge(fallen[["uid", "last_day"]], on="uid")
        f_df["years_to_fall"] = (f_df["day"] - f_df["last_day"]) / 360.0
        pre = f_df[(f_df["years_to_fall"] >= -30.0) & (f_df["years_to_fall"] <= 0.0)].copy()
        pre["bin_y"] = np.round(pre["years_to_fall"] * 2.0) / 2.0
        grp = pre.groupby("bin_y").agg(
            psi=("psi", "mean"),
            w_real=("w_real", "mean"),
            legit=("legit", "mean"),
            unrest=("unrest", "mean"),
            provs=("provs", "mean"),
        ).reset_index()

        ax2 = ax.twinx()
        l1 = ax.plot(grp["bin_y"], grp["psi"], color="#880e4f", lw=2.2, label="PSI (стресс)")
        l2 = ax.plot(grp["bin_y"], grp["w_real"], color="#2e7d32", lw=2.0, label="w_real (доходы)")
        l3 = ax2.plot(grp["bin_y"], grp["legit"], color="#1565c0", lw=2.0, ls="--", label="Легитимность % (прав.)")
        l4 = ax2.plot(grp["bin_y"], grp["unrest"], color="#ef6c00", lw=1.8, ls=":", label="Беспорядки % (прав.)")
        ax.axvline(0.0, color="black", lw=1.2, ls="--")
        add_headroom(ax, 0.24)
        add_headroom(ax2, 0.24)
        ax.set_title(f"2. Анатомия краха: среднее по {len(fallen)} павшим державам до гибели", fontweight="bold")
        ax.set_xlabel("Лет до гибели (0 = падение)")
        ax.set_ylabel("PSI / w_real")
        ax2.set_ylabel("%")
        lines = l1 + l2 + l3 + l4
        ax.legend(lines, [l.get_label() for l in lines], loc="upper left", fontsize=8, framealpha=0.88)
    else:
        ax.text(0.5, 0.5, "За период симуляции ни одна держава не погибла", ha="center", va="center")
        ax.set_title("2. Анатомия краха (павших держав нет)", fontweight="bold")

    # 3. Сравнение факторов: Выжившие лидеры vs Павшие державы
    ax = axes[1, 0]
    if len(fallen) > 0 and len(survivors) > 0:
        surv_df = sdf[sdf["uid"].isin(survivors["uid"])]
        fall_df = sdf[sdf["uid"].isin(fallen["uid"])]
        top_surv_uids = survivors.sort_values("peak_power_share", ascending=False).head(5)["uid"]
        heg_df = sdf[sdf["uid"].isin(top_surv_uids)]

        metrics = ["w_real", "elite_over", "psi", "tech_era"]
        labels = ["w_real\n(доходы)", "elite_over\n(элиты)", "PSI\n(стресс)", "tech_era\n(тех.)"]
        x = np.arange(len(metrics))
        w = 0.25

        v_heg = [heg_df[m].mean() for m in metrics]
        v_sur = [surv_df[m].mean() for m in metrics]
        v_fal = [fall_df[m].mean() for m in metrics]

        ax.bar(x - w, v_heg, width=w, color="#2e7d32", label="Топ-5 гегемонов")
        ax.bar(x,     v_sur, width=w, color="#1976d2", label="Все выжившие")
        ax.bar(x + w, v_fal, width=w, color="#c62828", label="Павшие державы")
        ax.set_xticks(x)
        ax.set_xticklabels(labels)
        add_headroom(ax, 0.18)
        ax.set_title("3. Почему одни доминируют, а другие падают (среднее по истории)", fontweight="bold")
        ax.set_ylabel("Значение показателя")
        ax.legend(loc="upper left", fontsize=8, framealpha=0.88)
    else:
        ax.text(0.5, 0.5, "Недостаточно павших/выживших для сравнения", ha="center", va="center")

    # 4. Карта силы на финальном срезе: Технологии vs Мощь (размер = провинции)
    ax = axes[1, 1]
    last_snap = sdf[sdf["day"] == max_day]
    if len(last_snap) == 0:
        last_snap = sdf[sdf["day"] == sdf["day"].max()]
    gov_colors = {
        "Absolute_Monarchy": "#3949ab",
        "Feudal_Monarchy": "#5c6bc0",
        "Noble_Oligarchy": "#7986cb",
        "Merchant_Republic": "#00897b",
        "Theocracy": "#f9a825",
        "Magocracy": "#8e24aa",
        "Military_Junta": "#d32f2f",
    }
    for gov, gdf in last_snap.groupby("gov_type"):
        ax.scatter(
            gdf["tech_era"], gdf["power"],
            s=np.clip(gdf["provs"] * 8.0, 35, 900),
            color=gov_colors.get(gov, "#607d8b"),
            alpha=0.80, edgecolors="black", linewidths=0.7, label=gov
        )
    for _, row in last_snap.sort_values("power", ascending=False).head(8).iterrows():
        ax.annotate(row["code"], (row["tech_era"], row["power"]), xytext=(5, 4),
                    textcoords="offset points", fontsize=8, fontweight="bold")
    ax.margins(x=0.10, y=0.20)
    ax.set_title("4. Финальная иерархия держав: Технологии vs Мощь (размер = пров.)", fontweight="bold")
    ax.set_xlabel("Технологическая эра (tech_era)")
    ax.set_ylabel("Военно-политическая мощь (power_score)")
    ax.legend(loc="upper left", fontsize=7.5, framealpha=0.88)

    plt.suptitle("Анализ причин доминирования и упадка отдельных держав", fontsize=14, fontweight="bold", y=0.995)
    plt.tight_layout()
    out_png = "dominance_and_decline_analysis.png"
    plt.savefig(out_png, dpi=150)
    print(f"[+] Сохранено: {out_png}")

    # Сводка по гегемонам в консоль
    print("\n--- СВОДКА ДОМИНИРОВАНИЯ И УПАДКА ---")
    if "hegemon_code" in global_df.columns:
        dom_years = global_df["hegemon_code"].value_counts() / 360.0
        print("  Лидеры по времени удержания #1 места в мире (лет):")
        for code, yrs in dom_years.head(6).items():
            print(f"    * {code:<4s}: {yrs:5.1f} лет")
    print(f"  Всего зафиксировано держав в истории: {len(stats)} | Погибло: {len(fallen)} | Выжило: {len(survivors)}")
    if len(fallen) > 0:
        print(f"  Средний PSI у павших vs выживших:    {fallen['mean_psi'].mean():.3f} vs {survivors['mean_psi'].mean():.3f}")
        print(f"  Средний w_real у павших vs выживших: {fallen['mean_w'].mean():.3f} vs {survivors['mean_w'].mean():.3f}")


def main():
    csv_file = sys.argv[1] if len(sys.argv) > 1 else "planet_sim.csv"
    states_csv = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(csv_file) or ".", "planet_states.csv")

    if not os.path.exists(csv_file):
        print(f"[!] Файл '{csv_file}' не найден!")
        return

    print(f"[*] Загрузка {csv_file}...")
    df = pd.read_csv(csv_file)
    total_days = len(df)
    roll_window = min(360, max(7, total_days // 50))

    plt.style.use("seaborn-v0_8-darkgrid" if "seaborn-v0_8-darkgrid" in plt.style.available else "default")
    plot_global_dashboard(df, roll_window)

    if os.path.exists(states_csv):
        print(f"[*] Загрузка {states_csv}...")
        sdf = pd.read_csv(states_csv)
        if len(sdf) > 0:
            plot_states_analysis(sdf, df)
    else:
        print(f"[!] {states_csv} не найден — второй график по отдельным державам пропущен.")

    print("\n" + "=" * 60)
    print(f"ВЕКОВОЙ ИТОГ СИМУЛЯЦИИ (~{total_days / 360.0:.1f} лет):")
    print(f"  * Пиковый / Финальный CPI:     {df['global_CPI'].max():.1f} / {df['global_CPI'].iloc[-1]:.1f}")
    print(f"  * Средний реальный ВВП:        {df['global_GDP'].mean():.1f}")
    print(f"  * Суммарно день-войн:          {int(df['wars_active'].sum()):,}")
    print(f"  * Макс. ошибка баланса монет:  {df['cons_err'].max():.2e}")
    print("=" * 60)

    try:
        plt.show()
    except Exception:
        pass


if __name__ == "__main__":
    main()
