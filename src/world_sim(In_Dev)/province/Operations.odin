package province

import "core:math"
import "../curves"

@(private)
sdiv :: #force_inline proc(a, b, fallback: f64) -> f64 {
    if abs(b) < ECON_EPS do return fallback
    r := a / b
    if math.is_nan(r) || math.is_inf(r) do return fallback
    return r
}

fixed_add_stochastic :: #force_inline proc(val: ^u16, delta_float: f32, rng: ^u64, lo := u16(10), hi := FIXED_MAX) {
    scaled := delta_float * f32(FIXED_ONE)
    base   := math.trunc(scaled)
    frac   := scaled - base
    step   := i32(base)
    if frac > 0.0 && rng_f32(rng) < frac do step += 1
    else if frac < 0.0 && rng_f32(rng) < -frac do step -= 1
    nxt := clamp(i32(val^) + step, i32(lo), i32(hi))
    val^ = u16(nxt)
}

province_calc_awareness_vector :: proc(p: ^Province_State) {
    roads := f32(p.infra[Infra_Kind.Roads]) / f32(FIXED_ONE)
    ports := f32(p.infra[Infra_Kind.Ports]) / f32(FIXED_ONE)
    tech  := f32(p.tech_progress)  / f32(FIXED_ONE)
    magic := f32(p.magic_progress) / f32(FIXED_ONE)
    dev   := f32(p.dev_level)      / f32(FIXED_ONE)
    lit   := f32(p.literacy)       / f32(FIXED_ONE)
    cens  := f32(p.censorship)     / f32(FIXED_ONE)

    spd := clamp(0.18 + 0.45 * roads + 0.25 * ports + 0.30 * tech + 0.40 * magic * magic, 0.10, 2.50)
    fid := clamp((0.35 + 0.40 * dev + 0.30 * lit) * (1.0 - 0.45 * cens), 0.10, 1.00)

    p.signal_speed    = u16(spd * f32(FIXED_ONE))
    p.signal_fidelity = u16(fid * f32(FIXED_ONE))
}

province_apply_news_impulse :: proc(p: ^Province_State, ev: ^News_Event, hop: ^News_Hop) {
    rel_f := f32(hop.reliability) / 255.0
    mag_f := f32(hop.perceived_mag) / 100.0
    is_own := (p.owner_state_id == ev.origin_stat)

    if hop.reliability > 75 {
        p.news_alert_ticks = max(p.news_alert_ticks, u8(16))
    }

    switch ev.kind {
    case .Regime_Coup, .Capital_Fallen:
        if is_own {
            p.unrest     = clamp(p.unrest + 0.08 * rel_f * abs(mag_f), 0.01, 0.98)
            p.separatism = clamp(p.separatism + 0.06 * rel_f, 0.0, 1.0)
        }
    case .Famine_Panic:
        panic := 0.04 * rel_f * max(f32(0.5), abs(mag_f)) * (1.2 if is_own else 0.4)
        p.unrest = clamp(p.unrest + panic, 0.01, 0.98)
        p.price[Good_Kind.Food] *= (1.0 + 0.08 * panic)
    case .War_Declared:
        if is_own do p.war_support = clamp(p.war_support + 0.12 * rel_f, 0.0, 1.0)
        else do p.unrest = clamp(p.unrest + 0.02 * rel_f, 0.01, 0.98)
    case .Tax_Hike:
        if is_own do p.unrest = clamp(p.unrest + 0.04 * rel_f * max(f32(0.0), mag_f), 0.01, 0.98)
    case .Magic_Breakthrough:
        fixed_add_stochastic(&p.magic_progress, 0.015 * rel_f, &p.rng_state)
        p.strata[Stratum_Kind.Clergy].radicalism = clamp(p.strata[Stratum_Kind.Clergy].radicalism + 0.03 * rel_f, 0.0, 1.0)
    case .Peace_Treaty:
        if is_own do p.unrest = max(0.01, p.unrest - 0.05 * rel_f)
    case .Earthquake_Quake:
        if is_own do p.unrest = clamp(p.unrest + 0.02 * rel_f, 0.01, 0.98)
    case .Plague_Outbreak:
        p.unrest = clamp(p.unrest + 0.03 * rel_f, 0.01, 0.98)
    }
}

// Двухслойная кривая добычи:
// < 5% от запаса — дешёвые поверхностные жилы; >= 5% — уход на сотни метров вглубь!
@(private)
calc_mining_depth_mult :: proc(p: ^Province_State, g: Good_Kind, tech_f, magic_f: f32) -> f32 {
    if g == .Food || g == .Timber || g == .Livestock do return 1.0

    cap := max(1.0, p.res_total_cap[g])
    dep_frac := clamp(p.res_extracted[g] / cap, 0.0, 0.99)

    pop_k := max(f32(1.0), p.population)
    tool_ratio   := clamp(f32(p.k_tools) / pop_k, 0.2, 2.0)
    timber_ratio := clamp(p.stock[Good_Kind.Timber] / (pop_k * 0.4 + 0.5), 0.1, 1.2)
    coal_ratio   := clamp(p.stock[Good_Kind.Fuel_Coal] / (pop_k * 0.3 + 0.5), 0.1, 1.2)
    powder_bonus := 1.0 + 0.20 * clamp(p.stock[Good_Kind.Sulfur_Powder] / (pop_k * 0.15 + 0.3), 0.0, 1.0)
    input_support := clamp(0.30 + 0.28 * tool_ratio + 0.22 * timber_ratio + 0.20 * coal_ratio, 0.20, 1.30) * powder_bonus

    return curves.mining_depth_mult(dep_frac, tech_f, magic_f, input_support, g == .Mana_Crystal)
}

province_step_local :: proc(
p: ^Province_State,
env: ^Env_Input,
dir: ^State_Directives,
ext_in: ^Prov_External_Input,
ext_out: ^Prov_External_Output,
) -> (gdp_local: f64, triggered_quake: bool, triggered_plague: bool) {
    r := &p.rng_state
    ext_out^ = {}

    if p.news_alert_ticks > 0 do p.news_alert_ticks -= 1

    tech_f  := f32(p.tech_progress)  / f32(FIXED_ONE)
    magic_f := f32(p.magic_progress) / f32(FIXED_ONE)
    dev_f   := f32(p.dev_level)      / f32(FIXED_ONE)

    // 0. Приём внешних вложений (олигархи + хлебная помощь центра) и воздействий армий
    if ext_in != nil {
        if ext_in.invest_inflow > 0.0 do p.m_circ += ext_in.invest_inflow
        if ext_in.relief_inflow > 0.0 do p.m_circ += ext_in.relief_inflow
        if ext_in.has_fort_update     do p.fort_integrity = clamp(ext_in.fort_integrity, 0.0, 1.0)
        if ext_in.dev_damage > 0.0    do p.devastation = min(1.0, p.devastation + ext_in.dev_damage)
        if ext_in.unrest_delta != 0.0 do p.unrest = clamp(p.unrest + ext_in.unrest_delta, 0.01, 0.98)

        // Грабёж армиями (строгая консервация денег!)
        if ext_in.loot_requested > 0.0 {
            take := min(p.m_circ * 0.25, ext_in.loot_requested)
            p.m_circ -= take
            ext_out.loot_granted = take
        }
        // Прямые инвестиции олигарха слегка апгрейдят дороги/амбары/академии
        if ext_in.invest_inflow > 0.5 {
            boost := f32(min(0.06, ext_in.invest_inflow * 0.004))
            fixed_add_stochastic(&p.infra[Infra_Kind.Roads], boost, r)
            fixed_add_stochastic(&p.infra[Infra_Kind.Academies], boost * 0.7, r)
        }
    }

    // 1. Редкие землетрясения (ломают инфраструктуру, но слегка пополняют верхние залежи!)
    quake_prob := f32(0.000003) + f32(0.000018) * env.tectonic * (0.5 + 0.5 * env.magmatism)
    if rng_f32(r) < quake_prob {
        triggered_quake = true
        severity := 0.12 + rng_f32(r) * 0.25
        for k in 0 ..< INFRA_KINDS {
            p.infra[k] = u16(f32(p.infra[k]) * (1.0 - severity))
        }
        p.fort_integrity = max(0.15, p.fort_integrity - severity * 0.8)
        p.devastation    = min(1.0, p.devastation + severity * 0.45)
        p.unrest         = min(0.98, p.unrest + severity * 0.25)

        // ~65% тектонических сдвигов обнажают свежие жилы и слегка пополняют выработку
        if rng_f32(r) < 0.65 {
            refill := f32(0.004 + rng_f32(r) * 0.012)
            mineral_goods := [5]Good_Kind{.Metal, .Gold_Bullion, .Fuel_Coal, .Sulfur_Powder, .Mana_Crystal}
            for mg in mineral_goods {
                if p.res_extracted[mg] > 0.0 {
                    p.res_extracted[mg] = max(0.0, p.res_extracted[mg] - p.res_total_cap[mg] * refill)
                }
            }
        }
    }

    cens_diff := (f32(dir.censorship_lvl) - f32(p.censorship)) / f32(FIXED_ONE)
    fixed_add_stochastic(&p.censorship, cens_diff * 0.05, r, 0, FIXED_MAX)

    dev_tgt := clamp(0.25 + 0.45 * p.w_real_local - 0.35 * p.unrest - 0.30 * p.devastation + 0.15 * dir.monetization, 0.10, 1.30)
    fixed_add_stochastic(&p.dev_level, 0.002 * (dev_tgt - dev_f), r)

    acad_f := f32(p.infra[Infra_Kind.Academies]) / f32(FIXED_ONE)
    tech_drift := 0.0007 * (0.4 + 0.6 * dir.monetization) * (0.4 + 0.4 * f32(p.literacy) / f32(FIXED_ONE) + 0.3 * acad_f) * max(f32(0.1), 1.0 - p.unrest)
    fixed_add_stochastic(&p.tech_progress, tech_drift, r)

    // Равновесная магия (убирает вечный уход мира в 100% магократию)
    eff_mana_field := max(0.02, env.mana_field + dir.deity_mana_bias * 0.15 - (ext_in.mana_drain * 0.02 if ext_in != nil else 0.0))
    mag_tgt := clamp(0.08 + 0.72 * eff_mana_field * (0.20 + 0.80 * dir.mage_autonomy), 0.05, 1.15)
    fixed_add_stochastic(&p.magic_progress, 0.002 * (mag_tgt - magic_f) * max(f32(0.1), 1.0 - p.unrest), r)

    for g in 0 ..< GOODS_COUNT {
        driver := magic_f if Good_Kind(g) == .Mana_Crystal else tech_f
        tgt_disc := clamp(0.25 + 0.75 * driver, 0.15, 1.0)
        cur_disc := f32(p.res_discovered[g]) / f32(FIXED_ONE)
        if tgt_disc > cur_disc {
            fixed_add_stochastic(&p.res_discovered[g], 0.002 * (tgt_disc - cur_disc), r)
        }
    }
    province_calc_awareness_vector(p)

    // 2. Закон Грешема в провинции
    gold_trust := 0.06 * clamp(p.stock[Good_Kind.Gold_Bullion] / max(1.0, p.population * 0.2), 0.0, 1.0)
    trust_tgt := clamp(dir.coin_purity * (0.55 + 0.45 * dir.state_legit) * (1.0 - 0.30 * p.unrest) + gold_trust, 0.12, 1.0)
    p.coin_trust += 0.03 * (trust_tgt - p.coin_trust)
    hoard_tgt := clamp(0.15 + 0.48 * (1.0 - f64(p.coin_trust)), 0.12, 0.62)
    m_priv    := p.m_circ + p.m_hoard
    d_hoard   := clamp(0.015 * (m_priv * hoard_tgt - p.m_hoard), -p.m_hoard * 0.5, p.m_circ * 0.5)
    p.m_circ  -= d_hoard
    p.m_hoard += d_hoard

    // 3. Эпидемии и токсичная среда
    reag_med := clamp(p.stock[Good_Kind.Reagents] / max(1.0, p.population * 0.25), 0.0, 1.0)
    plague_src := max(f32(0.0), 0.88 - p.w_real_local) * 0.5 + p.devastation * 0.25 + env.toxic_gas * 0.18 + (0.15 if ext_in != nil && ext_in.siege_active else 0.0)
    plague_tgt := clamp(plague_src - reag_med * 0.35 - 0.10 * (f32(p.infra[Infra_Kind.Granaries]) / f32(FIXED_ONE)), 0.0, 0.85)
    prev_dis := p.disease
    p.disease += 0.025 * (plague_tgt - p.disease)
    if prev_dis < 0.25 && p.disease >= 0.25 do triggered_plague = true

    // 4. Живое производство 10 товаров (включая двухслойную глубину шахт!)
    pop_k     := max(0.5, f64(p.population))
    labor_eff := pop_k * f64(1.0 - 0.35 * p.crime) * f64(1.0 - 0.25 * p.unrest) * f64(1.0 - 0.30 * p.devastation) * f64(1.0 - 0.40 * p.disease)
    tool_fac  := math.pow(max(0.1, sdiv(p.k_tools, pop_k, 1.0)), 0.14)

    coal_boost := 1.0 + 0.25 * clamp(f64(p.stock[Good_Kind.Fuel_Coal]) / (pop_k * 0.5 + 1.0), 0.0, 1.0) + 0.20 * f64(env.geothermal)
    mana_power := f64(eff_mana_field) * (0.3 + 0.7 * f64(magic_f)) * (1.0 + 0.35 * clamp(f64(p.stock[Good_Kind.Mana_Crystal]) / (pop_k * 0.2 + 1.0), 0.0, 1.0))
    frost_raw  := 1.0 if env.temp_c > -1.0 else max(0.75, 1.0 + 0.015 * f64(env.temp_c + 1.0))
    geoth_heat := min(0.75, 0.45 * math.tanh(mana_power) + 0.55 * f64(env.geothermal))
    frost_fac  := frost_raw + (1.0 - frost_raw) * geoth_heat
    eff_rain   := clamp(f64(env.rain_mult) * (1.0 + 0.12 * f64(dir.deity_weather_bias)), 0.45, 1.75)

    l_agr := f64(p.strata[Stratum_Kind.Peasantry].pop_share)
    l_crf := f64(p.strata[Stratum_Kind.Merchants].pop_share + p.strata[Stratum_Kind.High_Nobility].pop_share * 0.3)
    l_mag := f64(p.strata[Stratum_Kind.Mages].pop_share)

    food_cons_sum := 0.0
    for g in 0 ..< GOODS_COUNT {
        gk      := Good_Kind(g)
        disc    := f64(p.res_discovered[g]) / f64(FIXED_ONE)
        pot     := f64(p.res_potential[g]) * (max(0.85, disc) if g == int(Good_Kind.Food) else disc)
        depth_m := f64(calc_mining_depth_mult(p, gk, tech_f, magic_f))
        l_share := l_agr if (gk == .Food || gk == .Timber || gk == .Livestock) else (l_mag if gk == .Mana_Crystal else l_crf)

        out: f64
        if gk == .Food {
            order_fac := f64(1.0 - 0.35 * p.unrest - 0.25 * p.crime)
            t_eff     := max(0.25, f64(p.land_cap) * pot * max(0.30, order_fac))
            horse_bon := 1.0 + 0.10 * clamp(f64(p.stock[Good_Kind.Livestock]) / (pop_k * 0.4 + 1.0), 0.0, 1.0)
            out        = f64(p.prod_base[0]) * math.pow(t_eff, 0.45) * math.pow(max(0.05, labor_eff * l_share), 0.55) * tool_fac
            out       *= frost_fac * eff_rain * horse_bon * (1.0 + 0.15 * f64(tech_f))
        } else {
            out = f64(p.prod_base[g]) * pot * depth_m * math.pow(max(0.05, labor_eff * l_share), 0.85) * tool_fac
            if gk == .Metal        do out *= coal_boost * (1.0 + 0.20 * f64(tech_f))
            if gk == .Mana_Crystal do out *= (1.0 + 0.20 * f64(eff_mana_field))
        }

        // Учёт выработки недр (для больших провинций масштаб в res_total_cap)
        if gk != .Food && gk != .Timber && gk != .Livestock {
            rem_res := max(0.0, f64(p.res_total_cap[g] - p.res_extracted[g]))
            out = min(out, rem_res)
            p.res_extracted[g] += f32(out * 0.25)
        }

        p.prod_last[g] = f32(out)
        gdp_local += out * f64(p.price[g])

        gran_save := 0.004 * (f64(p.infra[Infra_Kind.Granaries]) / f64(FIXED_ONE) > 0 ? f64(p.infra[Infra_Kind.Granaries]) / f64(FIXED_ONE) : 0.0)
        decay     := (0.008 - gran_save) if g == 0 else 0.006
        q         := (f64(p.stock[g]) + out) * (1.0 - max(0.001, decay))

        // Внешний фураж от армий реально ест запасы еды провинции!
        if gk == .Food && ext_in != nil && ext_in.forage_drain > 0.0 {
            q = max(0.0, q - ext_in.forage_drain)
        }

        cons_rate := 0.23 if g == 0 else (0.018 if g == 1 else 0.011)
        half_sat  := 1.50 if g == 0 else 0.25
        cons      := pop_k * cons_rate * (q / (q + pop_k * half_sat + 1e-6))
        if g == 0 do food_cons_sum = cons

        p.cons_last[g] = f32(cons)
        p.stock[g]     = f32(max(1e-3, q - cons))

        if gk == .Metal {
            p.k_tools = clamp(p.k_tools * 0.985 + cons * 0.85, pop_k * 0.20, pop_k * 3.0)
        } else if gk == .Gold_Bullion && cons > 0.005 {
        // Прямая чеканка части добытого золота в казну (честный учёт total_minted!)
            mint_val := cons * f64(p.price[g]) * 0.18
            p.local_treasury   += mint_val
            ext_out.gold_minted += mint_val
        }

        m_eff := p.m_circ * (0.45 + 0.55 * f64(p.coin_trust))
        w_g   := 0.48 if g == 0 else (0.14 if g == 1 else 0.045)
        tgt_p := clamp((0.20 * m_eff * w_g) / (f64(p.stock[g]) + pop_k * 0.35), 0.05, 1e4)
        p.price[g] = f32(0.90 * f64(p.price[g]) + 0.10 * tgt_p)
    }

    p.w_real_local = f32(sdiv(food_cons_sum, pop_k * 0.19, 1.0))

    // 5. Налоги, пересылка в центр (country), гарнизон и строительство инфраструктуры
    rev := p.m_circ * f64(dir.tax_rate) * 0.05 * (0.35 + 0.65 * f64(dir.monetization)) *
    clamp(1.0 - 0.5 * f64(dir.corruption + p.crime), 0.1, 1.0)
    rev = min(p.m_circ * 0.30, max(0.0, rev))
    p.m_circ         -= rev
    p.local_treasury += rev

    // Перечисление доли местной казны в центр (стык с country)
    if dir.remit_rate > 0.01 && p.local_treasury > 0.1 {
        rem := min(p.local_treasury, p.local_treasury * f64(clamp(dir.remit_rate, 0.05, 0.72)))
        p.local_treasury -= rem
        ext_out.remitted_to_cent = rem
    }

    gar_tgt  := p.population * (0.02 + 0.14 * dir.mil_budget + (0.04 if dir.at_war else 0.0))
    req_pay  := f64(p.garrison) * (0.35 + 0.45 * f64(dir.monetization)) * max(0.15, dir.price_level) * 0.04
    paid_mil := min(p.local_treasury * 0.45, req_pay)
    p.local_treasury -= paid_mil
    p.m_circ         += paid_mil
    pay_ratio := clamp(f32(sdiv(paid_mil, req_pay, 1.0)) * (dir.mil_pay_ratio if dir.mil_pay_ratio > 0.01 else 1.0), 0.0, 1.2)

    if p.supply_ratio > 0.6 && p.garrison < gar_tgt {
        p.garrison += p.population * 0.0008 * clamp(pay_ratio, 0.1, 1.1)
    } else if pay_ratio < 0.5 || .Encircled in p.flags {
        p.garrison = max(p.population * 0.005, p.garrison * 0.992)
    }

    // Органическое развитие инфраструктуры из остатков local_treasury + леса/металла
    if p.local_treasury > pop_k * 0.8 && p.unrest < 0.45 && p.stock[Good_Kind.Timber] > 0.5 {
        build_budget := min(p.local_treasury * 0.04, pop_k * 0.25)
        p.local_treasury -= build_budget
        p.m_circ         += build_budget // оплата местным строителям (0.0 cons_err)
        step_inf := f32(build_budget * 0.0015)
        fixed_add_stochastic(&p.infra[Infra_Kind.Roads], step_inf, r)
        fixed_add_stochastic(&p.infra[Infra_Kind.Granaries], step_inf * 0.8, r)
        if .Coastal in p.flags do fixed_add_stochastic(&p.infra[Infra_Kind.Ports], step_inf * 0.9, r)
        if dir.mage_autonomy > 0.45 do fixed_add_stochastic(&p.infra[Infra_Kind.Mage_Towers], step_inf * 0.7, r)
    }
    if p.fort_integrity < 1.0 && p.occupier_id < 0 && (ext_in == nil || !ext_in.siege_active) {
        p.fort_integrity = min(1.0, p.fort_integrity + 0.004)
    }

    // 6. Демография без порога 0.91 (гладкий стресс голода curves.famine_stress)
    f_stress    := curves.famine_stress(p.w_real_local)
    birth_death := 0.00012 * math.tanh(3.5 * f64(p.w_real_local - 0.96))
    famine_mort := 0.00070 * math.pow(f64(f_stress), 1.6)
    plague_mort := 0.00045 * f64(p.disease)
    war_mort    := 0.00015 * f64(env.war_pressure)
    p.population = f32(max(0.4, pop_k * math.exp(birth_death - famine_mort - plague_mort - war_mort)))

    // 7. Динамика социальных страт (урбанизация, магия, роскошь!)
    lux_sat := clamp(p.stock[Good_Kind.Luxury] / max(0.5, p.population * 0.15), 0.15, 1.0)
    mana_sat := clamp(p.stock[Good_Kind.Mana_Crystal] / max(0.3, p.population * 0.08), 0.15, 1.0)
    p.strata[Stratum_Kind.Peasantry].satisfaction     = clamp(p.w_real_local - 0.1, 0.05, 0.98)
    p.strata[Stratum_Kind.High_Nobility].satisfaction = clamp(0.4 + 0.4 * lux_sat - dir.tax_rate, 0.05, 0.98)
    p.strata[Stratum_Kind.Merchants].satisfaction     = clamp(0.4 + 0.35 * lux_sat + 0.25 * p.coin_trust - dir.tariffs, 0.05, 0.98)
    p.strata[Stratum_Kind.Military].satisfaction      = clamp(0.3 + 0.65 * pay_ratio, 0.05, 0.98)
    p.strata[Stratum_Kind.Mages].satisfaction         = clamp(0.3 + 0.4 * dir.mage_autonomy + 0.3 * mana_sat, 0.05, 0.98)

    urb := clamp(0.05 + 0.16 * dev_f + (0.06 if .Coastal in p.flags else 0.0), 0.04, 0.28)
    mag_s := clamp(0.004 + 0.045 * magic_f * (0.25 + 0.75 * dir.mage_autonomy), 0.003, 0.085)
    mil_s := clamp(0.04 + 0.08 * dir.mil_budget + (0.04 if dir.at_war else 0.0), 0.03, 0.18)
    p.strata[Stratum_Kind.Merchants].pop_share += 0.002 * (urb - p.strata[Stratum_Kind.Merchants].pop_share)
    p.strata[Stratum_Kind.Mages].pop_share     += 0.002 * (mag_s - p.strata[Stratum_Kind.Mages].pop_share)
    p.strata[Stratum_Kind.Military].pop_share  += 0.002 * (mil_s - p.strata[Stratum_Kind.Military].pop_share)
    sum_non_peas := f32(0.0)
    for st in 0 ..< STRATA_COUNT do if Stratum_Kind(st) != .Peasantry do sum_non_peas += p.strata[st].pop_share
    p.strata[Stratum_Kind.Peasantry].pop_share = clamp(1.0 - sum_non_peas, 0.20, 0.85)

    // 8. Политический запрос региона и показатели для persona / country
    surplus_trade := f32(0.0)
    for g in 0 ..< GOODS_COUNT {
        if p.prod_last[g] > p.cons_last[g] * 1.15 do surplus_trade += 0.10
    }
    border_danger := env.war_pressure + p.crime * 0.5 + (0.35 if .Encircled in p.flags else 0.0)

    p.policy_wish[Policy_Axis.Tax_Extraction]  = clamp(0.06 + 0.08 * p.strata[Stratum_Kind.Crown_Admin].pop_share - 0.04 * (1.0 - p.w_real_local), 0.03, 0.25)
    p.policy_wish[Policy_Axis.Military_Budget] = clamp(0.14 + 0.35 * border_danger + 0.30 * p.strata[Stratum_Kind.Military].pop_share, 0.08, 0.55)
    p.policy_wish[Policy_Axis.Mage_Autonomy] = clamp(0.04 + 1.25 * p.strata[Stratum_Kind.Mages].pop_share + 0.08 * magic_f, 0.03, 0.85)
    p.policy_wish[Policy_Axis.Trade_Tariffs]   = clamp(0.16 - 0.12 * surplus_trade - 0.25 * p.strata[Stratum_Kind.Merchants].pop_share, 0.01, 0.35)
    p.policy_wish[Policy_Axis.Enforcement]     = clamp(0.35 + 0.50 * p.crime + 0.35 * p.unrest, 0.20, 0.90)

    unr_tgt := clamp(0.02 + 0.45 * max(f32(0.0), 0.96 - p.w_real_local) + 0.50 * max(f32(0.0), dir.tax_rate - 0.11) + 0.20 * (1.0 - pay_ratio) + 0.15 * p.devastation + 0.20 * p.disease, 0.01, 0.95)
    p.unrest += 0.012 * (unr_tgt - p.unrest)

    arm_rep := ext_in.repression_power if ext_in != nil else f32(0.0)
    p.repression_cur = clamp(dir.enforcement * 0.4 + arm_rep, 0.0, 1.5)
    crime_tgt := clamp(0.03 + 0.12 * env.karst + 0.35 * p.unrest - 0.35 * (dir.enforcement + arm_rep * 0.5) * clamp(p.garrison / max(f32(1.0), p.population * 0.05), 0.1, 1.5), 0.01, 0.95)
    p.crime += 0.02 * (crime_tgt - p.crime)

    p.rebel_pressure = clamp(p.unrest * 0.5 + p.separatism * 0.45 + p.minority_share * 0.2, 0.0, 1.0)
    if p.devastation > 0.0 do p.devastation = max(0.0, p.devastation - 0.0015)

    roads_f := f32(p.infra[Infra_Kind.Roads]) / f32(FIXED_ONE)
    mtow_f  := f32(p.infra[Infra_Kind.Mage_Towers]) / f32(FIXED_ONE)
    base_proj := dir.center_proj_base if dir.center_proj_base > 0.01 else f32(0.80)
    p.center_proj = clamp(base_proj * (0.65 + 0.25 * roads_f + 0.20 * mtow_f) * p.control, 0.05, 1.0)
    p.value_score = clamp(f32(gdp_local / max(1.0, pop_k * 0.5)) * 0.4 + dev_f * 0.4 + p.res_potential[Good_Kind.Gold_Bullion] * 0.25, 0.1, 2.5)

    ext_out.value_score = p.value_score
    ext_out.center_proj = p.center_proj
    ext_out.repression  = p.repression_cur
    ext_out.news_alert  = (p.news_alert_ticks > 0)
    return
}

// Двусторонний торговый клиринг + потоки миграции беженцев и эпидемий по рёбрам!
province_step_edge_flows :: proc(pw: ^Province_World, e: ^Province_Edge) -> (vol: f64) {
    if !e.active do return 0.0
    pa := &pw.states[e.u]
    pb := &pw.states[e.v]

    sa := pa.owner_state_id
    sb := pb.owner_state_id
    d_state := pw.diplo[sa][sb] if sa != sb else i8(1)

    // 1. Миграция беженцев и распространение болезней (даже в войну беженцы бегут, пусть и слабее)
    war_fric := f32(0.35) if d_state == -1 else f32(1.0)
    if pa.population > 1.2 || pb.population > 1.2 {
        attr_a := pa.w_real_local - pa.unrest * 0.6 - pa.devastation * 0.8 - pa.disease * 0.7
        attr_b := pb.w_real_local - pb.unrest * 0.6 - pb.devastation * 0.8 - pb.disease * 0.7
        diff := attr_b - attr_a
        if abs(diff) > 0.25 {
            from_p, to_p := pa, pb
            if diff < 0.0 { from_p, to_p = pb, pa }
            mig := min(from_p.population * 0.002, abs(diff) * 0.003 * war_fric * f32(e.integrity))
            if mig > 0.0005 {
                from_p.population -= mig
                to_p.population   += mig
                if from_p.culture_id != to_p.culture_id || from_p.religion_id != to_p.religion_id {
                    to_p.minority_culture = from_p.culture_id
                    to_p.minority_rel     = from_p.religion_id
                    to_p.minority_share   = clamp(to_p.minority_share + mig / max(1.0, to_p.population), 0.0, 0.49)
                }
            }
        }
    }

    // Распространение болезней по дорогам/портам
    if abs(pa.disease - pb.disease) > 0.08 {
        spread := (pa.disease - pb.disease) * 0.02 * f32(e.integrity) * (1.4 if e.kind == .Sea_Lane else 1.0)
        pa.disease = clamp(pa.disease - spread * 0.5, 0.0, 0.90)
        pb.disease = clamp(pb.disease + spread * 0.5, 0.0, 0.90)
    }

    if d_state == -1 do return 0.0 // эмбарго в войне

    // 2. Торговый клиринг (учитываем Livestock на скорость сухопутного обоза!)
    avg_crime := f64(0.5 * (pa.crime + pb.crime))
    liv_avg   := f64(0.5 * (pa.stock[Good_Kind.Livestock] + pb.stock[Good_Kind.Livestock]))
    horse_fac := 1.0 + 0.15 * clamp(liv_avg / max(1.0, f64(pa.population + pb.population) * 0.25), 0.0, 1.0)
    eff_cap   := f64(e.base_cap * e.integrity) * (0.65 if e.kind == .Sea_Lane else horse_fac)

    for g in 0 ..< GOODS_COUNT {
        src, dst := pa, pb
        if pa.price[g] > pb.price[g] {
            src, dst = pb, pa
        }
        src_s := src.owner_state_id
        dst_s := dst.owner_state_id

        imp_tariff := 0.01 if src_s == dst_s else (0.04 if d_state == 1 else f64(pw.directives[dst_s].tariffs))
        avg_p      := max(0.02, f64(0.5 * (src.price[g] + dst.price[g])))
        trans_cost := 0.00035 * f64(e.dist_km) * (1.0 + 2.5 * avg_crime) * avg_p + imp_tariff * avg_p
        if f64(dst.price[g] - src.price[g]) <= trans_cost do continue

        conductance := max(0.01, eff_cap * (160.0 / f64(e.dist_km)) * (1.0 - 0.55 * avg_crime) * (1.0 - imp_tariff))
        spread      := f64(dst.price[g] - src.price[g]) - trans_cost
        want_qty    := min(f64(src.stock[g]) * 0.14, conductance * 40.0 * (spread / (f64(dst.price[g]) + 1e-3)))
        if want_qty <= 0.0 do continue

        stolen     := clamp(avg_crime * 0.20, 0.0, 0.35)
        max_afford := (dst.m_circ * 0.16) / max(1e-6, avg_p * (1.0 - stolen) * (1.0 + imp_tariff))
        flow       := min(want_qty, max_afford)
        if flow <= 1e-6 do continue

        deliv := flow * (1.0 - stolen)
        pay   := deliv * avg_p
        tax_t := pay * imp_tariff
        bribe := tax_t * f64(pw.directives[dst_s].corruption)

        src.stock[g] -= f32(flow)
        dst.stock[g] += f32(deliv)

        dst.m_circ         -= (pay + tax_t)
        src.m_circ         += (pay + bribe)
        dst.local_treasury += (tax_t - bribe)

        vol += deliv
    }
    return
}

province_step_news_wheel :: proc(pw: ^Province_World) {
    slot := pw.news.cur_tick % NEWS_WHEEL_SLOTS
    hops := &pw.news.buckets[slot]

    for &hop in hops^ {
        ev := &pw.news.events[hop.news_slot]
        if !ev.active do continue
        r := int(hop.target_prov)
        if r < 0 || r >= len(pw.states) do continue

        if ev.best_rel[r] >= hop.reliability do continue
        ev.best_rel[r] = hop.reliability

        p := &pw.states[r]
        province_apply_news_impulse(p, ev, &hop)

        if hop.reliability < 38 do continue

        spd := f32(p.signal_speed) / f32(FIXED_ONE)
        fid := f32(p.signal_fidelity) / f32(FIXED_ONE)

        for eidx in pw.adj[r] {
            edge := &pw.edges[eidx]
            if !edge.active do continue
            nb := int(edge.v if edge.u == u16(r) else edge.u)
            p_nb := &pw.states[nb]

            delay: u32
            new_rel: u8
            new_mag := hop.perceived_mag

            if edge.kind == .Magic_Relay {
                if p_nb.magic_progress < u16((u32(FIXED_ONE) * 65) / 100) do continue
                delay   = 1
                new_rel = u8(f32(hop.reliability) * 0.94)
            } else {
                nb_spd := f32(p_nb.signal_speed) / f32(FIXED_ONE)
                eff_spd := max(0.15, min(spd, nb_spd))
                delay   = clamp(u32(math.round(f32(edge.dist_km) / (120.0 * eff_spd))), 1, NEWS_WHEEL_SLOTS - 1)
                atten   := 0.70 + 0.24 * fid
                new_rel = u8(f32(hop.reliability) * atten)
                distort := (1.0 - fid) * 28.0 * (rng_f32(&p.rng_state) * 2.0 - 1.0)
                new_mag = i16(clamp(i32(hop.perceived_mag) + i32(distort), -32000, 32000))
            }

            if new_rel >= 38 && ev.best_rel[nb] < new_rel {
                nxt_slot := (pw.news.cur_tick + delay) % NEWS_WHEEL_SLOTS
                append(&pw.news.buckets[nxt_slot], News_Hop{
                    news_slot     = hop.news_slot,
                    target_prov   = u16(nb),
                    perceived_mag = new_mag,
                    reliability   = new_rel,
                    via_magic     = (edge.kind == .Magic_Relay),
                })
            }
        }
    }

    clear(hops)
    pw.news.cur_tick += 1
}