package engine

import "core:math"
import "core:math/rand"
import army "../army"
import country "../country"
import geo "../geo"
import persona "../persona"
import province "../province"
import religion "../religion"

@(private)
emit_ev :: proc(sim: ^Planetary_Sim, ev: Sim_Event) {
    append(&sim.day_events, ev)
}

@(private)
actor_ref_id_safe :: proc(pw: ^persona.Persona_World, ref: persona.Actor_Ref) -> u32 {
    if p := persona.persona_resolve(pw, ref); p != nil do return p.id
    return u32(ref.idx)
}

// Проверка котлов и снабжения через BFS от незахваченных столиц и портов
geo_update_supply_bfs :: proc(gm: ^geo.Geo_Map, state_alive: []bool) {
    n := len(gm.provinces)
    if n == 0 do return

    supplied := make([]bool, n)
    queue    := make([dynamic]u32, 0, n)
    defer delete(supplied); defer delete(queue)

    for i in 0 ..< n {
        p := &gm.provinces[i]
        gov := int(p.owner) if p.occupier == -1 else int(p.occupier)
        if gov < 0 || gov >= geo.MAX_STATES || !state_alive[gov] do continue
        if (.Capital in p.flags && p.occupier == -1) || (.Coastal in p.flags && p.occupier == -1) {
            supplied[i] = true
            append(&queue, u32(i))
        }
    }

    qh := 0
    for qh < len(queue) {
        u := int(queue[qh]); qh += 1
        pu := &gm.provinces[u]
        u_gov := int(pu.owner) if pu.occupier == -1 else int(pu.occupier)

        for k in 0 ..< int(pu.num_neighbors) {
            v := int(pu.neighbors[k])
            if supplied[v] do continue
            pv := &gm.provinces[v]
            v_gov := int(pv.owner) if pv.occupier == -1 else int(pv.occupier)
            if v_gov == u_gov {
                supplied[v] = true
                append(&queue, u32(v))
            }
        }
    }

    for i in 0 ..< n {
        p := &gm.provinces[i]
        if supplied[i] {
            p.flags -= {.Encircled}
            p.supply_ratio = min(1.0, p.supply_ratio + 0.12)
        } else {
            p.flags += {.Encircled}
            p.supply_ratio = max(0.05, p.supply_ratio - 0.22)
        }
    }
}

update_weather :: proc(sim: ^Planetary_Sim, t: int) {
    season_angle := 2.0 * math.PI * f64(t % 360) / 360.0
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        lat := sim.cw.lat[s]
        amp := 15.0 * (abs(lat) / 60.0)
        seasonal_t := -amp * math.cos(season_angle) * (1.0 if lat >= 0.0 else -1.0)
        sim.cw.weather_anom[s] = 0.92 * sim.cw.weather_anom[s] + rand.norm_float64(sim.rng) * 0.14
        sim.cw.weather_temp[s] = sim.cw.base_temp_c[s] + seasonal_t + sim.cw.weather_anom[s] * 4.0
        sim.cw.weather_rain[s] = clamp(1.0 + sim.cw.weather_anom[s] * 0.22, 0.50, 1.40)
    }
}

plan_state_recovery :: proc(sim: ^Planetary_Sim, s, provs_gained: int, pop_s, dev_sum_s: f64, prov_cnt_s: int) -> int {
    if !sim.cw.state_alive[s] do return 360
    app := &sim.cw.apparatus[s]
    pin := &sim.cw.prov_in[s]
    mon := f64(app.monetization)
    pl  := max(0.25, sim.cw.price_level)

    rev_day := pin.m_circ * f64(app.policy[.Tax_Extraction]) * 0.05 * (0.35 + 0.65 * mon) * f64(app.bureaucracy_eff)
    gar_tgt := pop_s * (0.02 + 0.14 * f64(app.policy[.Military_Budget]))
    est_cost := pop_s * (0.04 + 0.03 * mon) * pl * 0.02 + gar_tgt * (0.35 + 0.45 * mon) * pl * 0.04
    net_surplus := max(0.25, rev_day - 0.70 * est_cost)

    days_treas  := max(0.0, pop_s * 4.5 * pl + f64(app.salary_deficit) - sim.cw.treasury[s]) / net_surplus
    days_gar    := max(0.0, (gar_tgt - pin.garrison) / max(1.0, pop_s)) / 0.0005
    days_devast := max(0.0, (dev_sum_s / f64(max(1, prov_cnt_s))) - 0.04) / 0.0015
    days_stab   := max(0.0, app.psi - 0.18) * 1600.0 + max(0.0, pin.mean_unrest - 0.10) * 1400.0
    days_annex  := f64(provs_gained) * 22.0

    max_d := max(days_treas, max(days_gar, max(days_devast, max(days_stab, days_annex))))
    return clamp(int(240.0 + max_d * 1.15), 240, 2160)
}

// Фискальный клиринг между province и country (0.0 cons_err!)
sync_province_country_fiscal :: proc(sim: ^Planetary_Sim) {
    prov_idx: [geo.MAX_STATES][dynamic]int
    defer for s in 0 ..< geo.MAX_STATES do delete(prov_idx[s])

    sum_ltreas: [geo.MAX_STATES]f64
    sum_pop:    [geo.MAX_STATES]f64

    for i in 0 ..< len(sim.prov.states) {
        p := &sim.prov.states[i]
        s := int(p.owner_state_id)
        if s < 0 || s >= geo.MAX_STATES || !sim.cw.state_alive[s] do continue
        append(&prov_idx[s], i)
        sum_ltreas[s] += max(0.0, p.local_treasury)
        sum_pop[s]    += max(0.1, f64(p.population))
    }

    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] || len(prov_idx[s]) == 0 do continue
        out := &sim.cw.step_out[s]

        want_remit := out.tax_remitted_to_cent
        if want_remit > 0.0 {
            actual := 0.0
            if sum_ltreas[s] > 1e-9 {
                for pid in prov_idx[s] {
                    p := &sim.prov.states[pid]
                    take := min(p.local_treasury, want_remit * (max(0.0, p.local_treasury) / sum_ltreas[s]))
                    p.local_treasury -= take
                    actual += take
                }
            }
            sim.cw.treasury[s] += (actual - want_remit)
        }

        inject := out.money_to_provs_circ
        if inject > 0.0 {
            given := 0.0
            for pid in prov_idx[s] {
                p := &sim.prov.states[pid]
                add := inject * (max(0.1, f64(p.population)) / sum_pop[s])
                p.m_circ += add
                given    += add
            }
            sim.prov.states[prov_idx[s][0]].m_circ += (inject - given)
        }
    }
}

handle_province_owner_change :: proc(sim: ^Planetary_Sim, prov_id, old_s, new_s: int, is_peaceful: bool) {
    province.province_transfer_ownership(&sim.prov.states[prov_id], u16(new_s), is_peaceful)
    persona.persona_on_province_captured(&sim.pers, u16(prov_id), u16(old_s), u16(new_s))
}

// Синхронизация командиров из persona и оперативные приказы армиям
@(private)
step_army_ai :: proc(sim: ^Planetary_Sim, t: int) {
// 1. Обновляем навыки привязанных акторов и проверяем пополнение корпусов
    has_active: [geo.MAX_STATES]int
    for &u in sim.aw.units {
        if u.alive == army.ARMY_DEAD do continue
        st := int(u.owner_state)
        if st < geo.MAX_STATES do has_active[st] += 1

        if u.commander != army.INVALID_ARMY_ACTOR {
            pref := persona.Actor_Ref{idx = u.commander.idx, gen = u.commander.gen}
            if cp := persona.persona_resolve(&sim.pers, pref); cp != nil && int(cp.state_id) == st {
                u.commander_skill    = clamp(0.65 + 0.50 * (f32(cp.competence) / 255.0) + 0.35 * (f32(cp.exp[persona.Exp_Kind.Military]) / 255.0), 0.5, 1.5)
                u.commander_charisma = f32(cp.charisma) / 255.0
                u.commander_loyalty  = cp.loyalty_to_sovereign
            } else {
                u.commander = army.INVALID_ARMY_ACTOR
                u.commander_skill = 0.85
            }
        }
        if u.mage_attach != army.INVALID_ARMY_ACTOR {
            mref := persona.Actor_Ref{idx = u.mage_attach.idx, gen = u.mage_attach.gen}
            if mp := persona.persona_resolve(&sim.pers, mref); mp != nil && int(mp.state_id) == st {
                u.mage_skill = clamp(0.40 + 1.10 * (f32(mp.exp[persona.Exp_Kind.Arcane]) / 255.0), 0.3, 1.5)
            } else {
                u.mage_attach = army.INVALID_ARMY_ACTOR
            }
        }
    }

    if (t % 7) != 0 do return

    // 2. Раз в неделю раздаём стратегические цели армиям воюющих/мирных держав
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        if has_active[s] == 0 && sim.cw.prov_in[s].population > 6.0 && sim.cw.treasury[s] > 10.0 {
            gen_ref, mage_ref := find_state_commanders(&sim.pers, s)
            pop_s := sim.cw.prov_in[s].population
            _ = army.army_spawn(&sim.aw, u16(s), sim.state_cap_prov[s],
            pop_s * 0.020, pop_s * 0.012, pop_s * 0.003, pop_s * 0.002, 0.0, sim.cw.archmages[s] * 0.4,
            gen_ref, mage_ref, false)
        }
    }

    for i in 0 ..< len(sim.aw.units) {
        u := &sim.aw.units[i]
        if u.alive != army.ARMY_ALIVE || u.mutinous do continue
        s := int(u.owner_state)
        if s >= geo.MAX_STATES || !sim.cw.state_alive[s] do continue

        if sim.cw.at_war[s] {
            if u.order == .Hold || u.order == .Suppress {
            // Ищем приоритетную цель: сначала вернуть свою оккупированную провинцию, иначе пограничную вражескую
                best_tgt := u.prov_id
                found := false
                for p_i in 0 ..< len(sim.geomap.provinces) {
                    gp := &sim.geomap.provinces[p_i]
                    if int(gp.owner) == s && gp.occupier >= 0 && sim.diplo[s][gp.occupier] == -1 {
                        best_tgt = u16(p_i); found = true; break
                    }
                }
                if !found {
                    best_d := f32(1e9)
                    upv := &sim.geomap.provinces[u.prov_id]
                    for p_i in 0 ..< len(sim.geomap.provinces) {
                        gp := &sim.geomap.provinces[p_i]
                        gov := int(gp.owner) if gp.occupier == -1 else int(gp.occupier)
                        if gov >= 0 && gov < geo.MAX_STATES && sim.diplo[s][gov] == -1 {
                            d := geo.great_circle_distance_km(upv.lat_rad, upv.lon_rad, gp.lat_rad, gp.lon_rad)
                            if d < best_d { best_d = d; best_tgt = u16(p_i); found = true }
                        }
                    }
                }
                if found && best_tgt != u.prov_id {
                    army.army_set_order(&sim.aw, army.Army_Ref{idx = u16(i), gen = u.gen}, .March, best_tgt)
                }
            }
        } else if u.order == .March || u.order == .Siege {
            cap := sim.state_cap_prov[s]
            if u.prov_id != cap {
                army.army_set_order(&sim.aw, army.Army_Ref{idx = u16(i), gen = u.gen}, .March, cap)
            } else {
                army.army_set_order(&sim.aw, army.Army_Ref{idx = u16(i), gen = u.gen}, .Suppress if sim.cw.prov_in[s].mean_unrest > 0.25 else .Hold, cap)
            }
        }
    }
}

prepare_day :: proc(sim: ^Planetary_Sim, t: int, scenario: Scenario_Kind) {
    clear(&sim.day_events)
    clear(&sim.day_snaps)
    sim.cw.cur_day = t

    // 1. Сценарий экономического шока для S2
    if scenario == .Crisis_S2_S1 && sim.cw.state_alive[1] {
        if t == 60 {
            burned := country.country_burn_treasury(&sim.cw, 1, sim.cw.treasury[1] * 0.80)
            if burned > 0 {
                emit_ev(sim, Sim_Event{day = u32(t), kind = .Economic_Shock, actor_state = 1, val_a = f32(burned)})
                _ = province.province_emit_news(&sim.prov, sim.state_cap_prov[1], .Famine_Panic, 100)
            }
        }
        if t >= 70 && t < 200 {
            sim.cw.coin_purity[1] = max(0.38, sim.cw.coin_purity[1] - 0.0045)
            cnt := 0
            for &ps in sim.prov.states do if ps.owner_state_id == 1 do cnt += 1
            if cnt > 0 {
                each := 240.0 / f64(cnt)
                for &ps in sim.prov.states do if ps.owner_state_id == 1 do ps.m_circ += each
                sim.cw.total_minted += 240.0
            }
        }
        if t >= 260 do sim.cw.coin_purity[1] = min(0.90, sim.cw.coin_purity[1] + 0.004)
    }

    update_weather(sim, t)
    step_army_ai(sim, t)

    // 2. Стабилизационная чеканка и расчёт CPI
    cpi_sum, cpi_cnt := 0.0, 0
    s_cpi: [geo.MAX_STATES]f64
    s_pop: [geo.MAX_STATES]f64
    s_pcn: [geo.MAX_STATES]int
    for &ps in sim.prov.states {
        s := int(ps.owner_state_id)
        p_idx := f64(ps.price[0]) * 0.70 + f64(ps.price[1]) * 0.30
        cpi_sum += p_idx
        cpi_cnt += 1
        if s >= 0 && s < geo.MAX_STATES && sim.cw.state_alive[s] {
            s_cpi[s] += p_idx
            s_pop[s] += f64(ps.population)
            s_pcn[s] += 1
        }
    }
    mean_cpi := cpi_sum / f64(max(1, cpi_cnt))
    sim.cw.price_level = clamp(mean_cpi / max(1e-6, sim.cw.base_CPI), 0.05, 1e6)

    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] || s_pcn[s] == 0 do continue
        if (s_cpi[s] / f64(s_pcn[s])) / max(1e-6, sim.cw.base_CPI) < 0.98 {
            mon  := f64(sim.cw.apparatus[s].monetization)
            mint := s_pop[s] * 0.010 * sim.cw.state_meta[s].metal_mult * (0.5 + 0.5 * mon) * 0.3
            if mint > 0.0 {
                sim.cw.treasury[s]  += mint * 0.20
                each := (mint * 0.80) / f64(s_pcn[s])
                for &ps in sim.prov.states do if int(ps.owner_state_id) == s do ps.m_circ += each
                sim.cw.total_minted += mint
            }
        }
    }

    // 3. Обновляем среды и контракты провинций (из Planet_Grid + Geo_Map + Army + Religion + Persona)
    pg := sim.pgrid
    cur_t := pg.temp_a[:] if pg.front_is_a else pg.temp_b[:]
    cur_r := pg.rain_a[:] if pg.front_is_a else pg.rain_b[:]
    cur_m := pg.mana_a[:] if pg.front_is_a else pg.mana_b[:]

    n_prov := len(sim.geomap.provinces)
    for i in 0 ..< n_prov {
        gp  := &sim.geomap.provinces[i]
        ps  := &sim.prov.states[i]
        aim := &sim.aw.prov_impacts[i]

        gx := clamp(int(gp.map_x) * geo.PG_EDGE / 1280, 0, geo.PG_EDGE - 1)
        gy := clamp(int(gp.map_y) * geo.PG_EDGE / 640,  0, geo.PG_EDGE - 1)
        gidx := gy * geo.PG_EDGE + gx

        sim.prov.envs[i].temp_c       = cur_t[gidx]
        sim.prov.envs[i].rain_mult    = cur_r[gidx]
        sim.prov.envs[i].mana_field   = cur_m[gidx]
        sim.prov.envs[i].war_pressure = gp.devastation * 0.7 + (0.3 if gp.occupier >= 0 else 0.0) + (0.25 if aim.battle_happened else 0.0)

        if .Encircled in gp.flags do ps.flags += {.Encircled}
        else do ps.flags -= {.Encircled}
        ps.supply_ratio = gp.supply_ratio

        // Поступление воздействий из army (включая вчерашние бои и осады)
        sim.prov.ext_in[i] = province.Prov_External_Input{
            forage_drain     = aim.forage_drain,
            loot_requested   = aim.loot_requested,
            repression_power = aim.repression_power,
            mana_drain       = aim.mana_drain,
            dev_damage       = aim.dev_damage,
            unrest_delta     = aim.unrest_delta,
            fort_integrity   = aim.fort_integrity_new,
            has_fort_update  = aim.siege_active || aim.controller_changed,
            siege_active     = aim.siege_active,
        }

        // Обновление входа в army
        ctrl_st := ps.owner_state_id if gp.occupier < 0 else u16(gp.occupier)
        roads_f := f32(ps.infra[province.Infra_Kind.Roads]) / f32(province.FIXED_ONE)
        forts_f := f32(ps.infra[province.Infra_Kind.Forts]) / f32(province.FIXED_ONE)
        sim.aw.prov_views[i] = army.Army_Prov_View{
            owner_state      = ps.owner_state_id,
            controller_state = ctrl_st,
            move_cost        = 1.0 + 1.5 * gp.roughness + max(f32(0.0), gp.elev_m - 800.0) / 1400.0,
            road_level       = roads_f,
            weather_penalty  = max(f32(0.0), -cur_t[gidx] * 0.05) + max(f32(0.0), cur_r[gidx] - 1.15),
            fort_level       = max(gp.fort_level, forts_f * 2.5),
            fort_integrity   = ps.fort_integrity,
            garrison         = f64(ps.garrison),
            local_supply_cap = f64(ps.stock[province.Good_Kind.Food]) * 0.04 + 1.0,
            m_circ_avail     = ps.m_circ,
            mana_avail       = cur_m[gidx],
            defense_terrain  = gp.roughness * 0.7 + (0.3 if .Mountain_Pass in gp.flags else 0.0),
        }

        // Обновление входа в religion
        sim.rw.prov_in[i] = religion.Religion_Prov_Input{
            owner_state    = ps.owner_state_id,
            main_rel       = ps.religion_id,
            minority_rel   = ps.minority_rel,
            minority_share = ps.minority_share,
            population     = ps.population,
            unrest         = ps.unrest,
            disease        = ps.disease,
            devastation    = ps.devastation,
            magic_progress = f32(ps.magic_progress) / f32(province.FIXED_ONE),
        }

        // Обновляем входы для persona из реального состояния провинций (включая News_Wheel!)
        sim.pers.prov_views[i] = persona.Prov_Actor_View{
            owner_state = ps.owner_state_id,
            region_id   = ps.region_id,
            culture_id  = ps.culture_id,
            religion_id = ps.religion_id,
            power_score = ps.population * 0.1 + ps.garrison * 1.5,
            value_score = ps.value_score,
            repression  = ps.repression_cur,
            center_proj = ps.center_proj,
            unrest      = ps.unrest,
            dev_level   = f32(ps.dev_level) / f32(province.FIXED_ONE),
            policy_wish = transmute([persona.POLICY_AXES]f32)ps.policy_wish,
            news_alert  = (ps.news_alert_ticks > 0 || ps.unrest > 0.28 || ps.separatism > 0.35),
            is_capital  = .Capital in ps.flags,
        }
    }

    // 4. Синхронизация государств и агрегированных входов
    season_angle := 2.0 * math.PI * f64(t % 360) / 360.0
    for s in 0 ..< geo.MAX_STATES {
        sim.cw.at_war[s]        = false
        sim.cw.war_intensity[s] = 0.0
        sim.prov.state_alive[s] = sim.cw.state_alive[s]
        sim.rw.state_in[s].alive = sim.cw.state_alive[s]
        sim.aw.inputs[s].alive   = sim.cw.state_alive[s]
        if !sim.cw.state_alive[s] do continue

        enemy_state := u16(0)
        has_enemy := false
        for j in 0 ..< geo.MAX_STATES {
            sim.prov.diplo[s][j] = sim.diplo[s][j]
            if sim.cw.state_alive[j] && sim.diplo[s][j] == -1 {
                sim.cw.at_war[s] = true
                sim.cw.war_intensity[s] += 1.0
                if !has_enemy {
                    has_enemy   = true
                    enemy_state = u16(j)
                }
            }
        }

        app := &sim.cw.apparatus[s]
        deity_eff := &sim.cw.deity_in[s]

        // Влияние религии/богов на директивы провинций
        sim.prov.directives[s] = province.State_Directives{
            tax_rate           = app.policy[.Tax_Extraction],
            mil_budget         = app.policy[.Military_Budget],
            mage_autonomy      = app.policy[.Mage_Autonomy],
            tariffs            = app.policy[.Trade_Tariffs],
            enforcement        = app.policy[.Enforcement],
            tech_era           = app.tech_era,
            coin_purity        = f32(sim.cw.coin_purity[s]),
            state_legit        = app.op_legit,
            arcane_inst        = app.arcane_inst,
            corruption         = app.corruption,
            monetization       = app.monetization,
            center_proj_base   = sim.cw.step_out[s].center_proj_base,
            remit_rate         = 0.0, // клиринг выполняет sync_province_country_fiscal (0.0 cons_err)
            mil_pay_ratio      = f32(sim.cw.last_mil_pay_ratio[s]),
            price_level        = sim.cw.price_level,
            at_war             = sim.cw.at_war[s],
            censorship_lvl     = sim.cw.step_out[s].censorship_lvl,
            deity_weather_bias = deity_eff.weather_nudge,
            deity_mana_bias    = deity_eff.mana_tide_bias,
        }

        // Обновляем входы в persona (с Inheritance_Law, rot_index, врагом войны и притягиваемостью!)
        sim.pers.appeals[s] = persona.Country_Appeal{
            alive        = true,
            capital_prov = sim.state_cap_prov[s],
            appeal_score = sim.cw.step_out[s].appeal_score,
            rot_index    = sim.cw.rot_index[s],
        }
        sim.pers.inputs[s] = persona.Country_To_Persona{
            alive            = true,
            gov_type         = persona.Gov_Kind(int(app.gov_type)),
            mode             = persona.Institutional_Mode(int(app.mode)),
            decision_rule    = persona.Decision_Rule(int(app.decision_rule)),
            inheritance_law  = persona.Inheritance_Law(int(app.inheritance_law)),
            at_war           = sim.cw.at_war[s],
            has_war_enemy    = has_enemy,
            war_enemy_state  = enemy_state,
            primary_culture  = u16(s),
            primary_religion = sim.rw.state_in[s].state_religion,
            current_policy   = transmute([persona.POLICY_AXES]f32)app.policy,
            legitimacy       = app.op_legit,
            psi              = f32(app.psi),
            rot_index        = sim.cw.rot_index[s],
            mean_w_real      = f32(sim.cw.prov_in[s].mean_w_real),
            mean_unrest      = f32(sim.cw.prov_in[s].mean_unrest),
            treasury         = sim.cw.treasury[s],
            price_level      = sim.cw.price_level,
            pop_total        = sim.cw.prov_in[s].population,
            klepto_ratio     = sim.pers.outputs[s].klepto_ratio,
        }

        // Обновляем входы в army
        sim.aw.inputs[s] = army.Army_State_Input{
            alive        = true,
            capital_prov = sim.state_cap_prov[s],
            pay_ratio    = f32(sim.cw.last_mil_pay_ratio[s]),
            magic_mult   = f32(country.regime_magic_mult(app.gov_type)),
            holy_zeal    = sim.rw.state_out[s].holy_war_zeal,
            tech_era     = app.tech_era,
        }

        // Обновляем входы в religion
        sov_infamy := f32(0.0)
        if sp := persona.persona_resolve(&sim.pers, sim.pers.countries[s].sovereign); sp != nil {
            sov_infamy = sp.infamy
        }
        cas_tot := 0.0
        for e in 0 ..< country.ESTATE_COUNT do cas_tot += sim.cw.prov_in[s].war_casualties[e]
        sim.rw.state_in[s] = religion.Religion_State_Input{
            alive            = true,
            state_religion   = sim.rw.state_in[s].state_religion,
            gov_type         = app.gov_type,
            is_theocracy     = (app.gov_type == .Theocracy),
            is_totalitarian  = (app.mode == .Totalitarian),
            at_war           = sim.cw.at_war[s],
            is_holy_war      = sim.cw.is_holy_war[s],
            rot_index        = sim.cw.rot_index[s],
            clergy_power     = app.estates[.Clergy].power_share,
            clergy_grievance = app.estates[.Clergy].grievance,
            mage_autonomy    = app.policy[.Mage_Autonomy],
            ruler_infamy     = sov_infamy,
            war_casualties   = cas_tot,
            temple_funding   = f64(app.apparatus_upkeep) * f64(app.estates[.Clergy].power_share),
            tolerance_lvl    = clamp(1.0 - app.policy[.Enforcement] * 0.5 - (0.35 if app.gov_type == .Theocracy else 0.0), 0.05, 0.95),
        }

        sim.snap.prev_ev_cd[s]  = app.event_cooldowns
        sim.snap.prev_def_cd[s] = app.default_cooldown
        sim.snap.prev_gov[s]    = app.gov_type
        sim.snap.prev_reg_cd[s] = app.regime_cooldown

        lat := sim.cw.lat[s]
        amp := 15.0 * (abs(lat) / 60.0)
        sim.snap.pg_season_t[s] = f32(-amp * math.cos(season_angle) * (1.0 if lat >= 0.0 else -1.0) + sim.cw.weather_anom[s] * 4.0)
        sim.snap.pg_rain_t[s]   = f32(sim.cw.weather_rain[s])
        sim.snap.pg_crime_s[s]  = f32(sim.cw.prov_in[s].mean_crime)
        sim.snap.pg_mana_s[s]   = f32(sim.cw.archmages[s] * 0.12)
    }
    sim.snap.pg_season_t[255] = 0.0; sim.snap.pg_rain_t[255] = 1.0
    sim.snap.pg_crime_s[255]  = 0.03; sim.snap.pg_mana_s[255] = 0.0

    for r in 0 ..< sim.num_regions {
        pr := sim.regions[r]
        if pr == nil || !pr.active do continue
        hs := pr.host_state
        sim.snap.reg_rain[r]      = f32(sim.cw.weather_rain[hs])
        sim.snap.reg_temp[r]      = f32(sim.cw.weather_temp[hs])
        sim.snap.reg_crime[r]     = sim.snap.pg_crime_s[hs]
        sim.snap.reg_tax[r]       = sim.cw.apparatus[hs].policy[.Tax_Extraction]
        sim.snap.reg_trust[r]     = f32(sim.cw.prov_in[hs].mean_trust)
        sim.snap.reg_archmages[r] = f32(sim.cw.archmages[hs])
        sim.snap.reg_enforce[r]   = sim.cw.apparatus[hs].policy[.Enforcement]
    }
}

// Сшивка результатов дня после параллельных шагов всех 6 подсистем
finish_day :: proc(sim: ^Planetary_Sim, t: int, quakes, plagues: []bool) -> Day_Output {
// 0. Переводим события country / army / religion в POD Sim_Event и чистим строковые буферы
    for s in 0 ..< geo.MAX_STATES {
        for ev in sim.cw.state_events[s] do delete(ev.msg)
        clear(&sim.cw.state_events[s])
    }
    for &ae in sim.aw.events {
        if ae.kind == .Mutiny_Started {
            emit_ev(sim, Sim_Event{
                day = u32(t), kind = .Army_Mutiny, actor_state = i16(ae.state_id),
                prov_id = i32(ae.prov_id), actor_ref_id = ae.actor.idx != 0xFFFF ? u32(ae.actor.idx) : 0,
            })
        }
    }
    for &re in sim.rw.events {
        if re.kind == .Schism_Erupted {
            emit_ev(sim, Sim_Event{
                day = u32(t), kind = .Schism, actor_state = i16(re.state_id),
                prov_id = i32(re.prov_id), extra_int = i32(re.rel_id),
            })
        }
    }

    // 1. Вливание золота/новостей из провинций + возврат денег из persona (0.0 cons_err!)
    n_prov := len(sim.prov.states)
    tot_loot_granted := 0.0
    for i in 0 ..< n_prov {
        eo := &sim.prov.ext_out[i]
        sim.prov.total_minted += eo.gold_minted
        tot_loot_granted      += eo.loot_granted
        if i < len(quakes) && quakes[i] {
            _ = province.province_emit_news(&sim.prov, u16(i), .Earthquake_Quake, 140)
            emit_ev(sim, Sim_Event{day = u32(t), kind = .Earthquake, actor_state = i16(sim.prov.states[i].owner_state_id), prov_id = i32(i)})
        }
        if i < len(plagues) && plagues[i] {
            _ = province.province_emit_news(&sim.prov, u16(i), .Plague_Outbreak, 160)
            emit_ev(sim, Sim_Event{day = u32(t), kind = .Plague, actor_state = i16(sim.prov.states[i].owner_state_id), prov_id = i32(i)})
        }
        if sim.pers.money_to_prov_circ[i] > 0.0 {
            sim.prov.states[i].m_circ    += sim.pers.money_to_prov_circ[i]
            sim.pers.money_to_prov_circ[i] = 0.0
        }
    }

    // Перечисляем реальный грабёж от армий (ровно сколько снято с m_circ провинций -> 0.0 cons_err)
    if tot_loot_granted > 0.0 {
        tot_req := 0.0
        for s in 0 ..< geo.MAX_STATES do tot_req += sim.aw.outputs[s].loot_captured
        if tot_req > 1e-9 {
            given := 0.0
            first_looter := -1
            for s in 0 ..< geo.MAX_STATES {
                lc := sim.aw.outputs[s].loot_captured
                if lc <= 0.0 do continue
                if first_looter < 0 do first_looter = s
                share := tot_loot_granted * (lc / tot_req)
                sim.cw.treasury[s] += share
                given += share
            }
            if first_looter >= 0 {
                sim.cw.treasury[first_looter] += (tot_loot_granted - given)
            }
        }
    }

    // Применение точных распилов/конфискаций/налогов короны из persona в казну стран
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        td := sim.pers.treasury_delta_out[s]
        if td != 0.0 {
            sim.cw.treasury[s] = max(0.0, sim.cw.treasury[s] + td)
            sim.pers.treasury_delta_out[s] = 0.0
        }
    }

    // 2. Фискальный клиринг country <-> province и обработка событий persona
    sync_province_country_fiscal(sim)
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        app := &sim.cw.apparatus[s]
        po  := &sim.pers.outputs[s]

        // Выгрузка всех событий двора из буфера events[8]
        for ei in 0 ..< int(po.event_count) {
            ev := &po.events[ei]
            switch ev.kind {
            case .None:
            case .Coup_Success:
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Coup_Success, actor_state = i16(s),
                    prov_id = i32(ev.origin_prov), actor_ref_id = actor_ref_id_safe(&sim.pers, ev.actor),
                    old_gov = sim.snap.prev_gov[s], new_gov = geo.Government_Type(int(po.suggested_gov)),
                    val_a = po.regime_backlash,
                })
                _ = province.province_emit_news(&sim.prov, ev.origin_prov, .Regime_Coup, 100)
            case .Sovereign_Killed:
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Sovereign_Killed, actor_state = i16(s),
                    prov_id = i32(ev.origin_prov), actor_ref_id = actor_ref_id_safe(&sim.pers, ev.actor),
                })
                _ = province.province_emit_news(&sim.prov, ev.origin_prov, .Regime_Coup, 120)
            case .Totalitarian_Takeover:
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Totalitarian_Takeover, actor_state = i16(s),
                    prov_id = i32(ev.origin_prov), actor_ref_id = actor_ref_id_safe(&sim.pers, ev.actor),
                })
                _ = province.province_emit_news(&sim.prov, ev.origin_prov, .Regime_Coup, 135)
            case .Oligarch_Fled:
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Oligarch_Fled, actor_state = i16(s),
                    target_state = i16(ev.dest_state), prov_id = i32(ev.origin_prov),
                    actor_ref_id = actor_ref_id_safe(&sim.pers, ev.actor),
                })
            case .Constitutional_Reform:
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Constitutional_Reform, actor_state = i16(s),
                    prov_id = i32(ev.origin_prov),
                })
            case .Viceroy_Revolt:
                rebel_provs := make([dynamic]int, 0, 32)
                defer delete(rebel_provs)

                seed_cid := int(ev.origin_prov)
                if seed_cid >= 0 && seed_cid < len(sim.geomap.provinces) &&
                int(sim.geomap.provinces[seed_cid].owner) == s && !(.Capital in sim.geomap.provinces[seed_cid].flags) {
                    append(&rebel_provs, seed_cid)
                }
                for &act in sim.pers.actors {
                    if act.alive == persona.ACTOR_ALIVE && int(act.state_id) == s && act.liege == ev.actor {
                        pid := int(act.home_prov_id)
                        if pid != seed_cid && pid >= 0 && pid < len(sim.geomap.provinces) &&
                        int(sim.geomap.provinces[pid].owner) == s && !(.Capital in sim.geomap.provinces[pid].flags) {
                            already := false
                            for x in rebel_provs do if x == pid { already = true; break }
                            if !already do append(&rebel_provs, pid)
                        }
                    }
                }

                new_s := alloc_free_state_slot(sim)
                if new_s >= 0 && len(rebel_provs) >= 2 {
                    emit_ev(sim, Sim_Event{
                        day = u32(t), kind = .Viceroy_Revolt, actor_state = i16(s),
                        target_state = i16(new_s), prov_id = i32(seed_cid),
                        actor_ref_id = actor_ref_id_safe(&sim.pers, ev.actor),
                        extra_int = i32(len(rebel_provs)),
                    })
                    _ = province.province_emit_news(&sim.prov, u16(seed_cid), .Regime_Coup, 110)

                    clear_state_diplo(sim, new_s)
                    for cid in rebel_provs {
                        gp := &sim.geomap.provinces[cid]
                        gp.owner = u8(new_s); gp.state_id = u8(new_s); gp.culture_id = u8(new_s)
                        gp.occupier = -1; gp.control = 0.85
                        handle_province_owner_change(sim, cid, s, new_s, false)
                    }
                    sim.geomap.provinces[seed_cid].flags += {.Capital, .Fortified}
                    sim.prov.states[seed_cid].flags      += {.Capital}
                    sim.state_cap_prov[new_s] = u16(seed_cid)

                    if vp := persona.persona_resolve(&sim.pers, ev.actor); vp != nil {
                        vp.state_id             = u16(new_s)
                        vp.role                 = .Sovereign
                        vp.liege                = persona.INVALID_ACTOR
                        vp.loyalty_to_sovereign = 127
                        vp.is_plotting          = false
                        sim.pers.countries[new_s].sovereign = ev.actor
                        sim.pers.countries[new_s].active    = true
                    }

                    aggs_tmp: [province.MAX_STATES]province.Country_Aggregate
                    province.province_reduce_to_states(&sim.prov, &aggs_tmp)
                    a_new := &aggs_tmp[new_s]
                    a_par := &aggs_tmp[s]
                    pop_sh := a_new.population / max(1.0, a_new.population + a_par.population)
                    cin := country.Country_Province_Input{
                        alive_provs = a_new.alive_provs, capital_prov = u16(seed_cid), population = a_new.population,
                        land_cap = a_new.land_cap, garrison = a_new.garrison,
                        m_circ = a_new.m_circ, m_hoard = a_new.m_hoard, local_treasury = a_new.local_treasury,
                    }
                    country.country_init_secession_state(&sim.cw, s, new_s, &sim.geomap.provinces[seed_cid], &cin, pop_sh, sim.rng)
                    sim.rw.state_in[new_s].state_religion = sim.rw.state_in[s].state_religion
                    sim.diplo[s][new_s] = -1; sim.diplo[new_s][s] = -1
                    army.army_set_war(&sim.aw, u16(s), u16(new_s), true)
                    sim.war_aggressor[s][new_s] = true
                    sim.war_reason[s][new_s]    = .Independence
                    planet_grid_assign_from_geomap(sim.pgrid, &sim.geomap, sim.cw.state_alive[:])
                } else if vp := persona.persona_resolve(&sim.pers, ev.actor); vp != nil {
                    vp.fear = 225
                    vp.own_power *= 0.6
                    sim.prov.states[seed_cid].unrest = min(0.95, sim.prov.states[seed_cid].unrest + 0.20)
                }
            case .Coup_Failed, .Sovereign_Died, .Foreign_Asset_Seized, .Province_Invested:
            }
        }

        // Обиды обойдённых при подготовке к войне -> в лояльность придворных соответствующего сословия!
        for e in 0 ..< country.ESTATE_COUNT {
            snub := sim.cw.step_out[s].war_snub_grievance[e]
            if snub > 0.02 {
                emit_ev(sim, Sim_Event{day = u32(t), kind = .War_Council_Snub, actor_state = i16(s), val_a = snub, extra_int = i32(e)})
                off := sim.pers.state_offset[s]
                cnt := sim.pers.state_count[s]
                if off + cnt <= len(sim.pers.roster_buf) {
                    for idx in sim.pers.roster_buf[off : off + cnt] {
                        ap := &sim.pers.actors[idx]
                        if ap.alive == persona.ACTOR_ALIVE && int(ap.estate) == e {
                            ap.loyalty_to_sovereign = i8(clamp(int(ap.loyalty_to_sovereign) - int(snub * 85.0), -127, 127))
                        }
                    }
                }
            }
        }

        // Опосредованное рождение пророков / ересиархов от Богов
        if sim.rw.state_out[s].prophet_spawn_prob > 0.01 && rand.float64(sim.rng) < f64(sim.rw.state_out[s].prophet_spawn_prob * 0.05) {
            _ = persona.persona_alloc(&sim.pers, u16(s), .Pretender, .Clergy, sim.state_cap_prov[s], sim.pers.countries[s].sovereign, &sim.pers.countries[s].rng_state, 0.0, 0, false)
        }

        if sim.cw.step_out[s].regime_changed && sim.cw.pers_in[s].last_event != .Coup_Success {
            emit_ev(sim, Sim_Event{day = u32(t), kind = .Regime_Change, actor_state = i16(s), old_gov = sim.snap.prev_gov[s], new_gov = app.gov_type})
        }

        // Расчёт реальной явки на Собрание (уехали ли генералы с армиями из столицы)
        att: [country.ESTATE_COUNT]f32
        for e in 0 ..< country.ESTATE_COUNT do att[e] = 1.0
        cap := sim.state_cap_prov[s]
        away_mil, tot_mil := 0, 0
        for &u in sim.aw.units {
            if u.alive != army.ARMY_DEAD && int(u.owner_state) == s {
                tot_mil += 1
                if u.prov_id != cap do away_mil += 1
            }
        }
        if tot_mil > 0 {
            att[int(country.Estate.Military)] = clamp(1.0 - 0.65 * (f32(away_mil) / f32(tot_mil)), 0.25, 1.0)
        }

        // Расчёт интриги двора и доли купленных советников для шпионажа
        court_int, pat_cnt, alive_cnt := f32(0.0), 0, 0
        off := sim.pers.state_offset[s]
        cnt := sim.pers.state_count[s]
        if off + cnt <= len(sim.pers.roster_buf) {
            for idx in sim.pers.roster_buf[off : off + cnt] {
                ap := &sim.pers.actors[idx]
                if ap.alive != persona.ACTOR_ALIVE do continue
                alive_cnt += 1
                if ap.on_council {
                    court_int = max(court_int, f32(ap.intrigue) / 255.0)
                    if ap.patron_country != 0xFFFF && int(ap.patron_country) != s do pat_cnt += 1
                }
            }
        }

        sim.cw.pers_in[s] = country.Country_Persona_Input{
            has_court         = sim.pers.countries[s].active,
            policy_target     = transmute([country.POLICY_AXIS_COUNT]f32)po.policy_target,
            estate_power      = transmute([country.ESTATE_COUNT]f32)po.estate_power,
            estate_grievance  = transmute([country.ESTATE_COUNT]f32)po.estate_grievance,
            ruler_competence  = po.ruler_competence,
            military_command  = po.military_command,
            arcane_power      = po.arcane_power,
            winning_coalition = po.winning_coalition,
            klepto_ratio      = po.klepto_ratio,
            court_intrigue    = court_int,
            foreign_patron_fr = f32(pat_cnt) / f32(max(1, alive_cnt)),
            attendance_ratio  = att,
            treasury_delta    = 0.0, // уже применён через pers.treasury_delta_out!
            last_event        = country.Persona_Event_Kind(int(po.last_event)),
            suggested_gov     = geo.Government_Type(int(po.suggested_gov)),
            suggested_mode    = country.Institutional_Mode(int(po.suggested_mode)),
            suggested_rule    = country.Decision_Rule(int(po.suggested_rule)),
            mode_changed      = po.mode_changed,
            rule_changed      = po.rule_changed,
            regime_backlash   = po.regime_backlash,
        }
    }

    // 3. Торговый клиринг, миграция беженцев, болезни + волна новостей
    for s in 0 ..< geo.MAX_STATES do sim.cw.trade_vol_state[s] = 0.0
    trade_day := 0.0
    for &e in sim.prov.edges {
        vol := province.province_step_edge_flows(&sim.prov, &e)
        trade_day += vol
        if vol > 0.0 {
            su := int(sim.prov.states[e.u].owner_state_id)
            sv := int(sim.prov.states[e.v].owner_state_id)
            if su != sv {
                sim.cw.trade_vol_state[su] += vol
                sim.cw.trade_vol_state[sv] += vol
                if sim.diplo[su][sv] >= 0 {
                    sim.affinity[su][sv] = min(0.85, sim.affinity[su][sv] + 0.00012)
                    sim.affinity[sv][su] = sim.affinity[su][sv]
                }
            }
        }
    }
    province.province_step_news_wheel(&sim.prov)

    // Применение религиозных изменений к провинциям
    for i in 0 ..< n_prov {
        ro := &sim.rw.prov_out[i]
        ps := &sim.prov.states[i]
        if ro.conversion_delta != 0.0 {
            ps.minority_share = clamp(ps.minority_share + ro.conversion_delta, 0.0, 0.49)
        }
        if ro.plague_nudge > 0.0 do ps.disease = min(0.90, ps.disease + ro.plague_nudge)
        if ro.unrest_nudge > 0.0 do ps.unrest  = min(0.95, ps.unrest  + ro.unrest_nudge)
        if ro.heresy_sparked && ro.new_heresy_rel_id != ps.religion_id {
            ps.minority_rel   = ro.new_heresy_rel_id
            ps.minority_share = max(ps.minority_share, 0.18)
        }
    }

    // 4. Синхронизация результатов осад/оккупации из army -> province и Geo_Map
    for i in 0 ..< n_prov {
        gp  := &sim.geomap.provinces[i]
        ps  := &sim.prov.states[i]
        aim := &sim.aw.prov_impacts[i]

        if aim.siege_active || aim.controller_changed {
            ps.garrison = max(0.0, f32(aim.garrison_new))
            gp.garrison = ps.garrison
        } else {
            gp.garrison = ps.garrison
        }
        gp.population   = ps.population
        gp.devastation  = ps.devastation
        gp.tax_capacity = max(0.05, ps.prod_last[0] * 0.25 + ps.prod_last[1] * 0.8)

        if aim.controller_changed {
            old_ctrl := int(gp.owner) if gp.occupier == -1 else int(gp.occupier)
            new_ctrl := int(aim.new_controller)
            if new_ctrl == int(gp.owner) {
                gp.occupier    = -1
                ps.occupier_id = -1
            } else {
                gp.occupier    = i16(new_ctrl)
                ps.occupier_id = i16(new_ctrl)
            }

            if old_ctrl >= 0 && old_ctrl < geo.MAX_STATES && new_ctrl >= 0 && new_ctrl < geo.MAX_STATES &&
            sim.cw.state_alive[old_ctrl] && sim.cw.state_alive[new_ctrl] && old_ctrl != new_ctrl {
                loot_amt := min(f64(gp.tax_capacity) * 6.0, country.LOOT_TREASURY_FRACTION * max(0.0, sim.cw.treasury[old_ctrl]))
                country.country_transfer_treasury(&sim.cw, old_ctrl, new_ctrl, loot_amt)
                sim.war_loot_total[new_ctrl][old_ctrl] += loot_amt

                if .Capital in gp.flags && !sim.war_cap_fallen[new_ctrl][old_ctrl] {
                    sim.war_cap_fallen[new_ctrl][old_ctrl] = true
                    orig_owner := int(gp.owner)
                    kind := Event_Kind.Capital_Liberated if new_ctrl == orig_owner else .Capital_Fallen
                    emit_ev(sim, Sim_Event{
                        day = u32(t), kind = kind, actor_state = i16(new_ctrl),
                        target_state = i16(orig_owner), prov_id = i32(i), val_a = f32(loot_amt),
                    })
                    _ = province.province_emit_news(&sim.prov, u16(i), .Capital_Fallen, 130)
                } else {
                    sim.war_front_gains[new_ctrl][old_ctrl]    += 1
                    sim.war_front_last_prov[new_ctrl][old_ctrl] = u32(i)
                }
            }
        }
    }

    if (t % 7) == 0 {
        geo_update_supply_bfs(&sim.geomap, sim.cw.state_alive[:])
    }

    // Проверка полного падения государства (0 незанятых провинций -> аннексия)
    if (t % 14) == 0 {
        free_provs: [geo.MAX_STATES]int
        cap_conq:   [geo.MAX_STATES]int
        for s in 0 ..< geo.MAX_STATES do cap_conq[s] = -1
        for i in 0 ..< n_prov {
            gp := &sim.geomap.provinces[i]
            if gp.occupier == -1 do free_provs[int(gp.owner)] += 1
            else if .Capital in gp.flags do cap_conq[int(gp.owner)] = int(gp.occupier)
        }
        annex_happened := false
        for s in 0 ..< geo.MAX_STATES {
            if !sim.cw.state_alive[s] || free_provs[s] > 0 do continue
            conq := cap_conq[s]
            if conq < 0 || !sim.cw.state_alive[conq] || conq == s {
                for i in 0 ..< n_prov {
                    if int(sim.geomap.provinces[i].owner) == s && sim.geomap.provinces[i].occupier >= 0 {
                        conq = int(sim.geomap.provinces[i].occupier); break
                    }
                }
            }
            if conq >= 0 && conq != s && sim.cw.state_alive[conq] {
                annex_happened = true
                for i in 0 ..< n_prov {
                    gp := &sim.geomap.provinces[i]
                    if int(gp.owner) == s {
                        new_own := int(gp.occupier)
                        if new_own < 0 || !sim.cw.state_alive[new_own] do new_own = conq
                        handle_province_owner_change(sim, i, s, new_own, false)
                    }
                }
                geo.geo_apply_conquest_cells(&sim.geomap, s, conq, sim.cw.state_alive[:])
                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .State_Annexed, actor_state = i16(s),
                    target_state = i16(conq),
                    val_a = f32(sim.cw.prov_in[s].population),
                    val_b = f32(sim.cw.treasury[s]),
                })
                country.country_kill_state(&sim.cw, t, s, conq)
                clear_state_diplo(sim, s)
            }
        }
        if annex_happened {
            planet_grid_assign_from_geomap(sim.pgrid, &sim.geomap, sim.cw.state_alive[:])
        }
    }

    // Сепаратизм и рождение новых держав
    mean_unr: [geo.MAX_STATES]f64
    op_leg:   [geo.MAX_STATES]f32
    psi_arr:  [geo.MAX_STATES]f64
    for s in 0 ..< geo.MAX_STATES {
        mean_unr[s] = sim.cw.prov_in[s].mean_unrest
        op_leg[s]   = sim.cw.apparatus[s].op_legit
        psi_arr[s]  = sim.cw.apparatus[s].psi
    }
    if geo.geo_plan_separatism(&sim.geomap, t, sim.rng, sim.cw.state_alive[:], mean_unr[:], op_leg[:], psi_arr[:]) {
        new_s := alloc_free_state_slot(sim)
        if new_s >= 0 {
            plan := &sim.geomap.sep_plan
            seed_cell := &sim.geomap.provinces[plan.seed_cell]
            clear_state_diplo(sim, new_s)

            for cid in plan.rebel_cells {
                handle_province_owner_change(sim, cid, plan.parent, new_s, false)
            }
            geo.geo_commit_separatist_cells(&sim.geomap, new_s)
            sim.prov.states[plan.seed_cell].flags += {.Capital}
            sim.state_cap_prov[new_s] = u16(plan.seed_cell)

            aggs_tmp: [province.MAX_STATES]province.Country_Aggregate
            province.province_reduce_to_states(&sim.prov, &aggs_tmp)
            a_new := &aggs_tmp[new_s]
            cin := country.Country_Province_Input{
                alive_provs = a_new.alive_provs, capital_prov = u16(plan.seed_cell), population = a_new.population,
                land_cap = a_new.land_cap, garrison = a_new.garrison,
                m_circ = a_new.m_circ, m_hoard = a_new.m_hoard, local_treasury = a_new.local_treasury,
            }
            country.country_init_secession_state(&sim.cw, plan.parent, new_s, seed_cell, &cin, plan.pop_share, sim.rng)
            sim.rw.state_in[new_s].state_religion = sim.prov.states[plan.seed_cell].religion_id

            rebel_provs := make([]u16, len(plan.rebel_cells))
            defer delete(rebel_provs)
            for cid, k in plan.rebel_cells do rebel_provs[k] = u16(cid)
            persona.persona_init_country(&sim.pers, new_s, persona.Gov_Kind(int(sim.cw.apparatus[new_s].gov_type)), rebel_provs, u64(t + 100))

            sim.diplo[plan.parent][new_s] = -1; sim.diplo[new_s][plan.parent] = -1
            army.army_set_war(&sim.aw, u16(plan.parent), u16(new_s), true)
            sim.war_aggressor[plan.parent][new_s] = true
            sim.war_reason[plan.parent][new_s]    = .Independence
            sim.affinity[plan.parent][new_s] = -0.50; sim.affinity[new_s][plan.parent] = -0.50
            planet_grid_assign_from_geomap(sim.pgrid, &sim.geomap, sim.cw.state_alive[:])

            emit_ev(sim, Sim_Event{
                day = u32(t), kind = .Secession, actor_state = i16(plan.parent),
                target_state = i16(new_s), prov_id = i32(plan.seed_cell),
                val_a = f32(a_new.population), extra_int = i32(len(plan.rebel_cells)),
            })
        }
    }

    // 5. Дипломатия, согласование подготовки к войне в верхах и мирные договоры
    step_diplomacy_and_treaties(sim, t)

    // 6. Свёртка провинций + потерь/содержания из army для следующего шага country
    aggs: [province.MAX_STATES]province.Country_Aggregate
    province.province_reduce_to_states(&sim.prov, &aggs)
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        a  := &aggs[s]
        ao := &sim.aw.outputs[s]
        cin := country.Country_Province_Input{
            alive_provs     = a.alive_provs,
            capital_prov    = sim.state_cap_prov[s],
            population      = a.population,
            land_cap        = a.land_cap,
            garrison        = a.garrison,
            gdp_nominal     = a.gdp_nominal,
            m_circ          = a.m_circ,
            m_hoard         = a.m_hoard,
            local_treasury  = a.local_treasury,
            mean_unrest     = a.mean_unrest,
            mean_crime      = a.mean_crime,
            mean_w_real     = a.mean_w_real,
            mean_trust      = a.mean_trust,
            mean_tech       = a.mean_tech,
            mean_magic      = a.mean_magic,
            rebel_pressure  = a.rebel_pressure,
            mana_avg        = clamp(0.5 * sim.pg_mana_avg[s] + 0.5 * a.mana_avg, 0.05, 1.50),
            trade_vol_day   = sim.cw.trade_vol_state[s],
            policy_wish     = transmute([country.POLICY_AXIS_COUNT]f64)a.policy_wish,
            estate_shares   = transmute([country.ESTATE_COUNT]f64)a.estate_shares,
            army_upkeep_req = ao.upkeep_required,
        }
        for e in 0 ..< country.ESTATE_COUNT {
            cin.war_casualties[e] = ao.casualties_by_estate[e]
        }
        sim.cw.prov_in[s] = cin
    }

    return build_day_output(sim, t, trade_day, &aggs)
}

@(private)
step_diplomacy_and_treaties :: proc(sim: ^Planetary_Sim, t: int) {
    prov_cnt, occ_cnt_own: [geo.MAX_STATES]int
    pop_cnt, dev_sum: [geo.MAX_STATES]f64
    for &pv in sim.geomap.provinces {
        s := int(pv.owner)
        if s >= 0 && s < geo.MAX_STATES && sim.cw.state_alive[s] {
            prov_cnt[s] += 1
            pop_cnt[s]  += f64(pv.population)
            dev_sum[s]  += f64(pv.devastation)
            if pv.occupier >= 0 do occ_cnt_own[s] += 1
        }
    }

    for a in 0 ..< geo.MAX_STATES {
        for b in 0 ..< geo.MAX_STATES {
            if sim.truce_timer[a][b] > 0 do sim.truce_timer[a][b] -= 1
            if sim.aid_cooldown[a][b] > 0 do sim.aid_cooldown[a][b] -= 1
        }
    }

    war_cnt, ally_cnt: [geo.MAX_STATES]int
    is_prep_att, under_threat: [geo.MAX_STATES]bool
    for i in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[i] do continue
        wp := &sim.cw.apparatus[i].war_prep
        if wp.phase != .None && wp.phase != .Aborted {
            is_prep_att[i] = true
            if wp.leaked_to_target && int(wp.target_state) < geo.MAX_STATES {
                under_threat[wp.target_state] = true
            }
        }
        for j in 0 ..< geo.MAX_STATES {
            if !sim.cw.state_alive[j] || i == j do continue
            if sim.diplo[i][j] == -1 do war_cnt[i] += 1
            else if sim.diplo[i][j] == 1 do ally_cnt[i] += 1
        }
    }

    // Исполнение завершённой в country процедуры согласования войны
    for att in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[att] || !sim.cw.step_out[att].war_prep_ready do continue
        dfn := int(sim.cw.step_out[att].war_prep_target)
        country.country_clear_war_prep(&sim.cw, att)
        if dfn < 0 || dfn >= geo.MAX_STATES || !sim.cw.state_alive[dfn] || sim.diplo[att][dfn] != 0 || war_cnt[att] > 0 {
            continue
        }

        coal_power := sim.cw.power_score[dfn]
        for k in 0 ..< geo.MAX_STATES {
            if k != att && k != dfn && sim.cw.state_alive[k] && sim.diplo[dfn][k] == 1 && sim.diplo[att][k] != 1 {
                coal_power += sim.cw.power_score[k] * 0.70
            }
        }
        pr := sim.cw.power_score[att] / (coal_power + 1.0)
        if pr < 0.75 || sim.cw.apparatus[att].psi > 0.62 || sim.cw.treasury[att] < pop_cnt[att] * 1.2 {
            sim.truce_timer[att][dfn] = 240
            emit_ev(sim, Sim_Event{day = u32(t), kind = .War_Deterred, actor_state = i16(att), target_state = i16(dfn), val_a = f32(pr)})
            continue
        }

        sim.diplo[att][dfn] = -1; sim.diplo[dfn][att] = -1
        army.army_set_war(&sim.aw, u16(att), u16(dfn), true)
        sim.war_aggressor[att][dfn] = true
        sim.war_days[att][dfn] = 0; sim.war_days[dfn][att] = 0
        sim.war_loot_total[att][dfn] = 0; sim.war_loot_total[dfn][att] = 0
        sim.war_cap_fallen[att][dfn] = false; sim.war_cap_fallen[dfn][att] = false
        sim.war_reason[att][dfn] = sim.war_prep_reason[att][dfn]
        sim.cw.is_holy_war[att]  = (sim.war_reason[att][dfn] == .Ideology)
        sim.cw.is_holy_war[dfn]  = sim.cw.is_holy_war[att]
        sim.affinity[att][dfn]   = max(-1.0, sim.affinity[att][dfn] - 0.25)
        sim.affinity[dfn][att]   = sim.affinity[att][dfn]
        war_cnt[att] += 1; war_cnt[dfn] += 1

        emit_ev(sim, Sim_Event{day = u32(t), kind = .War_Declared, reason = sim.war_reason[att][dfn], actor_state = i16(att), target_state = i16(dfn), val_a = f32(pr)})
        _ = province.province_emit_news(&sim.prov, sim.state_cap_prov[att], .War_Declared, 100)
        _ = province.province_emit_news(&sim.prov, sim.state_cap_prov[dfn], .War_Declared, 100)

        for ally in 0 ..< geo.MAX_STATES {
            if ally == att || ally == dfn || !sim.cw.state_alive[ally] do continue
            if sim.diplo[dfn][ally] == 1 && sim.diplo[att][ally] == 0 && war_cnt[ally] < 2 && sim.cw.treasury[ally] > pop_cnt[ally] {
                sim.diplo[att][ally] = -1; sim.diplo[ally][att] = -1
                army.army_set_war(&sim.aw, u16(att), u16(ally), true)
                sim.war_aggressor[att][ally] = true
                sim.war_reason[att][ally]    = .Ally_Duty
                war_cnt[ally] += 1
            }
        }
    }

    // Еженедельная дипломатия: союзы и запуск согласования подготовки к войне в верхах
    if (t % 7) == 0 && t > 14 {
        geo.geo_update_border_intel(&sim.geomap, sim.cw.state_alive[:])
        for a in 0 ..< geo.MAX_STATES {
            if !sim.cw.state_alive[a] do continue
            for b in a + 1 ..< geo.MAX_STATES {
                if !sim.cw.state_alive[b] || !sim.geomap.border.has_land[a][b] do continue
                if sim.diplo[a][b] == 0 && sim.truce_timer[a][b] == 0 {
                    sim.affinity[a][b] += 0.0028 * (0.05 - sim.affinity[a][b])
                    sim.affinity[b][a] = sim.affinity[a][b]
                    if sim.affinity[a][b] >= (0.16 if (under_threat[a] || under_threat[b]) else 0.28) && ally_cnt[a] < 3 && ally_cnt[b] < 3 {
                        if rand.float64(sim.rng) < 0.025 {
                            sim.diplo[a][b] = 1; sim.diplo[b][a] = 1
                            army.army_set_allied(&sim.aw, u16(a), u16(b), true)
                            ally_cnt[a] += 1; ally_cnt[b] += 1
                            emit_ev(sim, Sim_Event{day = u32(t), kind = .Alliance_Formed, actor_state = i16(a), target_state = i16(b), val_a = f32(sim.affinity[a][b])})
                        }
                    }
                }

                for pair in ([2][2]int{{a, b}, {b, a}}) {
                    att, dfn := pair[0], pair[1]
                    if sim.diplo[att][dfn] != 0 || sim.truce_timer[att][dfn] > 0 || war_cnt[att] > 0 || is_prep_att[att] || t < sim.recovery_until[att] do continue
                    app_att := &sim.cw.apparatus[att]
                    app_dfn := &sim.cw.apparatus[dfn]

                    cb_pop := max(0.0, 0.98 - app_att.last_w_real) * 4.0 * clamp(f64(sim.geomap.border.border_land_ratio[att][dfn]), 0.2, 2.0)
                    cb_eco := max(0.0, f64(sim.geomap.border.border_wealth_ratio[att][dfn]) - 1.05) * 0.75
                    cb_tar := max(0.0, f64(app_dfn.policy[.Trade_Tariffs]) - 0.11) * (3.0 if app_att.gov_type == .Merchant_Republic else 1.0)
                    cb_irr := min(0.85, f64(sim.geomap.border.irredentist_cells[att][dfn]) * 0.14)
                    cb_rel := 0.45 if (sim.rw.state_in[att].state_religion != sim.rw.state_in[dfn].state_religion && sim.rw.state_out[att].holy_war_zeal > 0.35) else 0.0
                    cb_div := max(0.0, app_att.psi - 0.30) * 0.6 + app_dfn.psi * 0.35

                    reason := War_Reason.Loot; best := cb_eco
                    if cb_pop > best { best = cb_pop; reason = .Overpopulation }
                    if cb_tar > best { best = cb_tar; reason = .Trade_Tariffs }
                    if cb_irr > best { best = cb_irr; reason = .Revanchism }
                    if cb_rel > best { best = cb_rel; reason = .Ideology }
                    if cb_div > best { best = cb_div; reason = .Power_Crisis if app_att.psi >= 0.18 else .Intervention }

                    pr := sim.cw.power_score[att] / (sim.cw.power_score[dfn] + 1.0)
                    drive := (cb_pop + cb_eco + cb_tar + cb_irr + cb_rel + cb_div) * (0.45 + 0.70 * sim.cw.aggression_bias[att]) * max(0.1, 1.0 - max(0.0, sim.affinity[att][dfn]) * 2.0)
                    if drive >= 0.30 && pr >= 0.80 && rand.float64(sim.rng) < country.sigmoid(5.0 * (drive - 0.58)) * 0.024 {
                    // Выбираем круг согласования (или тайный обход!)
                        secret := (app_att.gov_type == .Absolute_Monarchy || app_att.gov_type == .Military_Junta || app_att.mode == .Totalitarian) && rand.float64(sim.rng) < 0.45
                        consulted := country.Estate_Mask{.Crown, .Military}
                        if !secret {
                            consulted += {.High_Nobility, .Clergy, .Merchants, .Mages}
                        }
                        if country.country_begin_war_prep(&sim.cw, att, dfn, consulted, secret, reason == .Ideology) {
                            sim.war_prep_reason[att][dfn] = reason
                            is_prep_att[att] = true
                            emit_ev(sim, Sim_Event{day = u32(t), kind = .Mobilization, reason = reason, actor_state = i16(att), target_state = i16(dfn), val_a = f32(pr)})
                        }
                    }
                }
            }
        }
    }

    // Мирные договоры (с учётом дифференцированной усталости слоёв!)
    treaty_signed := false
    for su in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[su] do continue
        for sv in su + 1 ..< geo.MAX_STATES {
            if !sim.cw.state_alive[sv] || sim.diplo[su][sv] != -1 do continue
            sim.war_days[su][sv] += 1; sim.war_days[sv][su] += 1
            wd := f64(sim.war_days[su][sv])

            // Взвешенная усталость от войны правящих/ключевых сословий
            fat_u, fat_v := f32(0.0), f32(0.0)
            for e in country.Estate {
                fat_u += sim.cw.apparatus[su].estate_war_fatigue[e] * sim.cw.apparatus[su].estates[e].power_share
                fat_v += sim.cw.apparatus[sv].estate_war_fatigue[e] * sim.cw.apparatus[sv].estates[e].power_share
            }

            occ_max := max(f64(occ_cnt_own[su]) / f64(max(1, prov_cnt[su])), f64(occ_cnt_own[sv]) / f64(max(1, prov_cnt[sv])))
            exh := 0.70 * country.sigmoid(0.018 * (wd - 180.0)) +
            0.85 * clamp((occ_max - 0.15) / 0.55, 0.0, 1.2) +
            0.75 * f64(max(fat_u, fat_v)) +
            0.40 * max(sim.cw.apparatus[su].psi, sim.cw.apparatus[sv].psi)

            if wd >= 25 && rand.float64(sim.rng) < country.sigmoid(3.5 * (exh - 1.15)) * 0.06 {
                sim.diplo[su][sv] = 0; sim.diplo[sv][su] = 0
                army.army_set_war(&sim.aw, u16(su), u16(sv), false)
                sim.war_aggressor[su][sv] = false; sim.war_aggressor[sv][su] = false
                sim.cw.is_holy_war[su] = false; sim.cw.is_holy_war[sv] = false
                treaty_signed = true

                for i in 0 ..< len(sim.geomap.provinces) {
                    pv := &sim.geomap.provinces[i]
                    if int(pv.owner) == sv && int(pv.occupier) == su {
                        handle_province_owner_change(sim, i, sv, su, true)
                    } else if int(pv.owner) == su && int(pv.occupier) == sv {
                        handle_province_owner_change(sim, i, su, sv, true)
                    }
                }

                gain_a, gain_b, _, _ := geo.geo_apply_treaty_cells(&sim.geomap, su, sv)
                da := plan_state_recovery(sim, su, gain_a, pop_cnt[su], dev_sum[su], prov_cnt[su])
                db := plan_state_recovery(sim, sv, gain_b, pop_cnt[sv], dev_sum[sv], prov_cnt[sv])
                truce := clamp(max(da, db), 240, 2160)
                sim.truce_timer[su][sv] = truce; sim.truce_timer[sv][su] = truce
                sim.recovery_until[su] = max(sim.recovery_until[su], t + da)
                sim.recovery_until[sv] = max(sim.recovery_until[sv], t + db)

                emit_ev(sim, Sim_Event{
                    day = u32(t), kind = .Peace_Treaty, reason = sim.war_reason[su][sv],
                    actor_state = i16(su), target_state = i16(sv),
                    val_a = f32(gain_a), val_b = f32(gain_b), val_c = f32(sim.war_loot_total[su][sv] + sim.war_loot_total[sv][su]),
                    extra_int = i32(wd),
                })
                _ = province.province_emit_news(&sim.prov, sim.state_cap_prov[su], .Peace_Treaty, 80)
                sim.war_loot_total[su][sv] = 0; sim.war_loot_total[sv][su] = 0
            }
        }
    }

    if treaty_signed {
        geo.geo_ensure_capitals(&sim.geomap, sim.cw.state_alive[:], sim.cw.state_meta[:])
        for i in 0 ..< len(sim.geomap.provinces) {
            if .Capital in sim.geomap.provinces[i].flags {
                sim.prov.states[i].flags += {.Capital}
                sim.state_cap_prov[sim.geomap.provinces[i].owner] = u16(i)
            }
        }
        planet_grid_assign_from_geomap(sim.pgrid, &sim.geomap, sim.cw.state_alive[:])
    }
}

@(private)
build_day_output :: proc(sim: ^Planetary_Sim, t: int, trade_day: f64, aggs: ^[province.MAX_STATES]province.Country_Aggregate) -> Day_Output {
    prov_money := province.province_compute_money_total(&sim.prov)
    pers_money := persona.persona_compute_wealth_total(&sim.pers)
    treas_tot  := 0.0
    for s in 0 ..< geo.MAX_STATES do if sim.cw.state_alive[s] do treas_tot += sim.cw.treasury[s]
    army_loot  := 0.0
    for &u in sim.aw.units do if u.alive != army.ARMY_DEAD do army_loot += u.loot_buffer

    expected_money := sim.total_m_initial +
    (sim.cw.total_minted - sim.cw.total_burned) +
    (sim.prov.total_minted - sim.prov.total_burned)
    cons_err := abs((prov_money + treas_tot + pers_money + army_loot) - expected_money)

    wars, alliances := 0, 0
    state_wars: [geo.MAX_STATES]int
    for i in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[i] do continue
        for j in i + 1 ..< geo.MAX_STATES {
            if !sim.cw.state_alive[j] do continue
            if sim.diplo[i][j] == -1 { wars += 1; state_wars[i] += 1; state_wars[j] += 1 }
            else if sim.diplo[i][j] == 1 do alliances += 1
        }
    }

    pop_tot, gdp_tot, w_sum, eo_sum, psi_sum, unr_sum, crm_sum, tech_sum := 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    max_psi, tot_power, p1, p2, p3 := 0.0, 0.0, 0.0, 0.0, 0.0
    heg_s, max_provs, alive_states := -1, 0, 0
    pm_mon, pm_rep, pm_jun, pm_the, pm_mag := 0, 0, 0, 0, 0
    tot_provs := max(1, len(sim.geomap.provinces))

    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] {
            sim.day_briefs[s].alive = false
            continue
        }
        alive_states += 1
        a   := &aggs[s]
        app := &sim.cw.apparatus[s]
        pop := a.population
        pop_tot  += pop
        gdp_tot  += a.gdp_nominal
        w_sum    += app.last_w_real * pop
        eo_sum   += app.elite_overprod * pop
        psi_sum  += app.psi * pop
        unr_sum  += a.mean_unrest * pop
        crm_sum  += a.mean_crime * pop
        tech_sum += f64(app.tech_era) * pop
        if app.psi > max_psi do max_psi = app.psi

        pw_s := max(0.0, sim.cw.power_score[s])
        tot_power += pw_s
        if pw_s > p1 { p3 = p2; p2 = p1; p1 = pw_s; heg_s = s }
        else if pw_s > p2 { p3 = p2; p2 = pw_s }
        else if pw_s > p3 { p3 = pw_s }
        if a.alive_provs > max_provs do max_provs = a.alive_provs

        switch app.gov_type {
        case .Absolute_Monarchy, .Feudal_Monarchy, .Noble_Oligarchy: pm_mon += a.alive_provs
        case .Merchant_Republic: pm_rep += a.alive_provs
        case .Military_Junta:    pm_jun += a.alive_provs
        case .Theocracy:         pm_the += a.alive_provs
        case .Magocracy:         pm_mag += a.alive_provs
        }

        sim.day_briefs[s] = State_Brief{
            alive        = true,
            code         = sim.cw.state_meta[s].code,
            name         = sim.cw.state_meta[s].name,
            gov_type     = app.gov_type,
            biome        = sim.cw.state_meta[s].biome,
            provs        = a.alive_provs,
            pop_k        = pop,
            treasury     = sim.cw.treasury[s],
            unrest_pct   = a.mean_unrest * 100.0,
            legit_pct    = f64(app.op_legit) * 100.0,
            w_real       = app.last_w_real,
            elite_over   = app.elite_overprod,
            psi          = app.psi,
            credit_trust = f64(app.credit_trust),
            tech_era     = app.tech_era,
            arcane_inst  = app.arcane_inst,
            archmages    = sim.cw.archmages[s],
            coin_purity  = sim.cw.coin_purity[s],
            tariffs_pct  = f64(app.policy[.Trade_Tariffs]) * 100.0,
        }

        if (t % 30) == 0 {
            append(&sim.day_snaps, State_Snap{
                day = t, state_id = s, code = sim.cw.state_meta[s].code, name = sim.cw.state_meta[s].name,
                gov_type = app.gov_type, provs = a.alive_provs, pop = pop, gdp = a.gdp_nominal,
                power = pw_s, treasury = sim.cw.treasury[s], w_real = app.last_w_real,
                elite_over = app.elite_overprod, psi = app.psi, unrest = a.mean_unrest * 100.0,
                legit = f64(app.op_legit) * 100.0, crime = a.mean_crime * 100.0,
                tech_era = app.tech_era, arcane = app.arcane_inst, at_war = state_wars[s],
            })
        }
    }

    inv_pop := 1.0 / max(1e-6, pop_tot)
    inv_pw  := 100.0 / max(1e-6, tot_power)
    inv_prv := 100.0 / f64(tot_provs)

    return Day_Output{
        metrics = Day_Metrics{
            day = t, global_CPI = sim.cw.price_level * 100.0, global_GDP = gdp_tot, global_trade = trade_day,
            global_crime = (crm_sum * inv_pop) * 100.0, wars_active = wars, alliances_active = alliances,
            alive_states = alive_states, cons_err = cons_err, global_pop = pop_tot,
            mean_w_real = w_sum * inv_pop, mean_elite_over = eo_sum * inv_pop,
            mean_PSI = psi_sum * inv_pop, max_PSI = max_psi,
            mean_unrest = (unr_sum * inv_pop) * 100.0, mean_legit = sim.day_briefs[max(0, heg_s)].legit_pct,
            mean_tech = tech_sum * inv_pop,
            hegemon_power_pct = p1 * inv_pw, top3_power_pct = (p1 + p2 + p3) * inv_pw,
            hegemon_provs_pct = f64(max_provs) * inv_prv,
            hegemon_code = sim.cw.state_meta[heg_s].code if heg_s >= 0 else "-",
            hegemon_gov  = sim.cw.apparatus[heg_s].gov_type if heg_s >= 0 else .Feudal_Monarchy,
            provs_monarchy = f64(pm_mon) * inv_prv, provs_republic = f64(pm_rep) * inv_prv,
            provs_junta = f64(pm_jun) * inv_prv, provs_theocracy = f64(pm_the) * inv_prv,
            provs_magocracy = f64(pm_mag) * inv_prv,
        },
        briefs      = sim.day_briefs,
        events      = sim.day_events[:],
        state_snaps = sim.day_snaps[:],
    }
}