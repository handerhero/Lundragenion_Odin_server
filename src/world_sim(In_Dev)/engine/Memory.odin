package engine

import "base:runtime"
import "core:math"
import "core:math/rand"
import army "../army"
import country "../country"
import geo "../geo"
import persona "../persona"
import province "../province"
import religion "../religion"

planet_grid_assign_from_geomap :: proc(pg: ^geo.Planet_Grid, gm: ^geo.Geo_Map, state_alive: []bool) {
    BW :: 64
    BH :: 32
    W  :: 1280
    H  :: 640

    n_cells := len(gm.provinces)
    if n_cells == 0 do return

    b_head := make([]int, BW * BH)
    b_next := make([]int, n_cells)
    defer delete(b_head); defer delete(b_next)
    for &h in b_head do h = -1

    for i in 0 ..< n_cells {
        p := &gm.provinces[i]
        bx := clamp(int(p.map_x) * BW / W, 0, BW - 1)
        by := clamp(int(p.map_y) * BH / H, 0, BH - 1)
        b := by * BW + bx
        b_next[i] = b_head[b]; b_head[b] = i
    }

    for gy in 0 ..< geo.PG_EDGE {
        row := gy * geo.PG_EDGE
        for gx in 0 ..< geo.PG_EDGE {
            idx := row + gx
            if pg.land_mask[idx] <= 0.5 {
                pg.state_id[idx] = geo.NEUTRAL_STATE_ID
                continue
            }
            px_1024 := (f64(gx) + 0.5) * (1024.0 / f64(geo.PG_EDGE))
            py_1024 := (f64(gy) + 0.5) * (1024.0 / f64(geo.PG_EDGE))
            lat_d, lon_d := geo.oct_px_to_lat_lon(px_1024, py_1024)
            p_lat := f32(math.to_radians(lat_d))
            p_lon := f32(math.to_radians(lon_d))

            mx  := clamp(int((lon_d + 180.0) / 360.0 * f64(W)), 0, W - 1)
            my  := clamp(int((90.0 - lat_d) / 180.0 * f64(H)), 0, H - 1)
            bx  := clamp(mx * BW / W, 0, BW - 1)
            cby := clamp(my * BH / H, 0, BH - 1)

            min_d   := f32(1e9)
            nearest := -1
            for dy in max(0, cby - 2) ..= min(BH - 1, cby + 2) {
                for dx in -2 ..= 2 {
                    wx := (bx + dx + BW) % BW
                    cidx := b_head[dy * BW + wx]
                    for cidx != -1 {
                        node := &gm.provinces[cidx]
                        d := geo.great_circle_distance_km(p_lat, p_lon, node.lat_rad, node.lon_rad)
                        if d < min_d { min_d = d; nearest = cidx }
                        cidx = b_next[cidx]
                    }
                }
            }

            if nearest >= 0 {
                s := gm.provinces[nearest].owner
                pg.state_id[idx] = s if (int(s) < len(state_alive) && state_alive[s]) else geo.NEUTRAL_STATE_ID
            } else {
                pg.state_id[idx] = geo.NEUTRAL_STATE_ID
            }
        }
    }
}

// Морские линии и магические ретрансляторы (сухопутные уже построены в province_world_init_from_geo)
build_extra_province_links :: proc(sim: ^Planetary_Sim) {
    gm := &sim.geomap
    pw := &sim.prov
    n  := len(gm.provinces)

    mage_hubs := make([dynamic]u16, 0, 64)
    port_hubs := make([dynamic]u16, 0, 128)
    defer delete(mage_hubs); defer delete(port_hubs)

    for i in 0 ..< n {
        pi := &gm.provinces[i]
        ps := &pw.states[i]
        if .Mage_Enclave in ps.flags do append(&mage_hubs, u16(i))
        if .Coastal in pi.flags && (.Trade_Hub in ps.flags || .Capital in pi.flags) {
            append(&port_hubs, u16(i))
        }
    }

    for a in 0 ..< len(port_hubs) {
        u  := int(port_hubs[a])
        pu := &gm.provinces[u]
        for b in a + 1 ..< len(port_hubs) {
            v  := int(port_hubs[b])
            pv := &gm.provinces[v]
            d_km := geo.great_circle_distance_km(pu.lat_rad, pu.lon_rad, pv.lat_rad, pv.lon_rad)
            if d_km <= 2400.0 {
                province.province_add_edge(pw, u16(u), u16(v), d_km, 0.85, .Sea_Lane)
            }
        }
    }

    for a in 0 ..< len(mage_hubs) {
        u := mage_hubs[a]
        for b in a + 1 ..< len(mage_hubs) {
            v := mage_hubs[b]
            province.province_add_edge(pw, u, v, 100.0, 0.25, .Magic_Relay)
        }
    }
}

// Построение CSR-графа для package army из Geo_Map
build_army_graph_from_geomap :: proc(sim: ^Planetary_Sim) {
    gm := &sim.geomap
    n  := len(gm.provinces)
    offsets := make([]int, n); defer delete(offsets)
    counts  := make([]int, n); defer delete(counts)
    nbrs    := make([dynamic]u16, 0, n * 6); defer delete(nbrs)
    costs   := make([dynamic]f32, 0, n * 6); defer delete(costs)

    for i in 0 ..< n {
        offsets[i] = len(nbrs)
        pi := &gm.provinces[i]
        cnt := 0
        for k in 0 ..< int(pi.num_neighbors) {
            j := int(pi.neighbors[k])
            if j < 0 || j >= n || j == i do continue
            pj := &gm.provinces[j]
            cost := 1.0 + 1.4 * pj.roughness + max(f32(0.0), pj.elev_m - 700.0) / 1400.0
            append(&nbrs, u16(j))
            append(&costs, cost)
            cnt += 1
        }
        counts[i] = cnt
    }
    army.army_set_prov_graph(&sim.aw, offsets, counts, nbrs[:], costs[:])
}

alloc_free_state_slot :: proc(sim: ^Planetary_Sim) -> int {
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do return s
    }
    return -1
}

clear_state_diplo :: proc(sim: ^Planetary_Sim, s: int) {
    for j in 0 ..< geo.MAX_STATES {
        sim.diplo[s][j] = 0; sim.diplo[j][s] = 0
        sim.prov.diplo[s][j] = 0; sim.prov.diplo[j][s] = 0
        army.army_set_war(&sim.aw, u16(s), u16(j), false)
        army.army_set_allied(&sim.aw, u16(s), u16(j), false)
        sim.war_aggressor[s][j] = false; sim.war_aggressor[j][s] = false
        sim.war_days[s][j] = 0; sim.war_days[j][s] = 0
        sim.truce_timer[s][j] = 0; sim.truce_timer[j][s] = 0
        sim.war_front_gains[s][j] = 0; sim.war_front_gains[j][s] = 0
        sim.war_loot_total[s][j] = 0; sim.war_loot_total[j][s] = 0
        sim.war_cap_fallen[s][j] = false; sim.war_cap_fallen[j][s] = false
        sim.war_reason[s][j] = .Border_Dispute; sim.war_reason[j][s] = .Border_Dispute
        sim.affinity[s][j] = 1.0 if j == s else 0.05
        sim.affinity[j][s] = sim.affinity[s][j]
        sim.war_prep_reason[s][j] = .Border_Dispute; sim.war_prep_reason[j][s] = .Border_Dispute
        sim.aid_cooldown[s][j] = 0; sim.aid_cooldown[j][s] = 0
    }
    sim.recovery_until[s] = 0
    country.country_clear_war_prep(&sim.cw, s)
}

sim_add_player_region :: proc(sim: ^Planetary_Sim, host_state: int, seed: u64) -> int {
    if sim.num_regions >= geo.MAX_PLAYER_REGS || !sim.cw.state_alive[host_state] do return -1
    idx := sim.num_regions
    pr  := new(geo.Player_Region)
    geo.player_region_init(pr, sim.world_desc, &sim.cw.state_meta[host_state], seed + u64(idx) * 1009)
    sim.regions[idx] = pr
    sim.num_regions += 1
    return idx
}

@(private)
find_state_commanders :: proc(pw: ^persona.Persona_World, state_id: int) -> (gen_ref, mage_ref: army.Army_Actor_Ref) {
    gen_ref  = army.INVALID_ARMY_ACTOR
    mage_ref = army.INVALID_ARMY_ACTOR
    best_g, best_m := f32(-1.0), f32(-1.0)
    for i in 0 ..< len(pw.actors) {
        p := &pw.actors[i]
        if p.alive != persona.ACTOR_ALIVE || int(p.state_id) != state_id do continue
        if p.role == .General || p.estate == .Military {
            sc := f32(p.competence) + f32(p.exp[persona.Exp_Kind.Military])
            if sc > best_g {
                best_g  = sc
                gen_ref = army.Army_Actor_Ref{idx = u16(i), gen = p.gen}
            }
        } else if p.role == .Archmage || p.estate == .Mages {
            sc := f32(p.competence) + f32(p.exp[persona.Exp_Kind.Arcane])
            if sc > best_m {
                best_m   = sc
                mage_ref = army.Army_Actor_Ref{idx = u16(i), gen = p.gen}
            }
        }
    }
    return
}

sim_init :: proc(
sim: ^Planetary_Sim,
world_desc: ^geo.World_Desc,
seed: u64 = 42,
target_cells: int = geo.DEFAULT_TARGET_CELLS,
num_init_states: int = geo.INITIAL_STATES,
) {
    sim.world_desc = world_desc
    sim.rng = runtime.default_random_generator(&sim.rng_state)
    rand.reset(seed, sim.rng)

    for s in 0 ..< geo.MAX_STATES {
        for j in 0 ..< geo.MAX_STATES {
            sim.affinity[s][j] = 1.0 if s == j else 0.05
        }
        sim.pg_fert_avg[s]   = 1.0
        sim.pg_bandit_avg[s] = 0.05
        sim.pg_mana_avg[s]   = 0.30
    }

    // 1. Гео-карта провинций и сетка климата 512x512
    geo.geo_map_init(
    &sim.geomap, world_desc, sim.rng,
    target_cells, num_init_states,
    sim.cw.state_meta[:], sim.cw.state_alive[:], sim.cw.state_color[:],
    )
    sim.pgrid = new(geo.Planet_Grid)
    geo.planet_grid_init(sim.pgrid, world_desc)
    planet_grid_assign_from_geomap(sim.pgrid, &sim.geomap, sim.cw.state_alive[:])

    // 2. Инициализация провинций прямо из Geo_Map + planet_geo.bin (10 слоёв + L5!)
    n_prov := len(sim.geomap.provinces)
    province.province_world_init_from_geo(&sim.prov, &sim.geomap, world_desc, seed)

    state_provs: [geo.MAX_STATES][dynamic]u16
    defer for s in 0 ..< geo.MAX_STATES do delete(state_provs[s])

    for i in 0 ..< n_prov {
        gp := &sim.geomap.provinces[i]
        s  := int(gp.owner)
        if s >= 0 && s < geo.MAX_STATES && sim.cw.state_alive[s] {
            sim.prov.state_alive[s] = true
            if .Capital in gp.flags {
                sim.state_cap_prov[s] = u16(i)
                inject_at(&state_provs[s], 0, u16(i))
            } else {
                append(&state_provs[s], u16(i))
            }
        }
    }
    build_extra_province_links(sim)

    // 3. Первичная свёртка провинций -> инициализация country
    aggs: [province.MAX_STATES]province.Country_Aggregate
    province.province_reduce_to_states(&sim.prov, &aggs)

    c_aggs: [geo.MAX_STATES]country.Country_Province_Input
    cpi_sum, cpi_cnt := 0.0, 0
    for &ps in sim.prov.states {
        cpi_sum += f64(ps.price[0]) * 0.70 + f64(ps.price[1]) * 0.30
        cpi_cnt += 1
    }
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        a := &aggs[s]
        c_aggs[s] = country.Country_Province_Input{
            alive_provs    = a.alive_provs,
            capital_prov   = sim.state_cap_prov[s],
            population     = a.population,
            land_cap       = a.land_cap,
            garrison       = a.garrison,
            gdp_nominal    = a.gdp_nominal,
            m_circ         = a.m_circ,
            m_hoard        = a.m_hoard,
            local_treasury = a.local_treasury,
            mean_unrest    = a.mean_unrest,
            mean_crime     = a.mean_crime,
            mean_w_real    = a.mean_w_real,
            mean_trust     = a.mean_trust,
            mean_tech      = a.mean_tech,
            mean_magic     = a.mean_magic,
            rebel_pressure = a.rebel_pressure,
            mana_avg       = max(0.05, a.mana_avg),
        }
    }
    sim.world_coupled = country.country_world_init_all(
    &sim.cw, c_aggs[:], world_desc, seed, cpi_sum / f64(max(1, cpi_cnt)),
    )

    // 4. Инициализация религий и Богов (привязка строев -> вер -> провинций)
    religion.religion_world_init(&sim.rw, n_prov, seed)
    govs: [geo.MAX_STATES]geo.Government_Type
    for s in 0 ..< geo.MAX_STATES do govs[s] = sim.cw.apparatus[s].gov_type
    religion.religion_init_pantheon_defaults(&sim.rw, govs[:])
    for i in 0 ..< n_prov {
        s := int(sim.prov.states[i].owner_state_id)
        if s >= 0 && s < geo.MAX_STATES && sim.cw.state_alive[s] {
            rel := sim.rw.state_in[s].state_religion
            sim.prov.states[i].religion_id  = rel
            sim.prov.states[i].minority_rel = rel
        }
    }

    // 5. Инициализация persona (топ 1-к-100k) и army (физические корпуса на графе)
    persona.persona_world_init(&sim.pers, max(2048, n_prov * 2), n_prov)
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        gov := persona.Gov_Kind(int(sim.cw.apparatus[s].gov_type))
        persona.persona_init_country(&sim.pers, s, gov, state_provs[s][:], seed)
    }

    army.army_world_init(&sim.aw, n_prov, max(128, num_init_states * 4), seed)
    build_army_graph_from_geomap(sim)
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        cap := sim.state_cap_prov[s]
        gen_ref, mage_ref := find_state_commanders(&sim.pers, s)
        pop_s := max(10.0, aggs[s].population)
        lev := pop_s * 0.025
        reg := pop_s * 0.015
        kni := pop_s * 0.004
        sg  := pop_s * 0.002
        bmg := sim.cw.archmages[s] * 0.5
        _ = army.army_spawn(&sim.aw, u16(s), cap, lev, reg, kni, sg, 0.0, bmg, gen_ref, mage_ref, false)
    }

    // 6. Начальные отношения и базовая точка сохранения денег планеты
    for s in 0 ..< geo.MAX_STATES {
        if !sim.cw.state_alive[s] do continue
        for nb in 0 ..< geo.MAX_STATES {
            if nb > s && sim.cw.state_alive[nb] && abs(sim.affinity[s][nb] - 0.05) < 1e-6 {
                aff := -0.35 + rand.float64(sim.rng) * 0.70
                sim.affinity[s][nb] = aff
                sim.affinity[nb][s] = aff
            }
        }
    }
    if num_init_states >= 14 {
        set_aff :: proc(sim: ^Planetary_Sim, a, b: int, val: f64) {
            sim.affinity[a][b] = val; sim.affinity[b][a] = val
        }
        set_aff(sim, 3, 13, -0.45); set_aff(sim, 12, 3, -0.35); set_aff(sim, 12, 8, -0.30)
        set_aff(sim, 5,  4, -0.40); set_aff(sim,  5, 2, -0.25); set_aff(sim,  1, 4, -0.35)
        set_aff(sim, 1,  0, -0.20); set_aff(sim,  8, 9,  0.72); set_aff(sim,  7, 8,  0.68)
        set_aff(sim, 9,  0,  0.55); set_aff(sim,  4, 6,  0.50)
    }

    sim_add_player_region(sim, 0, seed)
    if num_init_states > 9 do sim_add_player_region(sim, 9, seed)

    // Фиксируем эталонную начальную денежную массу всех модулей (для 0.0 cons_err)
    treas_init := 0.0
    for s in 0 ..< geo.MAX_STATES do if sim.cw.state_alive[s] do treas_init += sim.cw.treasury[s]
    sim.total_m_initial = province.province_compute_money_total(&sim.prov) +
    treas_init +
    persona.persona_compute_wealth_total(&sim.pers)
}

sim_destroy :: proc(sim: ^Planetary_Sim) {
    if sim.pgrid != nil {
        free(sim.pgrid)
        sim.pgrid = nil
    }
    for i in 0 ..< sim.num_regions {
        if sim.regions[i] != nil {
            free(sim.regions[i])
            sim.regions[i] = nil
        }
    }
    geo.geo_map_destroy(&sim.geomap)
    province.province_world_destroy(&sim.prov)
    country.country_world_destroy(&sim.cw)
    persona.persona_world_destroy(&sim.pers)
    army.army_world_destroy(&sim.aw)
    religion.religion_world_destroy(&sim.rw)
    delete(sim.day_events)
    delete(sim.day_snaps)
}