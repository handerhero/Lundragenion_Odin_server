package province

import "core:math"
import geo "../geo"

rng_next_u64 :: #force_inline proc(state: ^u64) -> u64 {
    x := state^
    if x == 0 do x = 0x9E3779B97F4A7C15
    x ~= x << 13
    x ~= x >> 7
    x ~= x << 17
    state^ = x
    return x
}

rng_f32 :: #force_inline proc(state: ^u64) -> f32 {
    return f32(rng_next_u64(state) >> 40) * (1.0 / 16777216.0)
}

// Заполнение потенциала и огромных резервов провинции из реальных карт geoologial (или климата, если карты не заданы)
province_bind_geology :: proc(p: ^Province_State, env: ^Env_Input) {
    r := &p.rng_state
    noise :: #force_inline proc(s: ^u64, lo, hi: f32) -> f32 {
        return lo + rng_f32(s) * (hi - lo)
    }

    temp_suit  := f32(math.exp(-math.pow(f64((env.temp_c - 15.0) / 16.0), 2.0)))
    moist_suit := clamp((env.humidity + env.river_irrig - 0.05) / 0.85, 0.08, 1.35)
    flatness   := clamp(1.0 - 0.70 * env.roughness, 0.20, 1.0)
    soil_fac   := env.soil_fert if env.soil_fert > 0.01 else moist_suit

    // 0: Food
    p.res_potential[Good_Kind.Food] = clamp(
    (temp_suit * (0.55 * moist_suit + 0.45 * soil_fac) * flatness * 1.15) + (0.28 if env.coastal else 0.0) + noise(r, 0.0, 0.12),
    0.15, 1.85,
    )
    // 1: Metal (железо + медь из planet_geo.bin)
    metal_layer := env.iron_rich * 0.65 + env.copper_rich * 0.45
    if metal_layer <= 0.01 do metal_layer = env.tectonic * 0.90
    p.res_potential[Good_Kind.Metal] = clamp(
    0.12 + 1.15 * metal_layer + 0.30 * clamp(env.elev_m / 1800.0, 0.0, 1.0) + noise(r, 0.0, 0.15),
    0.08, 1.90,
    )
    // 2: Reagents (травы, карст, сера, токсичные газы)
    p.res_potential[Good_Kind.Reagents] = clamp(
    0.10 + 0.55 * env.karst + 0.35 * env.toxic_gas + 0.25 * (1.0 - abs(env.humidity - 0.55)) + noise(r, 0.0, 0.15),
    0.06, 1.60,
    )
    // 3: Timber
    tree_clim := clamp(1.0 - max(f32(0.0), env.elev_m - 1200.0) / 1500.0, 0.05, 1.0)
    p.res_potential[Good_Kind.Timber] = clamp(
    (0.95 * env.humidity * tree_clim) + noise(r, 0.0, 0.15),
    0.05, 1.65,
    )
    // 4: Fuel_Coal (уголь + нефть + геотермаль)
    fuel_layer := env.coal_rich * 0.65 + env.oil_rich * 0.45 + env.geothermal * 0.35
    if fuel_layer <= 0.01 do fuel_layer = 0.55 * env.karst + 0.35 * env.sediment
    p.res_potential[Good_Kind.Fuel_Coal] = clamp(0.08 + 1.10 * fuel_layer + noise(r, 0.0, 0.15), 0.05, 1.75)

    // 5: Luxury
    lat_trop := clamp(1.0 - abs(env.lat_deg) / 65.0, 0.1, 1.0)
    p.res_potential[Good_Kind.Luxury] = clamp(
    0.05 + 0.40 * lat_trop * (0.5 + 0.5 * env.tectonic) + 0.25 * env.gold_rich + (0.18 if env.coastal else 0.0) + noise(r, 0.0, 0.20),
    0.03, 1.45,
    )
    // 6: Mana_Crystal (лей-линии, магматизм и урановые кратеры)
    p.res_potential[Good_Kind.Mana_Crystal] = clamp(
    0.02 + 1.10 * env.mana_field + 0.35 * env.magmatism + 0.40 * env.uranium_rich + noise(r, 0.0, 0.10),
    0.02, 1.85,
    )
    // 7: Livestock
    p.res_potential[Good_Kind.Livestock] = clamp(
    0.15 + 0.85 * flatness * clamp(1.0 - abs(env.humidity - 0.45), 0.2, 1.0) + noise(r, 0.0, 0.15),
    0.10, 1.50,
    )
    // 8: Gold_Bullion
    gold_l := env.gold_rich if env.gold_rich > 0.01 else max(f32(0.0), env.tectonic - 0.45)
    p.res_potential[Good_Kind.Gold_Bullion] = clamp(0.01 + 1.35 * gold_l + noise(r, 0.0, 0.12), 0.01, 1.65)

    // 9: Sulfur_Powder
    sulf_l := env.sulfur_rich if env.sulfur_rich > 0.01 else (0.5 * env.magmatism + 0.3 * env.tectonic)
    p.res_potential[Good_Kind.Sulfur_Powder] = clamp(0.02 + 1.25 * sulf_l + noise(r, 0.0, 0.12), 0.02, 1.70)

    // Огромные геологические резервы провинции (масштаб под ~100 000 км²):
    // 5% верхнего слоя при активной разработке вычерпывается за десятки лет, а не за месяцы.
    area_scale := max(f32(10_000.0), p.area_km2) / 1000.0 // ~50..300 для больших провинций
    for g in 0 ..< GOODS_COUNT {
        p.res_total_cap[g] = area_scale * p.res_potential[g] * 180.0
        p.res_extracted[g] = 0.0
    }
}

province_init :: proc(p: ^Province_State, id, owner_id: u16, env: ^Env_Input, seed: u64, area_km2 := f32(80_000.0)) {
    p^ = {}
    p.id             = id
    p.owner_state_id = owner_id
    p.occupier_id    = -1
    p.culture_id     = owner_id
    p.minority_culture = owner_id
    p.religion_id    = owner_id
    p.minority_rel   = owner_id
    p.rng_state      = seed ~ (u64(id + 1) * 0xBF58476D1CE4E5B9)
    p.biome          = env.biome
    p.area_km2       = max(2_000.0, area_km2)
    p.fort_integrity = 1.0
    p.center_proj    = 0.85

    if env.coastal do p.flags += {.Coastal}
    if env.roughness > 0.65 && env.elev_m > 900.0 do p.flags += {.Mountain_Pass}

    province_bind_geology(p, env)

    base_dev := clamp(0.35 + 0.30 * p.res_potential[Good_Kind.Food] + (0.18 if env.coastal else 0.0), 0.18, 0.95)
    p.dev_level      = u16(base_dev * f32(FIXED_ONE))
    p.tech_progress  = u16(clamp(base_dev * 0.90 + rng_f32(&p.rng_state) * 0.18, 0.15, 0.95) * f32(FIXED_ONE))
    p.magic_progress = u16(clamp(0.10 + 0.70 * env.mana_field + rng_f32(&p.rng_state) * 0.20, 0.05, 1.15) * f32(FIXED_ONE))
    p.literacy       = u16(clamp(base_dev * 0.75 + 0.15 * f32(p.magic_progress) / f32(FIXED_ONE), 0.10, 0.95) * f32(FIXED_ONE))
    p.censorship     = u16((u32(FIXED_ONE) * 15) / 100)

    p.infra[Infra_Kind.Roads]       = u16(clamp(base_dev * (1.0 - 0.35 * env.roughness), 0.10, 0.95) * f32(FIXED_ONE))
    p.infra[Infra_Kind.Ports]       = u16((0.55 * base_dev if env.coastal else 0.0) * f32(FIXED_ONE))
    p.infra[Infra_Kind.Granaries]   = u16(0.35 * base_dev * f32(FIXED_ONE))
    p.infra[Infra_Kind.Academies]   = u16(0.25 * base_dev * f32(FIXED_ONE))
    p.infra[Infra_Kind.Mage_Towers] = u16(max(f32(0.0), f32(p.magic_progress) / f32(FIXED_ONE) - 0.45) * f32(FIXED_ONE))
    p.infra[Infra_Kind.Forts]       = u16((0.45 if env.roughness > 0.55 else 0.18) * f32(FIXED_ONE))

    if f32(p.magic_progress) / f32(FIXED_ONE) > 0.75 do p.flags += {.Mage_Enclave}
    if env.coastal && base_dev > 0.65 do p.flags += {.Trade_Hub}

    tech_f := f32(p.tech_progress) / f32(FIXED_ONE)
    mag_f  := f32(p.magic_progress) / f32(FIXED_ONE)
    for g in 0 ..< GOODS_COUNT {
        disc: f32
        switch Good_Kind(g) {
        case .Food, .Timber, .Livestock:       disc = clamp(0.85 + 0.15 * tech_f, 0.75, 1.0)
        case .Metal, .Reagents, .Gold_Bullion: disc = clamp(0.45 + 0.55 * tech_f, 0.30, 1.0)
        case .Fuel_Coal, .Luxury, .Sulfur_Powder: disc = clamp(0.20 + 0.75 * tech_f, 0.12, 1.0)
        case .Mana_Crystal:                    disc = clamp(0.15 + 0.85 * mag_f,  0.08, 1.0)
        }
        p.res_discovered[g] = u16(disc * f32(FIXED_ONE))
    }

    p.land_cap     = clamp(p.res_potential[Good_Kind.Food] * 18.0, 1.5, 36.0)
    p.population   = clamp(p.land_cap * 0.68, 1.0, 26.0)
    p.garrison     = p.population * 0.05
    p.k_tools      = f64(p.population) * 1.0
    p.control      = 1.0
    p.supply_ratio = 1.0
    p.coin_trust   = 0.92
    p.unrest       = 0.05
    p.crime        = 0.05
    p.w_real_local = 1.0
    p.value_score  = base_dev

    m_tot            := f64(p.population) * (12.0 + 22.0 * f64(base_dev))
    p.m_circ          = m_tot * 0.80
    p.m_hoard         = m_tot * 0.20
    p.local_treasury  = f64(p.population) * 2.5

    m_eff0 := p.m_circ * (0.45 + 0.55 * f64(p.coin_trust))
    pop_k0 := f64(p.population)
    for g in 0 ..< GOODS_COUNT {
        if g == int(Good_Kind.Food) {
            p.prod_base[g] = 0.285
            p.stock[g]     = p.population * 6.5
        } else if g == int(Good_Kind.Metal) {
            p.prod_base[g] = 0.28
            p.stock[g]     = p.population * 1.4
        } else {
            p.prod_base[g] = 0.15
            p.stock[g]     = p.population * 0.75
        }
        w_g := 0.50 if g == 0 else (0.15 if g == 1 else 0.042)
        p.price[g] = f32(clamp((0.20 * m_eff0 * w_g) / (f64(p.stock[g]) + pop_k0 * 0.35), 0.05, 1e4))
    }

    sh: [STRATA_COUNT]f32
    sh[Stratum_Kind.Crown_Admin]   = 0.04 + 0.04 * base_dev
    sh[Stratum_Kind.High_Nobility] = 0.04 + 0.04 * (1.0 - base_dev)
    sh[Stratum_Kind.Clergy]        = 0.05
    sh[Stratum_Kind.Merchants]     = 0.06 + (0.12 if env.coastal else 0.02) + 0.08 * base_dev
    sh[Stratum_Kind.Military]      = 0.05 + (0.04 if env.roughness > 0.55 else 0.0)
    sh[Stratum_Kind.Mages]         = 0.01 + 0.08 * mag_f
    sh[Stratum_Kind.Peasantry]     = 0.60
    sum_sh := f32(0.0)
    for s in 0 ..< STRATA_COUNT do sum_sh += sh[s]
    for s in 0 ..< STRATA_COUNT {
        p.strata[s] = Stratum_State{
            pop_share    = sh[s] / sum_sh,
            wealth_share = sh[s] / sum_sh,
            satisfaction = 0.76,
            radicalism   = 0.04,
            progress     = p.tech_progress if Stratum_Kind(s) != .Mages else p.magic_progress,
        }
    }
}

province_world_init :: proc(pw: ^Province_World, num_provinces: int) {
    pw.states  = make([]Province_State, num_provinces)
    pw.envs    = make([]Env_Input, num_provinces)
    pw.ext_in  = make([]Prov_External_Input, num_provinces)
    pw.ext_out = make([]Prov_External_Output, num_provinces)
    pw.adj     = make([][dynamic]u32, num_provinces)
    for b in 0 ..< NEWS_WHEEL_SLOTS {
        pw.news.buckets[b] = make([dynamic]News_Hop, 0, 64)
    }
    for i in 0 ..< MAX_ACTIVE_NEWS {
        pw.news.events[i].best_rel = make([]u8, num_provinces)
    }
}

// Прямая инициализация Province_World из готовой географии Geo_Map и planet_geo.bin
province_world_init_from_geo :: proc(pw: ^Province_World, gm: ^geo.Geo_Map, desc: ^geo.World_Desc, seed: u64) {
    n := len(gm.provinces)
    province_world_init(pw, n)

    for i in 0 ..< n {
        gn := &gm.provinces[i]
        lat_d := math.to_degrees(f64(gn.lat_rad))
        lon_d := math.to_degrees(f64(gn.lon_rad))
        ts := geo.sample_terrain_at_lat_lon(desc, lat_d, lon_d)

        biome := Biome_Kind.Plains
        if abs(lat_d) > 58.0 do biome = .Tundra
        else if gn.elev_m > 1100.0 || gn.roughness > 0.60 do biome = .Mountain
        else if .Coastal in gn.flags do biome = .Coast
        else if gn.humidity < 0.34 do biome = .Desert
        else if gn.humidity > 0.66 do biome = .Forest

        // Доп. слои planet_geo.bin (Sulfur, Uranium, Geothermal, Toxic_Gas) при наличии
        sulf, uran, geoth, toxic: f32
        if desc != nil && desc.geo_data != nil {
            gd := desc.geo_data
            px, py := geo.lat_lon_to_oct_px(lat_d, lon_d)
            x3 := clamp(int(math.round(px * 0.5)), 0, geo.GEO_L3_EDGE - 1)
            y3 := clamp(int(math.round(py * 0.5)), 0, geo.GEO_L3_EDGE - 1)
            i3 := y3 * geo.GEO_L3_EDGE + x3
            sulf  = f32(gd.provinces[int(geo.World_Layer_Kind.Sulfur_Vent)][i3]) / 255.0
            uran  = f32(gd.provinces[int(geo.World_Layer_Kind.Uranium_Crater)][i3]) / 255.0
            geoth = f32(gd.provinces[int(geo.World_Layer_Kind.Geothermal)][i3]) / 255.0
            toxic = f32(gd.provinces[int(geo.World_Layer_Kind.Toxic_Gas)][i3]) / 255.0
        }

        pw.envs[i] = Env_Input{
            elev_m       = gn.elev_m,
            roughness    = gn.roughness,
            tectonic     = gn.tectonic,
            humidity     = gn.humidity,
            karst        = gn.karst,
            lat_deg      = f32(lat_d),
            temp_c       = f32(15.0 - 0.4 * abs(lat_d) - f64(0.006 * max(0.0, gn.elev_m))),
            rain_mult    = 1.0,
            mana_field   = max(gn.mana_index, ts.mana_ley),
            magmatism    = gn.magmatism,
            sediment     = gn.sediment,
            soil_fert    = gn.soil_fertility,
            iron_rich    = ts.iron,
            copper_rich  = ts.copper,
            gold_rich    = ts.gold,
            coal_rich    = ts.coal,
            oil_rich     = ts.oil,
            sulfur_rich  = sulf,
            uranium_rich = uran,
            geothermal   = geoth,
            toxic_gas    = toxic,
            coastal      = (.Coastal in gn.flags),
            biome        = biome,
        }

        province_init(&pw.states[i], u16(i), u16(gn.owner), &pw.envs[i], seed, gn.area_km2)
        pw.states[i].population = gn.population
        pw.states[i].land_cap   = gn.land_cap
        pw.states[i].garrison   = gn.garrison
        if .Capital in gn.flags   do pw.states[i].flags += {.Capital}
        if .Fortified in gn.flags do pw.states[i].flags += {.Fortified}
        if gn.fort_level > 0.5 {
            pw.states[i].infra[Infra_Kind.Forts] = u16(clamp(gn.fort_level * 0.35, 0.2, 1.5) * f32(FIXED_ONE))
        }
    }

    // Построение рёбер смежности без дубликатов
    for i in 0 ..< n {
        gn := &gm.provinces[i]
        for k in 0 ..< int(gn.num_neighbors) {
            nb := int(gn.neighbors[k])
            if nb <= i || nb >= n do continue
            p_nb := &gm.provinces[nb]
            dkm := geo.great_circle_distance_km(gn.lat_rad, gn.lon_rad, p_nb.lat_rad, p_nb.lon_rad)
            kind := Edge_Kind.Mountain_Pass if (.Mountain_Pass in gn.flags || .Mountain_Pass in p_nb.flags) else Edge_Kind.Land
            province_add_edge(pw, u16(i), u16(nb), dkm, 1.0, kind)
        }
    }

    pw.m_initial = province_compute_money_total(pw)
}

province_world_destroy :: proc(pw: ^Province_World) {
    for &a in pw.adj do delete(a)
    delete(pw.adj)
    delete(pw.edges)
    for b in 0 ..< NEWS_WHEEL_SLOTS do delete(pw.news.buckets[b])
    for i in 0 ..< MAX_ACTIVE_NEWS do delete(pw.news.events[i].best_rel)
    delete(pw.states)
    delete(pw.envs)
    delete(pw.ext_in)
    delete(pw.ext_out)
}

province_add_edge :: proc(pw: ^Province_World, u, v: u16, dist_km, base_cap: f32, kind: Edge_Kind) {
    if int(u) >= len(pw.states) || int(v) >= len(pw.states) || u == v do return
    eidx := u32(len(pw.edges))
    append(&pw.edges, Province_Edge{
        u = u, v = v, dist_km = max(10.0, dist_km),
        base_cap = base_cap, integrity = 1.0, kind = kind, active = true,
    })
    append(&pw.adj[u], eidx)
    append(&pw.adj[v], eidx)
}

province_transfer_ownership :: proc(p: ^Province_State, new_owner: u16, is_peaceful: bool) {
    p.owner_state_id = new_owner
    p.occupier_id    = -1
    p.control        = 0.85 if is_peaceful else 0.55
    p.separatism     = 0.15 if p.culture_id == new_owner else 0.55
}

province_compute_money_total :: proc(pw: ^Province_World) -> f64 {
    tot := 0.0
    for &p in pw.states {
        tot += p.m_circ + p.m_hoard + p.local_treasury
    }
    return tot
}