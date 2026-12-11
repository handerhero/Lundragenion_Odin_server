package geo

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/rand"
import "core:simd"

// --- Координатные преобразования и сэмплирование мира ---

oct_px_to_lat_lon :: proc(px, py: f64) -> (lat, lon: f64) {
    u := (px + 0.5) / 1024.0 * 2.0 - 1.0
    v := (py + 0.5) / 1024.0 * 2.0 - 1.0
    z := 1.0 - abs(u) - abs(v)
    x, y := u, v
    if z < 0.0 {
        xn := (1.0 - abs(y)) * (1.0 if x >= 0.0 else -1.0)
        yn := (1.0 - abs(x)) * (1.0 if y >= 0.0 else -1.0)
        x, y = xn, yn
    }
    norm := math.sqrt(x * x + y * y + z * z)
    lat = math.to_degrees(math.asin(clamp(z / norm, -1.0, 1.0)))
    lon = math.to_degrees(math.atan2(y / norm, x / norm))
    return
}

lat_lon_to_oct_px :: proc(lat_deg, lon_deg: f64) -> (px, py: f64) {
    lat_r := math.to_radians(lat_deg)
    lon_r := math.to_radians(lon_deg)
    x := math.cos(lat_r) * math.cos(lon_r)
    y := math.cos(lat_r) * math.sin(lon_r)
    z := math.sin(lat_r)
    l1 := abs(x) + abs(y) + abs(z)
    if l1 < 1e-9 do l1 = 1.0
    ox, oy, oz := x / l1, y / l1, z / l1
    u, v: f64
    if oz >= 0.0 { u, v = ox, oy } else {
        u = (1.0 - abs(oy)) * (1.0 if ox >= 0.0 else -1.0)
        v = (1.0 - abs(ox)) * (1.0 if oy >= 0.0 else -1.0)
    }
    px = (u + 1.0) * 0.5 * 1024.0 - 0.5
    py = (v + 1.0) * 0.5 * 1024.0 - 0.5
    return
}

px_to_world_xz :: proc(px, py: f64) -> (wx, wz: f64) {
    sx := clamp(px * 4.0, 0.0, f64(SEGMENTS_PER_EDGE - 1))
    sz := clamp(py * 4.0, 0.0, f64(SEGMENTS_PER_EDGE - 1))
    wx = (sx + 0.5) * f64(WORLD_SEGMENT_EDGE) - f64(OCTA_HALF_EDGE)
    wz = (sz + 0.5) * f64(WORLD_SEGMENT_EDGE) - f64(OCTA_HALF_EDGE)
    return
}

great_circle_distance_km :: proc(lat1, lon1, lat2, lon2: f32) -> f32 {
    dlat := lat2 - lat1
    dlon := lon2 - lon1
    a := math.sin(dlat * 0.5) * math.sin(dlat * 0.5) +
    math.cos(lat1) * math.cos(lat2) * math.sin(dlon * 0.5) * math.sin(dlon * 0.5)
    c := 2.0 * math.asin(math.sqrt(clamp(a, 0.0, 1.0)))
    return PLANET_RADIUS_KM * c
}

sample_terrain_at_lat_lon :: proc(desc: ^World_Desc, lat_deg, lon_deg: f64) -> Terrain_Cell_Sample {
// 1. Новый формат planet_geo.bin (L1..L4)
    if desc != nil && desc.geo_data != nil && len(desc.geo_data.elev) == GEO_L1_COUNT {
        gd := desc.geo_data
        px, py := lat_lon_to_oct_px(lat_deg, lon_deg)

        x1 := clamp(int(math.round(px * 2.0)),  0, GEO_L1_EDGE - 1)
        y1 := clamp(int(math.round(py * 2.0)),  0, GEO_L1_EDGE - 1)
        x2 := clamp(int(math.round(px)),        0, GEO_L2_EDGE - 1)
        y2 := clamp(int(math.round(py)),        0, GEO_L2_EDGE - 1)
        x3 := clamp(int(math.round(px * 0.5)),  0, GEO_L3_EDGE - 1)
        y3 := clamp(int(math.round(py * 0.5)),  0, GEO_L3_EDGE - 1)
        x4 := clamp(int(math.round(px * 0.25)), 0, GEO_L4_EDGE - 1)
        y4 := clamp(int(math.round(py * 0.25)), 0, GEO_L4_EDGE - 1)

        i1 := y1 * GEO_L1_EDGE + x1
        i2 := y2 * GEO_L2_EDGE + x2
        i3 := y3 * GEO_L3_EDGE + x3
        i4 := y4 * GEO_L4_EDGE + x4

        return Terrain_Cell_Sample{
            elev_m         = geo_elev_decode(gd.elev[i1]),
            tectonic       = f32(gd.tectonic[i1])       / 255.0,
            roughness      = f32(gd.roughness[i2])      / 255.0,
            magmatism      = f32(gd.magmatism[i2])      / 255.0,
            sediment       = f32(gd.sediment[i2])       / 255.0,
            metamorph      = f32(gd.metamorph[i2])      / 255.0,
            crust_age      = f32(gd.crust_age[i2])      / 255.0,
            soil_fertility = f32(gd.soil_fertility[i3]) / 255.0,
            coastal        = gd.ocean_fetch[i3] >= RIVER_MIN_SEA_FETCH,
            humidity       = f32(gd.humidity[i4])       / 255.0,
            karst          = f32(gd.karst[i4])          / 255.0,
            iron           = f32(gd.provinces[int(World_Layer_Kind.Iron_Province)][i3]) / 255.0,
            coal           = f32(gd.provinces[int(World_Layer_Kind.Coal_Basin)][i3])    / 255.0,
            copper         = f32(gd.provinces[int(World_Layer_Kind.Copper_Belt)][i3])   / 255.0,
            gold           = f32(gd.provinces[int(World_Layer_Kind.Gold_Belt)][i3])     / 255.0,
            oil            = f32(gd.provinces[int(World_Layer_Kind.Oil_Trap)][i3])      / 255.0,
            mana_ley       = f32(gd.provinces[int(World_Layer_Kind.Mana_Ley)][i3])      / 255.0,
        }
    }

    // 2. Fallback на старый segments.bin
    if desc != nil && desc.segments != nil && len(desc.segments.data) == SEGMENT_COUNT {
        px, py := lat_lon_to_oct_px(lat_deg, lon_deg)
        sx := clamp(int(math.round(px * 4.0)), 0, SEGMENTS_PER_EDGE - 1)
        sz := clamp(int(math.round(py * 4.0)), 0, SEGMENTS_PER_EDGE - 1)
        sd := desc.segments.data[sz * SEGMENTS_PER_EDGE + sx]
        dec := desc.elev_decode
        if dec == nil do dec = elev_decode_default
        el := dec(sd.elevation)
        tc := f32(sd.tectonic_stress) / 255.0
        hm := f32(sd.humidity) / 255.0
        rg := f32(sd.roughness) / 255.0
        return Terrain_Cell_Sample{
            elev_m         = el,
            roughness      = rg,
            tectonic       = tc,
            humidity       = hm,
            karst          = f32(sd.karst_activity) / 255.0,
            coastal        = sd.ocean_fetch >= RIVER_MIN_SEA_FETCH,
            magmatism      = tc * 0.5,
            sediment       = clamp(1.0 - rg, 0.0, 1.0) * 0.5,
            soil_fertility = clamp(0.4 + 0.5 * hm, 0.1, 1.0),
            iron           = tc,
            coal           = hm * (1.0 - tc),
            copper         = tc,
            gold           = max(f32(0.0), tc - 0.25),
            mana_ley       = tc,
        }
    }

    // 3. Процедурный fallback
    lr := math.to_radians(lat_deg)
    lo := math.to_radians(lon_deg)
    el := f32(190.0 + 480.0 * math.sin(2.5 * lo) * math.cos(1.8 * lr) + 280.0 * math.cos(3.6 * lr + 1.4 * lo))
    rg := clamp(f32(0.20 + 0.35 * abs(math.sin(3.0 * lo + lr))), 0.05, 0.90)
    tc := clamp(f32(0.18 + 0.40 * max(0.0, math.cos(2.0 * lo - lr))), 0.05, 0.95)
    hm := clamp(f32(0.55 + 0.30 * math.cos(lr * 2.0)), 0.15, 0.95)
    return Terrain_Cell_Sample{
        elev_m         = el,
        roughness      = rg,
        tectonic       = tc,
        humidity       = hm,
        karst          = clamp(f32(0.15 + 0.25 * max(0.0, math.sin(4.0 * lr))), 0.02, 0.70),
        coastal        = el >= 0.0 && el < 140.0,
        magmatism      = tc * 0.5,
        sediment       = clamp(1.0 - rg, 0.0, 1.0) * 0.5,
        soil_fertility = clamp(0.4 + 0.5 * hm, 0.1, 1.0),
        iron           = tc,
        coal           = hm * 0.5,
        copper         = tc * 0.8,
        gold           = max(f32(0.0), tc - 0.3),
        mana_ley       = tc,
    }
}

sample_elevation_at_lat_lon :: proc(desc: ^World_Desc, lat_deg, lon_deg: f64) -> f32 {
    if desc != nil && desc.geo_data != nil && len(desc.geo_data.elev) == GEO_L1_COUNT {
        px, py := lat_lon_to_oct_px(lat_deg, lon_deg)
        x1 := clamp(int(math.round(px * 2.0)), 0, GEO_L1_EDGE - 1)
        y1 := clamp(int(math.round(py * 2.0)), 0, GEO_L1_EDGE - 1)
        return geo_elev_decode(desc.geo_data.elev[y1 * GEO_L1_EDGE + x1])
    }
    return sample_terrain_at_lat_lon(desc, lat_deg, lon_deg).elev_m
}

sample_state_geography :: proc(desc: ^World_Desc, px, py: int) -> State_Geo_Sample {
    out: State_Geo_Sample
    if desc == nil do return out

    has_geo := desc.geo_data != nil && len(desc.geo_data.elev) == GEO_L1_COUNT
    has_seg := !has_geo && desc.segments != nil && len(desc.segments.data) == SEGMENT_COUNT
    if !has_geo && !has_seg do return out

    sum_elev, sum_rough, sum_tect, sum_humid, sum_karst, sum_td: f64
    sum_mag, sum_sed, sum_meta, sum_age, sum_fert, sum_metal, sum_fuel, sum_mana: f64
    max_fetch: u8 = 0
    land_cnt, total_cnt := 0, 0

    if has_geo {
        gd := desc.geo_data
        cx1 := clamp(px * 2, 0, GEO_L1_EDGE - 1)
        cz1 := clamp(py * 2, 0, GEO_L1_EDGE - 1)
        R1 :: 6 // радиус 6 ячеек L1 == 12 сегментов на 4096

        for dz in -R1 ..= R1 {
            z1 := clamp(cz1 + dz, 0, GEO_L1_EDGE - 1)
            z2 := clamp(z1 / 2,  0, GEO_L2_EDGE - 1)
            z3 := clamp(z1 / 4,  0, GEO_L3_EDGE - 1)
            z4 := clamp(z1 / 8,  0, GEO_L4_EDGE - 1)
            for dx in -R1 ..= R1 {
                x1 := clamp(cx1 + dx, 0, GEO_L1_EDGE - 1)
                x2 := clamp(x1 / 2,  0, GEO_L2_EDGE - 1)
                x3 := clamp(x1 / 4,  0, GEO_L3_EDGE - 1)
                x4 := clamp(x1 / 8,  0, GEO_L4_EDGE - 1)

                i1 := z1 * GEO_L1_EDGE + x1
                i2 := z2 * GEO_L2_EDGE + x2
                i3 := z3 * GEO_L3_EDGE + x3
                i4 := z4 * GEO_L4_EDGE + x4

                elev := f64(geo_elev_decode(gd.elev[i1]))
                total_cnt += 1
                if gd.ocean_fetch[i3] > max_fetch do max_fetch = gd.ocean_fetch[i3]
                sum_td    += f64(gd.temp_delta[i4]) * 0.25
                sum_humid += f64(gd.humidity[i4])   / 255.0

                if elev >= 0.0 {
                    land_cnt  += 1
                    sum_elev  += elev
                    sum_rough += f64(gd.roughness[i2])      / 255.0
                    sum_tect  += f64(gd.tectonic[i1])       / 255.0
                    sum_karst += f64(gd.karst[i4])          / 255.0
                    sum_mag   += f64(gd.magmatism[i2])      / 255.0
                    sum_sed   += f64(gd.sediment[i2])       / 255.0
                    sum_meta  += f64(gd.metamorph[i2])      / 255.0
                    sum_age   += f64(gd.crust_age[i2])      / 255.0
                    sum_fert  += f64(gd.soil_fertility[i3]) / 255.0

                    ir := f64(gd.provinces[int(World_Layer_Kind.Iron_Province)][i3]) / 255.0
                    cp := f64(gd.provinces[int(World_Layer_Kind.Copper_Belt)][i3])   / 255.0
                    gd_v := f64(gd.provinces[int(World_Layer_Kind.Gold_Belt)][i3])   / 255.0
                    cl := f64(gd.provinces[int(World_Layer_Kind.Coal_Basin)][i3])    / 255.0
                    ol := f64(gd.provinces[int(World_Layer_Kind.Oil_Trap)][i3])      / 255.0
                    ml := f64(gd.provinces[int(World_Layer_Kind.Mana_Ley)][i3])      / 255.0

                    sum_metal += ir * 0.45 + cp * 0.30 + gd_v * 0.35
                    sum_fuel  += cl * 0.55 + ol * 0.45
                    sum_mana  += ml
                }
            }
        }
    } else {
        dec := desc.elev_decode
        if dec == nil do dec = elev_decode_default
        cx := clamp(px * 4, 0, SEGMENTS_PER_EDGE - 1)
        cz := clamp(py * 4, 0, SEGMENTS_PER_EDGE - 1)
        R :: 12

        for dz in -R ..= R {
            sz := clamp(cz + dz, 0, SEGMENTS_PER_EDGE - 1)
            row := sz * SEGMENTS_PER_EDGE
            for dx in -R ..= R {
                sx := clamp(cx + dx, 0, SEGMENTS_PER_EDGE - 1)
                sd := desc.segments.data[row + sx]
                elev := f64(dec(sd.elevation))
                total_cnt += 1
                if sd.ocean_fetch > max_fetch do max_fetch = sd.ocean_fetch
                sum_td    += f64(sd.temperature_delta) * 0.25
                sum_humid += f64(sd.humidity) / 255.0
                if elev >= 0.0 {
                    land_cnt  += 1; sum_elev += elev
                    sum_rough += f64(sd.roughness)       / 255.0
                    sum_tect  += f64(sd.tectonic_stress) / 255.0
                    sum_karst += f64(sd.karst_activity)  / 255.0
                }
            }
        }
        sum_fert  = sum_humid * 0.7
        sum_metal = sum_tect
        sum_mana  = sum_tect
    }

    inv_tot := 1.0 / f64(max(1, total_cnt))
    inv_lnd := 1.0 / f64(max(1, land_cnt))
    out.valid             = true
    out.mean_elev_m       = sum_elev  * inv_lnd if land_cnt > 0 else 0.0
    out.mean_roughness    = sum_rough * inv_lnd if land_cnt > 0 else 0.2
    out.mean_tectonic     = sum_tect  * inv_lnd if land_cnt > 0 else 0.2
    out.mean_karst        = sum_karst * inv_lnd if land_cnt > 0 else 0.1
    out.mean_humidity     = sum_humid * inv_tot
    out.mean_temp_delta_c = sum_td    * inv_tot
    out.max_ocean_fetch   = max_fetch
    out.has_sea_access    = max_fetch >= RIVER_MIN_SEA_FETCH

    out.mean_magmatism    = sum_mag   * inv_lnd if land_cnt > 0 else 0.1
    out.mean_sediment     = sum_sed   * inv_lnd if land_cnt > 0 else 0.3
    out.mean_metamorph    = sum_meta  * inv_lnd if land_cnt > 0 else 0.1
    out.mean_crust_age    = sum_age   * inv_lnd if land_cnt > 0 else 0.4
    out.mean_soil_fert    = sum_fert  * inv_lnd if land_cnt > 0 else 0.4
    out.mean_metal_rich   = sum_metal * inv_lnd if land_cnt > 0 else 0.2
    out.mean_fuel_rich    = sum_fuel  * inv_lnd if land_cnt > 0 else 0.2
    out.mean_mana_ley     = sum_mana  * inv_lnd if land_cnt > 0 else 0.2

    if desc.rivers != nil && len(desc.rivers.bucket_start) == RIVER_BUCKET_COUNT {
        wx, wz := px_to_world_xz(f64(px), f64(py))
        rad :: 160_000.0
        net := desc.rivers; bb := f64(net.bucket_blocks); he := f64(net.half_edge)
        bx0 := clamp(int(math.floor((wx - rad + he) / bb)), 0, RIVER_BUCKET_EDGE - 1)
        bx1 := clamp(int(math.floor((wx + rad + he) / bb)), 0, RIVER_BUCKET_EDGE - 1)
        bz0 := clamp(int(math.floor((wz - rad + he) / bb)), 0, RIVER_BUCKET_EDGE - 1)
        bz1 := clamp(int(math.floor((wz + rad + he) / bb)), 0, RIVER_BUCKET_EDGE - 1)
        river_score := 0.0
        for bz in bz0 ..= bz1 {
            for bx in bx0 ..= bx1 {
                bidx := bz * RIVER_BUCKET_EDGE + bx
                start := int(net.bucket_start[bidx]); cnt := int(net.bucket_count[bidx])
                for k in 0 ..< cnt {
                    rs := net.segments[net.bucket_items[start + k]]
                    d := math.hypot(0.5*(rs.x0+rs.x1) - wx, 0.5*(rs.z0+rs.z1) - wz)
                    if d <= rad do river_score += 0.5 * f64(rs.w0 + rs.w1) * (1.0 - d / rad)
                }
            }
        }
        out.river_irrigation = clamp(river_score / 220.0, 0.0, 0.35)
    }
    return out
}

// --- AVX2 хелперы и шаги полей (с опорой на base_soil_fert, base_mana_ley, magmatism) ---

load8 :: #force_inline proc(s: []f32, idx: int) -> F32x8 {
    return simd.from_slice(F32x8, s[idx : idx + 8])
}

store8 :: #force_inline proc(s: []f32, idx: int, v: F32x8) {
    intrinsics.unaligned_store((^F32x8)(&s[idx]), v)
}

planet_grid_assign_states :: proc(pg: ^Planet_Grid, metas: []State_Meta, alive: []bool) {
    st_x, st_y: [MAX_STATES]f64
    for s in 0 ..< len(metas) {
        if alive[s] {
            st_x[s] = f64(metas[s].px) * 0.5
            st_y[s] = f64(metas[s].py) * 0.5
        }
    }
    for gy in 0 ..< PG_EDGE {
        row := gy * PG_EDGE
        for gx in 0 ..< PG_EDGE {
            idx := row + gx
            if pg.land_mask[idx] <= 0.5 {
                pg.state_id[idx] = NEUTRAL_STATE_ID
                continue
            }
            best_s := NEUTRAL_STATE_ID
            best_d2 := f64(1e18)
            for s in 0 ..< len(metas) {
                if !alive[s] do continue
                dx := f64(gx) - st_x[s]; dy := f64(gy) - st_y[s]
                d2 := dx*dx + dy*dy
                if d2 < best_d2 { best_d2 = d2; best_s = u8(s) }
            }
            pg.state_id[idx] = best_s if best_d2 < 3200.0 else NEUTRAL_STATE_ID
        }
    }
}

planet_grid_step_rows_avx2 :: proc(
pg: ^Planet_Grid,
y0, y1: int,
state_season_t: ^[256]f32,
state_rain_t:   ^[256]f32,
state_crime_s:  ^[256]f32,
state_mana_s:   ^[256]f32,
accum: ^State_Grid_Accum,
) {
    accum^ = {}

    src_t := pg.temp_a[:]   if pg.front_is_a else pg.temp_b[:]
    dst_t := pg.temp_b[:]   if pg.front_is_a else pg.temp_a[:]
    src_r := pg.rain_a[:]   if pg.front_is_a else pg.rain_b[:]
    dst_r := pg.rain_b[:]   if pg.front_is_a else pg.rain_a[:]
    src_f := pg.fert_a[:]   if pg.front_is_a else pg.fert_b[:]
    dst_f := pg.fert_b[:]   if pg.front_is_a else pg.fert_a[:]
    src_b := pg.bandit_a[:] if pg.front_is_a else pg.bandit_b[:]
    dst_b := pg.bandit_b[:] if pg.front_is_a else pg.bandit_a[:]
    src_m := pg.mana_a[:]   if pg.front_is_a else pg.mana_b[:]
    dst_m := pg.mana_b[:]   if pg.front_is_a else pg.mana_a[:]

    v4       := F32x8(4.0)
    v_tdiff  := F32x8(0.05); v_trelax := F32x8(0.08)
    v_rdiff  := F32x8(0.06); v_radv   := F32x8(0.03); v_rrelax := F32x8(0.04)
    v_fdiff  := F32x8(0.05); v_frelax := F32x8(0.025)
    v_bdiff  := F32x8(0.07); v_brelax := F32x8(0.03)
    v_mdiff  := F32x8(0.06); v_mrelax := F32x8(0.02)

    for y in y0 ..< y1 {
        ym := (y - 1) * PG_EDGE if y > 0 else 0
        yc := y * PG_EDGE
        yp := (y + 1) * PG_EDGE if y + 1 < PG_EDGE else (PG_EDGE - 1) * PG_EDGE

        {
            idx := yc; sid := int(pg.state_id[idx])
            t_c, r_c, f_c, b_c, m_c := src_t[idx], src_r[idx], src_f[idx], src_b[idx], src_m[idx]
            dst_t[idx] = t_c + 0.08 * ((pg.base_temp[idx] + state_season_t[sid]) - t_c)
            dst_r[idx] = clamp(r_c + 0.04 * (state_rain_t[sid] * (0.65 + 0.55 * pg.base_humid[idx]) - r_c), 0.45, 1.45)
            frost := f32(1.0) if t_c > -1.0 else max(f32(0.72), 1.0 + 0.02 * (t_c + 1.0))
            f_tgt := ((0.45 + 0.70 * pg.base_soil_fert[idx]) * (0.55 + 0.45 * r_c) + pg.river_irrig[idx]) * frost
            dst_f[idx] = clamp(f_c + 0.025 * (f_tgt - f_c), 0.45, 1.35)
            dst_b[idx] = clamp(b_c + 0.03 * ((state_crime_s[sid] + 0.15 * pg.karst[idx]) - b_c), 0.01, 0.90)
            m_tgt := 0.10 + 0.85 * pg.base_mana_ley[idx] + 0.25 * pg.magmatism[idx] + state_mana_s[sid]
            dst_m[idx] = clamp(m_c + 0.02 * (m_tgt - m_c), 0.05, 1.50)
            if sid < MAX_STATES {
                accum.sum_temp[sid] += f64(dst_t[idx]); accum.sum_rain[sid] += f64(dst_r[idx])
                accum.sum_fert[sid] += f64(dst_f[idx]); accum.sum_bandit[sid] += f64(dst_b[idx])
                accum.sum_mana[sid] += f64(dst_m[idx]); accum.count[sid] += 1
            }
        }

        x := 1
        for ; x + 8 <= PG_EDGE - 1; x += 8 {
            idx := yc + x
            sids: [8]int
            st_arr, sr_arr, sc_arr, sm_arr: [8]f32
            #unroll for k in 0 ..< 8 {
                sid := int(pg.state_id[idx + k])
                sids[k]   = sid
                st_arr[k] = state_season_t[sid]
                sr_arr[k] = state_rain_t[sid]
                sc_arr[k] = state_crime_s[sid]
                sm_arr[k] = state_mana_s[sid]
            }
            v_st, v_sr, v_sc, v_sm := simd.from_array(st_arr), simd.from_array(sr_arr), simd.from_array(sc_arr), simd.from_array(sm_arr)

            tc := load8(src_t, idx)
            lap_t := load8(src_t, idx - 1) + load8(src_t, idx + 1) + load8(src_t, ym + x) + load8(src_t, yp + x) - v4 * tc
            t_new := tc + v_tdiff * lap_t + v_trelax * ((load8(pg.base_temp[:], idx) + v_st) - tc)
            store8(dst_t, idx, t_new)

            rc := load8(src_r, idx); rl := load8(src_r, idx - 1)
            lap_r := rl + load8(src_r, idx + 1) + load8(src_r, ym + x) + load8(src_r, yp + x) - v4 * rc
            r_tgt := v_sr * (F32x8(0.65) + F32x8(0.55) * load8(pg.base_humid[:], idx))
            r_new := simd.clamp(rc + v_rdiff * lap_r + v_radv * (rl - rc) + v_rrelax * (r_tgt - rc), F32x8(0.45), F32x8(1.45))
            store8(dst_r, idx, r_new)

            fc := load8(src_f, idx)
            lap_f := load8(src_f, idx - 1) + load8(src_f, idx + 1) + load8(src_f, ym + x) + load8(src_f, yp + x) - v4 * fc
            frost_fac := simd.select(simd.lanes_lt(tc, F32x8(-1.0)), simd.max(F32x8(0.72), F32x8(1.0) + F32x8(0.02) * (tc + F32x8(1.0))), F32x8(1.0))
            soil_base := F32x8(0.45) + F32x8(0.70) * load8(pg.base_soil_fert[:], idx)
            f_tgt := (soil_base * (F32x8(0.55) + F32x8(0.45) * rc) + load8(pg.river_irrig[:], idx)) * frost_fac
            f_new := simd.clamp(fc + v_fdiff * lap_f + v_frelax * (f_tgt - fc), F32x8(0.45), F32x8(1.35))
            store8(dst_f, idx, f_new)

            bc := load8(src_b, idx)
            lap_b := load8(src_b, idx - 1) + load8(src_b, idx + 1) + load8(src_b, ym + x) + load8(src_b, yp + x) - v4 * bc
            b_src := v_sc + F32x8(0.15) * load8(pg.karst[:], idx) + F32x8(0.05) * load8(pg.roughness[:], idx)
            b_new := simd.clamp(bc + v_bdiff * lap_b + v_brelax * (b_src - bc), F32x8(0.01), F32x8(0.90))
            store8(dst_b, idx, b_new)

            mc := load8(src_m, idx)
            lap_m := load8(src_m, idx - 1) + load8(src_m, idx + 1) + load8(src_m, ym + x) + load8(src_m, yp + x) - v4 * mc
            m_src := F32x8(0.10) + F32x8(0.85) * load8(pg.base_mana_ley[:], idx) + F32x8(0.25) * load8(pg.magmatism[:], idx) + v_sm
            m_new := simd.clamp(mc + v_mdiff * lap_m + v_mrelax * (m_src - mc), F32x8(0.05), F32x8(1.50))
            store8(dst_m, idx, m_new)

            ta, ra, fa, ba, ma := simd.to_array(t_new), simd.to_array(r_new), simd.to_array(f_new), simd.to_array(b_new), simd.to_array(m_new)
            #unroll for k in 0 ..< 8 {
                sid := sids[k]
                if sid < MAX_STATES {
                    accum.sum_temp[sid] += f64(ta[k]); accum.sum_rain[sid] += f64(ra[k])
                    accum.sum_fert[sid] += f64(fa[k]); accum.sum_bandit[sid] += f64(ba[k])
                    accum.sum_mana[sid] += f64(ma[k]); accum.count[sid] += 1
                }
            }
        }

        for ; x < PG_EDGE; x += 1 {
            idx := yc + x; sid := int(pg.state_id[idx])
            t_c, r_c, f_c, b_c, m_c := src_t[idx], src_r[idx], src_f[idx], src_b[idx], src_m[idx]
            dst_t[idx] = t_c + 0.08 * ((pg.base_temp[idx] + state_season_t[sid]) - t_c)
            dst_r[idx] = clamp(r_c + 0.04 * (state_rain_t[sid] * (0.65 + 0.55 * pg.base_humid[idx]) - r_c), 0.45, 1.45)
            frost := f32(1.0) if t_c > -1.0 else max(f32(0.72), 1.0 + 0.02 * (t_c + 1.0))
            f_tgt := ((0.45 + 0.70 * pg.base_soil_fert[idx]) * (0.55 + 0.45 * r_c) + pg.river_irrig[idx]) * frost
            dst_f[idx] = clamp(f_c + 0.025 * (f_tgt - f_c), 0.45, 1.35)
            dst_b[idx] = clamp(b_c + 0.03 * ((state_crime_s[sid] + 0.15 * pg.karst[idx]) - b_c), 0.01, 0.90)
            m_tgt := 0.10 + 0.85 * pg.base_mana_ley[idx] + 0.25 * pg.magmatism[idx] + state_mana_s[sid]
            dst_m[idx] = clamp(m_c + 0.02 * (m_tgt - m_c), 0.05, 1.50)
            if sid < MAX_STATES {
                accum.sum_temp[sid] += f64(dst_t[idx]); accum.sum_rain[sid] += f64(dst_r[idx])
                accum.sum_fert[sid] += f64(dst_f[idx]); accum.sum_bandit[sid] += f64(dst_b[idx])
                accum.sum_mana[sid] += f64(dst_m[idx]); accum.count[sid] += 1
            }
        }
    }
}

player_region_step_avx2 :: proc(
pr: ^Player_Region,
w_rain, w_temp, macro_crime, macro_tax, macro_trust, archmages, enforcement: f32,
) {
    if !pr.active do return

    for i in 0 ..< PR_COUNT do pr.patrol_cov[i] *= 0.65
    enf_mult := clamp(0.5 + 1.1 * enforcement, 0.4, 1.8)
    for s in pr.settlements {
        for dy in -3 ..= 3 {
            yy := clamp(s.gy + dy, 0, PR_EDGE - 1)
            for dx in -3 ..= 3 {
                xx := clamp(s.gx + dx, 0, PR_EDGE - 1)
                idx := yy * PR_EDGE + xx
                if s.kind == .Bandit_Lair {
                    pr.bandit[idx] = min(f32(0.95), pr.bandit[idx] + 0.06)
                    pr.mana[idx]   = min(f32(1.50), pr.mana[idx] + 0.02)
                } else {
                    cov := clamp(s.garrison * 0.08 * enf_mult, 0.05, 0.70)
                    pr.patrol_cov[idx] = min(f32(1.0), pr.patrol_cov[idx] + cov)
                    pr.prosp[idx]      = min(f32(1.40), pr.prosp[idx] + 0.015 * s.prosperity)
                }
            }
        }
    }

    frost := f32(1.0) if w_temp > -1.0 else max(f32(0.72), 1.0 + 0.02 * (w_temp + 1.0))
    v4, v_wrain, v_mcrime, v_arch := F32x8(4.0), F32x8(w_rain * frost), F32x8(macro_crime), F32x8(0.10 + 0.08 * archmages)

    for _ in 0 ..< 4 {
        for y in 0 ..< PR_EDGE {
            ym := (y - 1) * PR_EDGE if y > 0 else 0
            yc := y * PR_EDGE
            yp := (y + 1) * PR_EDGE if y + 1 < PR_EDGE else (PR_EDGE - 1) * PR_EDGE
            {
                i := yc
                f_tgt := w_rain * frost * (0.85 + 0.30 * pr.sediment[i])
                pr.fert_tmp[i]   = clamp(pr.fert[i] + 0.03 * (f_tgt - pr.fert[i]), 0.45, 1.35)
                pr.bandit_tmp[i] = clamp(pr.bandit[i] + 0.04 * ((macro_crime + 0.18 * pr.karst[i] - 0.35 * pr.patrol_cov[i]) - pr.bandit[i]), 0.01, 0.95)
                pr.prosp_tmp[i]  = clamp(pr.prosp[i] + 0.02 * ((0.55 + 0.35 * macro_trust - 0.55 * pr.bandit[i]) - pr.prosp[i]), 0.25, 1.40)
                pr.mana_tmp[i]   = clamp(pr.mana[i] + 0.02 * ((0.10 + 0.80 * pr.mana_ley[i] + 0.25 * pr.magma[i] + 0.08 * archmages) - pr.mana[i]), 0.05, 1.50)
            }
            x := 1
            for ; x + 8 <= PR_EDGE - 1; x += 8 {
                i := yc + x
                fc := load8(pr.fert[:], i)
                lap_f := load8(pr.fert[:], i-1) + load8(pr.fert[:], i+1) + load8(pr.fert[:], ym+x) + load8(pr.fert[:], yp+x) - v4 * fc
                f_tgt := v_wrain * (F32x8(0.85) + F32x8(0.30) * load8(pr.sediment[:], i))
                store8(pr.fert_tmp[:], i, simd.clamp(fc + F32x8(0.06) * lap_f + F32x8(0.03) * (f_tgt - fc), F32x8(0.45), F32x8(1.35)))

                bc := load8(pr.bandit[:], i)
                lap_b := load8(pr.bandit[:], i-1) + load8(pr.bandit[:], i+1) + load8(pr.bandit[:], ym+x) + load8(pr.bandit[:], yp+x) - v4 * bc
                b_src := v_mcrime + F32x8(0.18) * load8(pr.karst[:], i) - F32x8(0.35) * load8(pr.patrol_cov[:], i)
                store8(pr.bandit_tmp[:], i, simd.clamp(bc + F32x8(0.08) * lap_b + F32x8(0.04) * (b_src - bc), F32x8(0.01), F32x8(0.95)))

                pc := load8(pr.prosp[:], i)
                lap_p := load8(pr.prosp[:], i-1) + load8(pr.prosp[:], i+1) + load8(pr.prosp[:], ym+x) + load8(pr.prosp[:], yp+x) - v4 * pc
                p_src := F32x8(0.55 + 0.35 * macro_trust) - F32x8(0.55) * bc
                store8(pr.prosp_tmp[:], i, simd.clamp(pc + F32x8(0.05) * lap_p + F32x8(0.025) * (p_src - pc), F32x8(0.25), F32x8(1.40)))

                mc := load8(pr.mana[:], i)
                lap_m := load8(pr.mana[:], i-1) + load8(pr.mana[:], i+1) + load8(pr.mana[:], ym+x) + load8(pr.mana[:], yp+x) - v4 * mc
                m_src := v_arch + F32x8(0.80) * load8(pr.mana_ley[:], i) + F32x8(0.25) * load8(pr.magma[:], i)
                store8(pr.mana_tmp[:], i, simd.clamp(mc + F32x8(0.06) * lap_m + F32x8(0.02) * (m_src - mc), F32x8(0.05), F32x8(1.50)))
            }
            for ; x < PR_EDGE; x += 1 {
                i := yc + x
                f_tgt := w_rain * frost * (0.85 + 0.30 * pr.sediment[i])
                pr.fert_tmp[i]   = clamp(pr.fert[i] + 0.03 * (f_tgt - pr.fert[i]), 0.45, 1.35)
                pr.bandit_tmp[i] = clamp(pr.bandit[i] + 0.04 * ((macro_crime + 0.18 * pr.karst[i] - 0.35 * pr.patrol_cov[i]) - pr.bandit[i]), 0.01, 0.95)
                pr.prosp_tmp[i]  = clamp(pr.prosp[i] + 0.02 * ((0.55 + 0.35 * macro_trust - 0.55 * pr.bandit[i]) - pr.prosp[i]), 0.25, 1.40)
                pr.mana_tmp[i]   = clamp(pr.mana[i] + 0.02 * ((0.10 + 0.80 * pr.mana_ley[i] + 0.25 * pr.magma[i] + 0.08 * archmages) - pr.mana[i]), 0.05, 1.50)
            }
        }
        pr.fert = pr.fert_tmp; pr.bandit = pr.bandit_tmp; pr.prosp = pr.prosp_tmp; pr.mana = pr.mana_tmp
    }

    v_eps, v_zero, v_maxc := F32x8(1e-4), F32x8(0.0), F32x8(f32(PR_EDGE - 1))
    for i := 0; i < LOCAL_AGENTS; i += 8 {
        x := load8(pr.ax[:], i); y := load8(pr.ay[:], i)
        tx := load8(pr.atx[:], i); ty := load8(pr.aty[:], i)
        sp := load8(pr.aspeed[:], i)
        sf_arr: [8]f32
        xa, ya := simd.to_array(x), simd.to_array(y)
        #unroll for k in 0 ..< 8 {
            if pr.aalive[i + k] != 0 {
                gx := clamp(int(xa[k]), 0, PR_EDGE - 1); gy := clamp(int(ya[k]), 0, PR_EDGE - 1)
                sf_arr[k] = pr.speed_fac[gy * PR_EDGE + gx]
            } else {
                sf_arr[k] = 0.0
            }
        }
        dx := tx - x; dy := ty - y
        dist := simd.sqrt(dx * dx + dy * dy + v_eps)
        invd := simd.min(dist, sp * simd.from_array(sf_arr)) / dist
        store8(pr.ax[:], i, simd.clamp(x + dx * invd, v_zero, v_maxc))
        store8(pr.ay[:], i, simd.clamp(y + dy * invd, v_zero, v_maxc))
    }

    raids_today, intercepts_today, active_caravans, active_bandits := 0, 0, 0, 0
    caravan_trade := 0.0

    for i in 0 ..< LOCAL_AGENTS {
        if pr.aalive[i] == 0 {
            if rand.float64(pr.rng) < 0.08 {
                sh := pr.settlements[int(pr.ahome[i])]
                pr.aalive[i] = 1; pr.ax[i] = f32(sh.gx); pr.ay[i] = f32(sh.gy)
                pr.ahp[i] = 14.0 if pr.akind[i] == .Bandit else 18.0
                if pr.akind[i] == .Caravan do pr.acargo[i] = 10.0
            }
            continue
        }
        gx := clamp(int(pr.ax[i]), 0, PR_EDGE - 1); gy := clamp(int(pr.ay[i]), 0, PR_EDGE - 1)
        cidx := gy * PR_EDGE + gx

        switch pr.akind[i] {
        case .Caravan:
            active_caravans += 1
            danger := pr.bandit[cidx] - pr.patrol_cov[cidx] * 0.75
            if danger > 0.20 && rand.float64(pr.rng) < f64(danger * 0.12) {
                pr.acargo[i] *= 0.5; raids_today += 1
                pr.bandit[cidx] = min(f32(0.95), pr.bandit[cidx] + 0.05)
                if pr.acargo[i] < 1.5 { pr.aalive[i] = 0; continue }
            }
            if math.hypot(f64(pr.atx[i] - pr.ax[i]), f64(pr.aty[i] - pr.ay[i])) < 1.5 {
                dst := &pr.settlements[pr.adest[i]]
                delivered := pr.acargo[i]
                if pr.acargo_g[i] == 0 {
                    dst.food_stock += delivered
                } else {
                    dst.metal_stock += delivered * 0.4
                }
                dst.prosperity = min(f32(1.40), dst.prosperity + 0.015)
                pr.prosp[cidx] = min(f32(1.40), pr.prosp[cidx] + 0.04)
                caravan_trade += f64(delivered)
                pr.ahome[i], pr.adest[i] = pr.adest[i], pr.ahome[i]
                nh, nd := pr.settlements[pr.ahome[i]], pr.settlements[pr.adest[i]]
                pr.atx[i] = f32(nd.gx); pr.aty[i] = f32(nd.gy)
                pr.acargo[i] = 8.0 + f32(rand.float64(pr.rng)) * 8.0 * nh.prosperity
                pr.acargo_g[i] = 1 if nh.kind == .Mine else 0
            }
        case .Patrol:
            pr.patrol_cov[cidx] = min(f32(1.0), pr.patrol_cov[cidx] + 0.35 * enf_mult)
            pr.bandit[cidx]     = max(f32(0.01), pr.bandit[cidx] - 0.05 * enf_mult)
            if math.hypot(f64(pr.atx[i] - pr.ax[i]), f64(pr.aty[i] - pr.ay[i])) < 1.5 {
                pr.ahome[i], pr.adest[i] = pr.adest[i], pr.ahome[i]
                nd := pr.settlements[pr.adest[i]]
                pr.atx[i] = f32(nd.gx); pr.aty[i] = f32(nd.gy)
            }
        case .Bandit:
            active_bandits += 1
            pr.bandit[cidx] = min(f32(0.95), pr.bandit[cidx] + 0.025)
            if pr.patrol_cov[cidx] > 0.30 && rand.float64(pr.rng) < f64(pr.patrol_cov[cidx] * 0.35 * enf_mult) {
                pr.aalive[i] = 0; intercepts_today += 1
                pr.bandit[cidx] = max(f32(0.01), pr.bandit[cidx] - 0.06)
                continue
            }
            if math.hypot(f64(pr.atx[i] - pr.ax[i]), f64(pr.aty[i] - pr.ay[i])) < 1.5 {
                dst := &pr.settlements[pr.adest[i]]
                if dst.garrison < 1.5 {
                    loot := min(dst.food_stock * 0.08, 6.0)
                    dst.food_stock -= loot; dst.crime = min(f32(0.80), dst.crime + 0.03); raids_today += 1
                } else {
                    pr.aalive[i] = 0; intercepts_today += 1
                }
                nd_idx := int(rand.int31_max(15, pr.rng))
                pr.adest[i] = i16(nd_idx)
                pr.atx[i] = f32(pr.settlements[nd_idx].gx); pr.aty[i] = f32(pr.settlements[nd_idx].gy)
            }
        }
    }

    tot_fp, tot_mp, sum_c, sum_u, sum_p := 0.0, 0.0, 0.0, 0.0, 0.0
    pcnt := 0
    for &s in pr.settlements {
        if s.kind == .Bandit_Lair do continue
        pcnt += 1
        cidx := s.gy * PR_EDGE + s.gx
        eff := clamp(1.0 - 0.55 * pr.bandit[cidx] - 0.30 * s.unrest, 0.30, 1.15)
        ore_grade := 0.45 + 0.65 * pr.iron_rich[cidx] + 0.70 * pr.gold_rich[cidx] + 0.25 * pr.tectonic[cidx]
        fp := s.pop * (0.42 if s.kind == .Farmstead else 0.16) * pr.fert[cidx] * eff * (1.0 + 0.08 * pr.mana[cidx])
        mp := s.pop * (0.085 if s.kind == .Mine else 0.012) * ore_grade * eff
        s.food_prod = fp; s.metal_prod = mp
        s.food_stock  = max(f32(0.0), min(s.pop * 12.0, (s.food_stock + fp) * 0.99 - s.pop * 0.22))
        s.metal_stock = max(f32(0.0), min(s.pop * 4.0,  (s.metal_stock + mp) * 0.99 - s.pop * 0.016))
        stress := clamp((3.0 - s.food_stock / max(f32(1.0), s.pop)) * 0.25, 0.0, 0.60)
        s.unrest += 0.08 * (clamp(0.03 + stress + max(f32(0.0), macro_tax - 0.08) * 1.4 + 0.30 * (1.0 - macro_trust), 0.02, 0.90) - s.unrest)
        s.crime  += 0.08 * (clamp(0.03 + 0.45 * pr.bandit[cidx] + 0.35 * s.unrest - 0.12 * s.garrison / max(f32(1.0), s.pop * 0.15), 0.02, 0.80) - s.crime)
        s.prosperity = clamp(0.65 * s.prosperity + 0.35 * pr.prosp[cidx], 0.25, 1.40)
        tot_fp += f64(fp); tot_mp += f64(mp); sum_c += f64(s.crime); sum_u += f64(s.unrest); sum_p += f64(s.prosperity)
    }

    mean_mana := 0.0
    for i in 0 ..< PR_COUNT do mean_mana += f64(pr.mana[i])
    mean_mana /= f64(PR_COUNT)
    inv_p := 1.0 / f64(max(1, pcnt))
    pr.feedback = Region_Feedback{
        food_yield_mult = clamp(tot_fp / 42.0, 0.60, 1.45), metal_yield_mult = clamp(tot_mp / 3.2, 0.60, 1.45),
        local_crime = sum_c * inv_p, local_unrest = sum_u * inv_p, caravan_trade = caravan_trade,
        raids_today = raids_today, intercepts_today = intercepts_today,
        active_caravans = active_caravans, active_bandits = active_bandits,
        mean_prosperity = sum_p * inv_p, mean_mana = mean_mana,
    }
}

// Обратная связь: отражаем истощение рудников и разрушение поселений из симуляции в L5 feat_states
geo_sync_region_to_world_features :: proc(pr: ^Player_Region, desc: ^World_Desc) {
    if pr == nil || !pr.active || desc == nil || desc.geo_data == nil do return
    gd := desc.geo_data
    for &s in pr.settlements {
        if s.feature_id < 0 || int(s.feature_id) >= len(gd.feat_states) do continue
        cur := gd.feat_states[s.feature_id]
        if cur == 0 do continue
        if s.kind == .Mine && s.metal_prod > 0.01 {
        // Постепенное истощение привязанной шахты L5
            if cur > 1 && rand.float64(pr.rng) < 0.15 {
                gd.feat_states[s.feature_id] = cur - 1
            }
        } else if s.unrest > 0.85 || s.pop < 0.5 {
            gd.feat_states[s.feature_id] = 0 // разорено/уничтожено
        }
    }
}

// --- Территориальная война, оккупация и сепаратизм ---

geo_sigmoid :: #force_inline proc(x: f64) -> f64 {
    xc := clamp(x, -40.0, 40.0)
    return 1.0 / (1.0 + math.exp(-xc))
}

geo_step_war :: proc(
gm: ^Geo_Map,
t: int,
rng: runtime.Random_Generator,
state_alive: []bool,
diplo: ^[MAX_STATES][MAX_STATES]i8,
mil_budget: []f32,
mil_pay_ratio: []f64,
archmages: []f64,
tech_era: []f32,
magic_proj: []f32,
) {
    clear(&gm.loot_events)
    clear(&gm.conquests)
    n_cells := len(gm.provinces)

    state_at_war: [MAX_STATES]bool
    any_war := false
    for a in 0 ..< MAX_STATES {
        if !state_alive[a] do continue
        for b in a + 1 ..< MAX_STATES {
            if state_alive[b] && diplo[a][b] == -1 {
                state_at_war[a] = true
                state_at_war[b] = true
                any_war = true
            }
        }
    }

    cap_lat, cap_lon: [MAX_STATES]f32
    has_cap: [MAX_STATES]bool

    for i in 0 ..< n_cells {
        p := &gm.provinces[i]
        if p.devastation > 0.0 do p.devastation = max(0.0, p.devastation - 0.0015)
        if p.occupier == -1 && p.control < 1.0 do p.control = min(1.0, p.control + 0.015)

        own := int(p.owner)
        if own >= 0 && own < MAX_STATES && (!has_cap[own] || .Capital in p.flags) {
            cap_lat[own] = p.lat_rad
            cap_lon[own] = p.lon_rad
            if .Capital in p.flags do has_cap[own] = true
        }

        gov_s := own if p.occupier == -1 else int(p.occupier)
        if gov_s >= 0 && gov_s < MAX_STATES && state_alive[gov_s] {
            pay_fac := clamp(mil_pay_ratio[gov_s], 0.1, 1.1)
            cap_gar := p.population * (0.02 + 0.14 * mil_budget[gov_s])
            if p.supply_ratio > 0.65 && p.garrison < cap_gar {
                p.garrison += p.population * 0.0007 * f32(pay_fac)
            } else if p.garrison > cap_gar * 1.15 || pay_fac < 0.45 {
                p.garrison *= 0.992
            }
        }
    }

    if any_war {
        flipped := make([]bool, n_cells)
        defer delete(flipped)

        for i in 0 ..< n_cells {
            if flipped[i] do continue
            u_node := &gm.provinces[i]
            u_sov  := int(u_node.owner) if u_node.occupier == -1 else int(u_node.occupier)
            if u_sov < 0 || !state_alive[u_sov] || !state_at_war[u_sov] do continue
            if u_node.garrison < max(f32(0.015), u_node.population * 0.012) do continue

            for k in 0 ..< int(u_node.num_neighbors) {
                v_id := int(u_node.neighbors[k])
                if flipped[v_id] do continue
                v_node := &gm.provinces[v_id]
                v_sov  := int(v_node.owner) if v_node.occupier == -1 else int(v_node.occupier)
                if v_sov < 0 || u_sov == v_sov || diplo[u_sov][v_sov] != -1 do continue

                d_cap     := great_circle_distance_km(cap_lat[u_sov], cap_lon[u_sov], v_node.lat_rad, v_node.lon_rad)
                terr_mult := 1.0 + 0.8 * v_node.roughness + max(f32(0.0), v_node.elev_m - 800.0) / 1600.0
                t_fac     := max(f32(0.70), tech_era[u_sov])
                lsg_alpha := f32(0.00035) * (1.0 - clamp(magic_proj[u_sov], 0.0, 0.38))
                lsg_proj  := math.exp(-lsg_alpha * d_cap * terr_mult / t_fac)

                b_km  := u_node.border_km[k]
                u_atk := u_node.garrison * (b_km / 250.0) * lsg_proj * (1.0 + 0.12 * f32(archmages[u_sov]))
                v_def := v_node.garrison * (b_km / 250.0) * (1.0 + v_node.fort_level * 0.40) * (1.0 + 0.12 * f32(archmages[v_sov]))

                attrition := min(u_atk, v_def) * 0.045
                u_node.garrison    = max(f32(0.005), u_node.garrison - attrition * 0.75)
                v_node.garrison    = max(f32(0.0),   v_node.garrison - attrition * 1.25)
                v_node.devastation = min(1.0, v_node.devastation + 0.018)

                force_ratio := f64(u_atk) / (f64(v_def) + 0.01)
                p_break := geo_sigmoid(4.0 * (force_ratio - 1.5))

                v_node.control -= f32(0.045 * clamp(force_ratio - 0.35, 0.0, 2.0))
                if v_node.control <= 0.0 || (force_ratio > 1.5 && rand.float64(rng) < p_break * 0.10) {
                    flipped[v_id] = true

                    if u_sov == int(v_node.owner) {
                        v_node.occupier = -1
                        v_node.control  = 0.85
                    } else {
                        v_node.occupier = i16(u_sov)
                        v_node.control  = 0.78
                    }

                    occ_force := min(u_node.garrison * 0.45, max(f32(0.015), u_atk * 0.5))
                    v_node.garrison = max(f32(0.015), occ_force)
                    u_node.garrison = max(f32(0.005), u_node.garrison - occ_force)

                    append(&gm.loot_events, War_Loot_Event{
                        from_s      = v_sov,
                        to_s        = u_sov,
                        nominal_cap = min(f64(v_node.tax_capacity) * 6.0, 80.0),
                        prov_id     = v_node.id,
                        is_capital  = .Capital in v_node.flags,
                    })
                }
            }
        }
    }

    if t % 14 == 0 {
        free_provs: [MAX_STATES]int
        cap_conq:   [MAX_STATES]int
        for s in 0 ..< MAX_STATES do cap_conq[s] = -1

        for i in 0 ..< n_cells {
            p := &gm.provinces[i]
            cur_gov := int(p.owner) if p.occupier == -1 else int(p.occupier)
            if p.occupier == -1 {
                free_provs[int(p.owner)] += 1
            } else if .Capital in p.flags {
                cap_conq[int(p.owner)] = int(p.occupier)
            }

            friendly := false
            for k in 0 ..< int(p.num_neighbors) {
                nb := &gm.provinces[p.neighbors[k]]
                nb_gov := int(nb.owner) if nb.occupier == -1 else int(nb.occupier)
                if nb_gov == cur_gov { friendly = true; break }
            }
            if !friendly && !(.Capital in p.flags) {
                p.flags += {.Encircled}; p.supply_ratio = max(0.05, p.supply_ratio - 0.25); p.garrison *= 0.85
            } else {
                p.flags -= {.Encircled}; p.supply_ratio = min(1.0, p.supply_ratio + 0.10)
            }
        }

        for s in 0 ..< MAX_STATES {
            if !state_alive[s] || free_provs[s] > 0 do continue
            conq := cap_conq[s]
            if conq < 0 || !state_alive[conq] || conq == s {
                for i in 0 ..< n_cells {
                    if int(gm.provinces[i].owner) == s && gm.provinces[i].occupier >= 0 {
                        conq = int(gm.provinces[i].occupier); break
                    }
                }
            }
            if conq >= 0 && conq != s && state_alive[conq] {
                append(&gm.conquests, Conquest_Pair{victim = s, conqueror = conq})
            }
        }
    }
}

geo_ensure_capitals :: proc(gm: ^Geo_Map, state_alive: []bool, metas: []State_Meta) {
    has_cap: [MAX_STATES]bool
    best_cell: [MAX_STATES]int
    best_pop:  [MAX_STATES]f32
    for s in 0 ..< MAX_STATES do best_cell[s] = -1

    for i in 0 ..< len(gm.provinces) {
        p := &gm.provinces[i]
        s := int(p.owner)
        if s < 0 || s >= MAX_STATES || !state_alive[s] do continue
        if .Capital in p.flags do has_cap[s] = true
        if p.population > best_pop[s] {
            best_pop[s]  = p.population
            best_cell[s] = i
        }
    }
    for s in 0 ..< MAX_STATES {
        if state_alive[s] && !has_cap[s] && best_cell[s] >= 0 {
            cp := &gm.provinces[best_cell[s]]
            cp.flags += {.Capital, .Fortified}
            cp.fort_level = max(cp.fort_level, 2.0)
            px, py := lat_lon_to_oct_px(math.to_degrees(f64(cp.lat_rad)), math.to_degrees(f64(cp.lon_rad)))
            metas[s].px = clamp(int(px), 0, 1023)
            metas[s].py = clamp(int(py), 0, 1023)
        }
    }
}

geo_update_border_intel :: proc(gm: ^Geo_Map, state_alive: []bool) {
    gm.border = {}

    avg_tax:   [MAX_STATES]f32
    avg_spare: [MAX_STATES]f32
    cnt:       [MAX_STATES]int
    for &p in gm.provinces {
        s := int(p.owner)
        if s >= 0 && s < MAX_STATES && state_alive[s] {
            avg_tax[s]   += p.tax_capacity
            avg_spare[s] += p.land_cap / max(f32(0.3), p.population)
            cnt[s]       += 1
        }
    }
    for s in 0 ..< MAX_STATES {
        if cnt[s] > 0 {
            inv := 1.0 / f32(cnt[s])
            avg_tax[s]   *= inv
            avg_spare[s] *= inv
        } else {
            avg_tax[s]   = 1.0
            avg_spare[s] = 1.0
        }
    }

    sum_w:     [MAX_STATES][MAX_STATES]f32
    sum_spare: [MAX_STATES][MAX_STATES]f32
    sum_lcap:  [MAX_STATES][MAX_STATES]f32
    cnt_w:     [MAX_STATES][MAX_STATES]int

    for &p in gm.provinces {
        b := int(p.owner)
        if b < 0 || b >= MAX_STATES || !state_alive[b] do continue

        c_id := int(p.culture_id)
        if c_id != b && c_id >= 0 && c_id < MAX_STATES && state_alive[c_id] {
            gm.border.irredentist_cells[c_id][b] += 1
        }

        spare_b := p.land_cap / max(f32(0.3), p.population)
        for k in 0 ..< int(p.num_neighbors) {
            nb := &gm.provinces[p.neighbors[k]]
            a  := int(nb.owner)
            if a == b || a < 0 || a >= MAX_STATES || !state_alive[a] do continue

            gm.border.has_land[a][b] = true
            sum_w[a][b]     += p.tax_capacity
            sum_spare[a][b] += spare_b
            sum_lcap[a][b]  += p.land_cap
            cnt_w[a][b]     += 1
            mana_v := max(p.mana_index, p.tectonic)
            if mana_v > gm.border.border_mana[a][b] {
                gm.border.border_mana[a][b] = mana_v
            }
        }
    }

    for a in 0 ..< MAX_STATES {
        if !state_alive[a] do continue
        for b in 0 ..< MAX_STATES {
            if cnt_w[a][b] > 0 {
                inv := 1.0 / f32(cnt_w[a][b])
                mean_b_tax   := sum_w[a][b] * inv
                mean_b_spare := sum_spare[a][b] * inv
                mean_b_lcap  := sum_lcap[a][b] * inv
                gm.border.border_wealth_ratio[a][b] = mean_b_tax / max(f32(0.05), avg_tax[a])
                fert_fac := clamp(mean_b_lcap / 12.0, 0.30, 1.65)
                gm.border.border_land_ratio[a][b] = (mean_b_spare * fert_fac) / max(f32(0.15), avg_spare[a])
            }
        }
    }
}

geo_plan_separatism :: proc(
gm: ^Geo_Map,
t: int,
rng: runtime.Random_Generator,
state_alive: []bool,
mean_unrest: []f64,
op_legit: []f32,
psi: []f64,
) -> bool {
    gm.sep_plan.ok = false
    clear(&gm.sep_plan.rebel_cells)
    if t % 15 != 0 || t < 180 do return false

    n_cells := len(gm.provinces)
    owned_cnt: [MAX_STATES]int
    cap_idx:   [MAX_STATES]int
    for s in 0 ..< MAX_STATES do cap_idx[s] = -1

    for i in 0 ..< n_cells {
        s := int(gm.provinces[i].owner)
        if s >= 0 && s < MAX_STATES && state_alive[s] {
            owned_cnt[s] += 1
            if .Capital in gm.provinces[i].flags do cap_idx[s] = i
        }
    }

    best_seed := -1
    best_sep  := f32(0.74)

    for i in 0 ..< n_cells {
        p := &gm.provinces[i]
        s := int(p.owner)
        if s < 0 || !state_alive[s] do continue

        dist_km := f32(0.0)
        if cap_idx[s] >= 0 {
            cp := &gm.provinces[cap_idx[s]]
            dist_km = great_circle_distance_km(p.lat_rad, p.lon_rad, cp.lat_rad, cp.lon_rad)
        }
        foreign_cult := f32(0.28) if p.culture_id != p.owner else f32(0.0)
        sep_tgt := clamp(
        foreign_cult + 0.35 * f32(mean_unrest[s]) + 0.30 * (1.0 - op_legit[s]) +
        0.25 * (1.0 - p.control) + 0.20 * p.devastation +
        0.22 * clamp(dist_km / 2400.0, 0.0, 1.0) -
        0.25 * clamp(p.garrison / max(f32(1.0), p.population * 0.06), 0.0, 1.0),
        0.0, 1.0,
        )
        p.separatism = clamp(p.separatism + 0.06 * (sep_tgt - p.separatism), 0.0, 1.0)

        if !(.Capital in p.flags) && owned_cnt[s] >= 14 && p.separatism > max(best_sep, f32(0.78)) {
            best_sep  = p.separatism
            best_seed = i
        }
    }

    if best_seed < 0 do return false
    parent := int(gm.provinces[best_seed].owner)
    p_revolt := geo_sigmoid(7.0 * (f64(best_sep) - 0.78) + 2.0 * (psi[parent] - 0.5)) * 0.14
    if rand.float64(rng) >= p_revolt do return false

    max_take := max(3, owned_cnt[parent] / 5)
    append(&gm.sep_plan.rebel_cells, best_seed)
    in_rebel := make([]bool, n_cells); defer delete(in_rebel)
    in_rebel[best_seed] = true

    qh := 0
    for qh < len(gm.sep_plan.rebel_cells) && len(gm.sep_plan.rebel_cells) < max_take {
        u := gm.sep_plan.rebel_cells[qh]; qh += 1
        pu := &gm.provinces[u]
        for k in 0 ..< int(pu.num_neighbors) {
            v := int(pu.neighbors[k])
            if in_rebel[v] do continue
            pv := &gm.provinces[v]
            if int(pv.owner) == parent && !(.Capital in pv.flags) && pv.separatism > 0.45 {
                in_rebel[v] = true
                append(&gm.sep_plan.rebel_cells, v)
                if len(gm.sep_plan.rebel_cells) >= max_take do break
            }
        }
    }
    if len(gm.sep_plan.rebel_cells) < 3 do return false

    pop_reb, pop_par := 0.0, 0.0
    for i in 0 ..< n_cells {
        if int(gm.provinces[i].owner) == parent {
            pop_par += f64(gm.provinces[i].population)
            if in_rebel[i] do pop_reb += f64(gm.provinces[i].population)
        }
    }

    gm.sep_plan.ok        = true
    gm.sep_plan.parent    = parent
    gm.sep_plan.seed_cell = best_seed
    gm.sep_plan.pop_share = clamp(pop_reb / max(1.0, pop_par), 0.02, 0.45)
    return true
}

geo_apply_conquest_cells :: proc(gm: ^Geo_Map, victim, conqueror: int, state_alive: []bool) {
    for &p in gm.provinces {
        if int(p.owner) == victim {
            new_own := int(p.occupier)
            if new_own < 0 || !state_alive[new_own] do new_own = conqueror
            p.owner    = u8(new_own)
            p.state_id = u8(new_own)
            p.occupier = -1
            p.control  = 0.65
            p.flags   -= {.Capital}
        }
    }
}

geo_apply_treaty_cells :: proc(gm: ^Geo_Map, side_a, side_b: int) -> (gain_a, gain_b: int, pop_a, pop_b: f64) {
    for &p in gm.provinces {
        if int(p.owner) == side_b && int(p.occupier) == side_a {
            p.owner = u8(side_a); p.occupier = -1; p.control = 0.85; p.flags -= {.Capital}
            gain_a += 1
            pop_a  += f64(p.population)
        } else if int(p.owner) == side_a && int(p.occupier) == side_b {
            p.owner = u8(side_b); p.occupier = -1; p.control = 0.85; p.flags -= {.Capital}
            gain_b += 1
            pop_b  += f64(p.population)
        } else if (int(p.owner) == side_a || int(p.owner) == side_b) && p.occupier != -1 {
            p.occupier = -1; p.control = 0.90
        }
    }
    return
}

geo_commit_separatist_cells :: proc(gm: ^Geo_Map, new_s: int) {
    for cid in gm.sep_plan.rebel_cells {
        p := &gm.provinces[cid]
        p.owner      = u8(new_s)
        p.state_id   = u8(new_s)
        p.culture_id = u8(new_s)
        p.occupier   = -1
        p.control    = 0.90
        p.separatism = 0.05
        p.garrison   = max(p.garrison, p.population * 0.08)
    }
    seed_p := &gm.provinces[gm.sep_plan.seed_cell]
    seed_p.flags     += {.Capital, .Fortified}
    seed_p.fort_level = max(seed_p.fort_level, 2.0)
}

geo_sync_pop_from_macro :: proc(gm: ^Geo_Map, state_alive: []bool, macro_pop: []f64) {
    prov_pop: [MAX_STATES]f64
    for &p in gm.provinces {
        s := int(p.owner)
        if s >= 0 && s < MAX_STATES && state_alive[s] do prov_pop[s] += f64(p.population)
    }
    for &p in gm.provinces {
        s := int(p.owner)
        if s >= 0 && s < MAX_STATES && state_alive[s] && prov_pop[s] > 0.1 {
            p.population   = max(0.2, p.population * f32(macro_pop[s] / prov_pop[s]))
            fert_loc       := clamp(p.land_cap / 16.0, 0.15, 1.80)
            p.tax_capacity = p.population * 0.08 * (0.65 + 0.25 * fert_loc + 0.15 * p.metal_index)
        }
    }
}