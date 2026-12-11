package country

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/rand"
import geo "../geo"

regime_default_rule :: proc(gov: geo.Government_Type) -> Decision_Rule {
    switch gov {
    case .Absolute_Monarchy, .Military_Junta:  return .Monarch_Unilateral
    case .Theocracy, .Noble_Oligarchy:         return .Veto_Players
    case .Magocracy:                           return .Council_Majority
    case .Feudal_Monarchy, .Merchant_Republic: return .Weighted_Median
    }
    return .Weighted_Median
}

regime_default_inheritance :: proc(gov: geo.Government_Type) -> Inheritance_Law {
    switch gov {
    case .Absolute_Monarchy, .Military_Junta: return .Primogeniture
    case .Feudal_Monarchy, .Noble_Oligarchy:  return .Gavelkind
    case .Merchant_Republic, .Magocracy:      return .Guild_Trust
    case .Theocracy:                          return .Crown_Escheat
    }
    return .Primogeniture
}

state_apparatus_init :: proc(app: ^State_Apparatus, meta: ^geo.State_Meta, pop_total, land_total: f64, capital_prov := u16(0)) {
    app.gov_type            = meta.init_gov
    app.decision_rule       = regime_default_rule(meta.init_gov)
    app.inheritance_law     = regime_default_inheritance(meta.init_gov)
    app.inst_legit          = .Full
    app.op_legit            = 0.88
    app.mode                = .Normal
    app.monetization        = clamp(f32(meta.monetization), 0.18, 0.95)
    app.tech_era            = clamp(f32(meta.tech_era), 0.80, 1.20)
    app.winning_coalition_W = REGIME_WINNING_W[int(app.gov_type)]

    app.bureaucracy_eff     = clamp(0.42 + 0.38 * app.monetization, 0.25, 0.92)
    app.corruption          = 0.08
    app.salary_deficit      = 0.0
    app.credit_trust        = 1.0
    app.default_cooldown    = 0.0
    app.regime_cooldown     = 0.0
    app.elites_pop          = max(0.5, land_total * 0.022)
    app.elite_overprod      = 0.85
    app.psi                 = 0.02
    app.last_w_real         = 1.05
    app.fiscal_health       = 1.0
    app.admin_strain        = 0.10

    ridx := int(app.gov_type)
    tot  := f32(0.0)
    shares: [Estate]f32
    for e in Estate {
        w := RAW_REGIME_AFFINITY[ridx][int(e)] + 0.06
        if e == .Mages do w += f32(meta.archmages) * 0.08
        shares[e] = w
        tot += w
    }
    for e in Estate {
        app.estates[e] = Estate_Dynamic{
            power_share  = shares[e] / max(f32(1e-6), tot),
            satisfaction = 0.78,
            grievance    = 0.05,
            mobilization = 0.02,
        }
        app.estate_war_fatigue[e] = 0.0
    }

    // Инициализация теневых министерств
    app.ministries[.Fiscal]   = Ministry_Shadow{staff_weight = 0.22, institutional_bias = +0.15}
    app.ministries[.War]      = Ministry_Shadow{staff_weight = 0.20, institutional_bias = +0.25}
    app.ministries[.Commerce] = Ministry_Shadow{staff_weight = 0.18, institutional_bias = -0.10}
    app.ministries[.Arcane]   = Ministry_Shadow{staff_weight = 0.10 + f32(meta.archmages) * 0.06, institutional_bias = +0.10}
    app.ministries[.Faith]    = Ministry_Shadow{staff_weight = 0.15, institutional_bias = 0.0}

    app.budget = Budget_Session{
        phase           = .Idle,
        assembly_prov   = capital_prov,
        days_until_next = 90,
        tax_auth_mult   = 1.0,
        mil_auth_mult   = 1.0,
    }

    app.espionage = Espionage_State{
        spy_offense   = 0.25 + 0.20 * app.bureaucracy_eff,
        counter_intel = 0.30 + 0.25 * app.bureaucracy_eff,
    }

    app.arcane_inst = clamp(0.04 + f32(meta.archmages) * 0.22 + (0.25 if app.gov_type == .Magocracy else 0.0), 0.02, 1.0)
    app.policy[.Tax_Extraction]  = 0.09
    app.policy[.Military_Budget] = 0.36 if app.gov_type == .Military_Junta else 0.22
    app.policy[.Mage_Autonomy]   = clamp(0.08 + f32(meta.archmages) * 0.16 + (0.30 if app.gov_type == .Magocracy else 0.0), 0.04, 0.85)
    app.policy[.Trade_Tariffs]   = 0.03 if app.gov_type == .Merchant_Republic else 0.08
    app.policy[.Enforcement]     = 0.70 if app.gov_type == .Military_Junta else 0.50
}

country_init_state_rng :: proc(cw: ^Country_World, s: int, seed: u64) {
    cw.state_rng[s] = runtime.default_random_generator(&cw.state_rng_state[s])
    rand.reset(seed + u64(s + 1) * 7919, cw.state_rng[s])
}

country_world_init_all :: proc(
cw: ^Country_World,
prov_aggs: []Country_Province_Input,
desc: ^geo.World_Desc,
seed: u64,
initial_cpi: f64,
) -> (world_coupled: bool) {
    planet := geo.DEFAULT_PLANET
    if desc != nil do planet = desc.planet
    temp_shift := f64(planet.avg_temperature) - 13.0

    prov_money_sum := 0.0
    treas_sum      := 0.0

    for s in 0 ..< geo.MAX_STATES {
        country_init_state_rng(cw, s, seed)
        cw.last_mil_pay_ratio[s] = 1.0
        if !cw.state_alive[s] do continue

        meta := &cw.state_meta[s]
        agg  := &prov_aggs[s]
        cw.prov_in[s] = agg^

        cw.lat[s], cw.lon[s] = geo.oct_px_to_lat_lon(f64(meta.px), f64(meta.py))
        cw.aggression_bias[s] = meta.aggression_bias
        cw.trade_focus[s]     = meta.trade_focus
        cw.archmages[s]       = meta.archmages
        cw.coin_purity[s]     = 0.90
        cw.weather_rain[s]    = 1.0

        geo_s := geo.sample_state_geography(desc, meta.px, meta.py)
        base_t := (28.0 + temp_shift) - (geo.CLIMATE_POLE_EQUATOR_SPREAD / 90.0) * abs(cw.lat[s])
        if geo_s.valid {
            world_coupled = true
            base_t -= geo.CLIMATE_LAPSE_RATE * max(0.0, geo_s.mean_elev_m)
            base_t += geo_s.mean_temp_delta_c
        }
        cw.base_temp_c[s]  = base_t
        cw.weather_temp[s] = base_t

        pop_sum  := max(2.0, agg.population)
        land_sum := max(2.0, agg.land_cap)
        cw.treasury[s] = pop_sum * 5.0
        state_apparatus_init(&cw.apparatus[s], meta, pop_sum, land_sum, agg.capital_prov)

        prov_money_sum += agg.m_circ + agg.m_hoard + agg.local_treasury
        treas_sum      += cw.treasury[s]
    }

    cw.base_CPI    = max(1e-6, initial_cpi)
    cw.price_level = 1.0
    cw.tax_scale   = 1.0
    cw.m_initial   = prov_money_sum + treas_sum
    country_calibrate_tax_scale(cw)
    return
}

country_calibrate_tax_scale :: proc(cw: ^Country_World) {
    need_rev, have_rev := 0.0, 0.0
    for s in 0 ..< geo.MAX_STATES {
        if !cw.state_alive[s] do continue
        app := &cw.apparatus[s]
        pin := &cw.prov_in[s]
        mon := f64(app.monetization)

        have_rev += pin.m_circ * f64(app.policy[.Tax_Extraction]) * 0.05 * (0.35 + 0.65 * mon) * f64(app.bureaucracy_eff)
        mil_cost := pin.garrison * (0.35 + 0.45 * mon) * 0.04
        civ_cost := (pin.population * (0.04 + 0.02 * f64(app.policy[.Enforcement]) + f64(app.policy[.Mage_Autonomy]) * (0.02 + 0.03 * cw.archmages[s])) + app.elites_pop * 1.1) * 0.02
        need_rev += mil_cost + civ_cost
    }
    cw.tax_scale = sclamp(sdiv(need_rev, have_rev, 1.0), 0.25, 12.0, 1.0)
}

// --- Память финансов и политических структур (100% консервация) ---

country_transfer_treasury :: proc(cw: ^Country_World, from_s, to_s: int, amount: f64) -> f64 {
    if from_s == to_s || amount <= 0.0 || is_bad(amount) do return 0.0
    mv := min(amount, max(0.0, cw.treasury[from_s]))
    cw.treasury[from_s] -= mv
    cw.treasury[to_s]   += mv
    return mv
}

country_mint_treasury :: proc(cw: ^Country_World, s: int, amount: f64) {
    if amount <= 0.0 || is_bad(amount) do return
    cw.treasury[s]  += amount
    cw.total_minted += amount
}

country_burn_treasury :: proc(cw: ^Country_World, s: int, amount: f64) -> f64 {
    if amount <= 0.0 || is_bad(amount) do return 0.0
    b := min(amount, max(0.0, cw.treasury[s]))
    cw.treasury[s]  -= b
    cw.total_burned += b
    return b
}

// Запуск процедуры согласования войны в верхах (вызывается из engine/AI дипломатии)
country_begin_war_prep :: proc(
cw: ^Country_World,
s, target_s: int,
consulted: Estate_Mask,
secret_mode: bool,
holy_war := false,
) -> bool {
    if s == target_s || s < 0 || s >= geo.MAX_STATES || target_s < 0 || target_s >= geo.MAX_STATES do return false
    if !cw.state_alive[s] || !cw.state_alive[target_s] do return false
    app := &cw.apparatus[s]
    if app.war_prep.phase != .None && app.war_prep.phase != .Aborted do return false

    // Правящее сословие/корона всегда в курсе
    eff_consulted := consulted + {.Crown}
    if app.gov_type == .Military_Junta do eff_consulted += {.Military}
    if app.gov_type == .Magocracy      do eff_consulted += {.Mages}
    if app.gov_type == .Theocracy      do eff_consulted += {.Clergy}

    n_cons := 0
    for e in Estate do if e in eff_consulted do n_cons += 1

    base_days := u16(clamp(int(12.0 + 18.0 * (1.0 - f32(app.bureaucracy_eff))) + (8 if secret_mode else 0), 8, 45))
    app.war_prep = War_Prep_Session{
        phase          = .Secret_Prep if secret_mode else .Council_Debate,
        target_state   = u16(target_s),
        is_holy_war    = holy_war,
        secret_mode    = secret_mode,
        days_required  = base_days,
        consulted_mask = eff_consulted,
        approved_mask  = {.Crown},
        secrecy        = clamp(0.95 - f32(n_cons - 1) * 0.14, 0.15, 0.95) if secret_mode else 0.10,
    }
    // Созыв экстренной сессии бюджета, если война требует широкого совета
    if !secret_mode && app.budget.phase == .Idle {
        app.budget.emergency_requested = true
    }
    return true
}

country_clear_war_prep :: proc(cw: ^Country_World, s: int) {
    if s < 0 || s >= geo.MAX_STATES do return
    cw.apparatus[s].war_prep = {}
}

country_init_secession_state :: proc(
cw: ^Country_World,
parent, new_s: int,
seed_cell: ^geo.Province_Node,
new_agg: ^Country_Province_Input,
pop_share: f64,
rng: runtime.Random_Generator,
) {
    if cw.state_meta[new_s].owns_strings {
        delete(cw.state_meta[new_s].code)
        delete(cw.state_meta[new_s].name)
    }

    cw.state_serial += 1
    meta := geo.generate_procedural_state_meta(rng, new_s, seed_cell)
    delete(meta.code)
    delete(meta.name)
    meta.code = fmt.aprintf("R%d", cw.state_serial)
    meta.name = fmt.aprintf("Вольная земля #%d (%v)", cw.state_serial, meta.biome)

    px, py := geo.lat_lon_to_oct_px(math.to_degrees(f64(seed_cell.lat_rad)), math.to_degrees(f64(seed_cell.lon_rad)))
    meta.px = clamp(int(px), 0, 1023)
    meta.py = clamp(int(py), 0, 1023)

    cw.state_meta[new_s]         = meta
    cw.state_color[new_s]        = geo.generate_distinct_color(rng, new_s + cw.state_serial)
    cw.state_alive[new_s]        = true
    cw.treasury[new_s]           = 0.0
    cw.coin_purity[new_s]        = cw.coin_purity[parent]
    cw.archmages[new_s]          = meta.archmages
    cw.aggression_bias[new_s]    = meta.aggression_bias
    cw.trade_focus[new_s]        = meta.trade_focus
    cw.lat[new_s]                = math.to_degrees(f64(seed_cell.lat_rad))
    cw.lon[new_s]                = math.to_degrees(f64(seed_cell.lon_rad))
    cw.base_temp_c[new_s]        = cw.base_temp_c[parent]
    cw.weather_temp[new_s]       = cw.weather_temp[parent]
    cw.weather_rain[new_s]       = cw.weather_rain[parent]
    cw.last_mil_pay_ratio[new_s] = 1.0
    cw.prov_in[new_s]            = new_agg^
    cw.deity_in[new_s]           = cw.deity_in[parent]

    share := sclamp(pop_share * 0.65, 0.01, 0.45, 0.05)
    _ = country_transfer_treasury(cw, parent, new_s, cw.treasury[parent] * share)
    state_apparatus_init(&cw.apparatus[new_s], &cw.state_meta[new_s], max(1.0, new_agg.population), max(1.0, new_agg.land_cap), new_agg.capital_prov)
}

country_kill_state :: proc(cw: ^Country_World, t, victim, conqueror: int) {
    if !cw.state_alive[victim] || !cw.state_alive[conqueror] || victim == conqueror do return

    v_treas := cw.treasury[victim]
    v_pop   := cw.prov_in[victim].population
    v_money := v_treas + cw.prov_in[victim].m_circ + cw.prov_in[victim].m_hoard + cw.prov_in[victim].local_treasury
    v_gov   := cw.apparatus[victim].gov_type
    v_code  := cw.state_meta[victim].code
    v_name  := cw.state_meta[victim].name
    c_code  := cw.state_meta[conqueror].code
    c_name  := cw.state_meta[conqueror].name

    _ = country_transfer_treasury(cw, victim, conqueror, v_treas)
    cw.state_alive[victim] = false
    cw.apparatus[victim].war_prep = {}

    alive_left := 0
    for s in 0 ..< geo.MAX_STATES {
        if cw.state_alive[s] do alive_left += 1
    }

    add_event(
    cw, t,
    "[ГИБЕЛЬ ДЕРЖАВЫ] %s [%s, %v] пала и поглощена %s [%s]! Передано: нас. %.1fk, казна %.1f, ден. масса %.1f; осталось держав: %d",
    v_name, v_code, v_gov, c_name, c_code, v_pop, v_treas, v_money, alive_left,
    )
}

country_world_destroy :: proc(cw: ^Country_World) {
    for s in 0 ..< geo.MAX_STATES {
        if cw.state_meta[s].owns_strings {
            delete(cw.state_meta[s].code)
            delete(cw.state_meta[s].name)
        }
        for ev in cw.state_events[s] do delete(ev.msg)
        delete(cw.state_events[s])
    }
    for ev in cw.events do delete(ev.msg)
    delete(cw.events)
}