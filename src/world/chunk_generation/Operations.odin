package chunk_generation

import "core:math"
import geo "../planet/geoologial"
import rv "../planet/rivers"
import ns_gen "../../noise"
import cr "../../core"
import ct "../../contracts"


cascade_chunk_heights :: proc{
    cascade_chunk_heights_face,
    cascade_chunk_heights_default,
}

cascade_chunk_heights_face :: proc(c: ^Height_Cascade, face: geo.Cube_Face, cx, cz: i64, out: ^[ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32) {
    w := geo.cube_wrap_cell(face, cx, cz, HALF_CHUNKS)
    if !w.ok {
        for &v in out do v = 0
        return
    }
    t := cascade_tile(c, CASCADE_STEPS, w.face, w.x, w.z)
    out^ = t.h
}

cascade_chunk_heights_default :: proc(c: ^Height_Cascade, cx, cz: i64, out: ^[ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32) {
    cascade_chunk_heights_face(c, .Pos_Z, cx, cz, out)
}

cascade_tile :: proc(c: ^Height_Cascade, level: int, face: geo.Cube_Face, tx, tz: i64) -> ^Height_Tile {
    t, hit := cascade_cache_lookup(c.levels[level], face, tx, tz)
    if hit do return t
    cascade_generate_tile_into(c, level, face, tx, tz, t)
    return t
}

cascade_get :: proc(c: ^Height_Cascade, level: int, face: geo.Cube_Face, ix, iz: i64) -> (h, rough, tect: f32) {
    if level == 0 {
        return geo.geo_sample_cascade_l0(c.geo_map, face, ix, iz)
    }
    w := geo.cube_wrap_cell(face, ix, iz, cascade_half_cells(level))
    if !w.ok do return 0, 0, 0

    tx, tz := geo.octa_floor_div(w.x, CASCADE_TILE), geo.octa_floor_div(w.z, CASCADE_TILE)
    t := cascade_tile(c, level, w.face, tx, tz)
    idx := int(w.z - tz * CASCADE_TILE) * CASCADE_TILE + int(w.x - tx * CASCADE_TILE)
    return t.h[idx], t.rough[idx], t.tect[idx]
}

@(private = "file")
cascade_generate_tile_into :: proc(c: ^Height_Cascade, level: int, face: geo.Cube_Face, tx, tz: i64, t: ^Height_Tile) {
    s := f64(cascade_spacing(level))
    parent_s := f64(cascade_spacing(level - 1))
    lambda := CASCADE_WAVELENGTH_K * parent_s
    half_cells := cascade_half_cells(level)

    P :: CASCADE_PADDED_TILE
    N :: P * P
    noise, lf_noise: [N]f32

    // Сферически-непрерывная выборка шума по 3D-вектору на S^2: ноль швов на рёбрах и в углах куба!
    vx, vy, vz: [N]f32
    for j in 0 ..< P {
        cz := tz * CASCADE_TILE + i64(j) - CASCADE_TILE_PAD
        for i in 0 ..< P {
            cx := tx * CASCADE_TILE + i64(i) - CASCADE_TILE_PAD
            w := geo.cube_wrap_cell(face, cx, cz, half_cells)
            bx := (f64(w.x) + 0.5) * s
            bz := (f64(w.z) + 0.5) * s
            u, v_coord := geo.cube_norm(bx, bz)
            sv := geo.cube_decode(w.face, u, v_coord)
            pidx := j * P + i
            vx[pidx], vy[pidx], vz[pidx] = f32(sv[0]), f32(sv[1]), f32(sv[2])
        }
    }

    main_scale := f32(PLANET_SPHERE_RADIUS / lambda)
    ns_gen.simplex3_pos_array(noise[:], vx[:], vy[:], vz[:], c.seed + i32(level) * 7919, main_scale)

    if level >= 2 {
        lf_scale := f32(PLANET_SPHERE_RADIUS / f64(LANDFORM_WAVELENGTH))
        ns_gen.simplex3_pos_array(lf_noise[:], vx[:], vy[:], vz[:], c.seed + 31337, lf_scale)
    }

    wx := i64(math.floor((f64(tx * CASCADE_TILE - CASCADE_TILE_PAD) + 0.5) / CASCADE_RATIO - 0.5)) - 1
    wz := i64(math.floor((f64(tz * CASCADE_TILE - CASCADE_TILE_PAD) + 0.5) / CASCADE_RATIO - 0.5)) - 1
    win_h, win_r, win_t: [CASCADE_WINDOW][CASCADE_WINDOW]f32
    for j in 0 ..< CASCADE_WINDOW {
        for i in 0 ..< CASCADE_WINDOW {
            win_h[j][i], win_r[j][i], win_t[j][i] = cascade_get(c, level - 1, face, wx + i64(i), wz + i64(j))
        }
    }

    amp := f32(cascade_amplitude(level))
    h_a, h_b, delta_buf, rp_buf, tp_buf: [N]f32

    for j in 0 ..< P {
        lj := i64(j) - CASCADE_TILE_PAD
        uz := (f64(tz * CASCADE_TILE + lj) + 0.5) / CASCADE_RATIO - 0.5
        iz := i64(math.floor(uz))
        fz := f32(uz - f64(iz))
        bz := int(iz - 1 - wz)
        for i in 0 ..< P {
            li := i64(i) - CASCADE_TILE_PAD
            ux := (f64(tx * CASCADE_TILE + li) + 0.5) / CASCADE_RATIO - 0.5
            ix := i64(math.floor(ux))
            fx := f32(ux - f64(ix))
            bx := int(ix - 1 - wx)

            rh, rr, rt: [4]f32
            for dz in 0 ..< 4 {
                row_h, row_r, row_t := &win_h[bz + dz], &win_r[bz + dz], &win_t[bz + dz]
                rh[dz] = geo.cubic4_f32(row_h[bx], row_h[bx + 1], row_h[bx + 2], row_h[bx + 3], fx)
                rr[dz] = geo.cubic4_f32(row_r[bx], row_r[bx + 1], row_r[bx + 2], row_r[bx + 3], fx)
                rt[dz] = geo.cubic4_f32(row_t[bx], row_t[bx + 1], row_t[bx + 2], row_t[bx + 3], fx)
            }
            hp := geo.cubic4_f32(rh[0], rh[1], rh[2], rh[3], fz)
            rp := clamp(geo.cubic4_f32(rr[0], rr[1], rr[2], rr[3], fz), 0.0, 1.0)
            tp := clamp(geo.cubic4_f32(rt[0], rt[1], rt[2], rt[3], fz), 0.0, 1.0)

            pidx := j * P + i
            n := noise[pidx]
            detail := n
            lf_scale_k: f32 = 1.0

            if level == 1 && tp > 0.05 {
                ridged := 1.0 - 2.0 * abs(n)
                detail = n * (1.0 - tp) + ridged * tp
            } else if level >= 2 {
                detail, lf_scale_k = landform_shape_detail(n, lf_noise[pidx], rp, tp)
            }

            scale := (0.28 + 0.72 * rp) * lf_scale_k
            coast_damp := clamp(abs(hp) / 140.0, 0.16, 1.0)
            if level >= 3 do coast_damp = max(coast_damp, 0.55)

            h_a[pidx]       = hp
            rp_buf[pidx]    = rp
            tp_buf[pidx]    = tp
            delta_buf[pidx] = (amp * scale * coast_damp * detail) / f32(CASCADE_DIFFUSION_STEPS)
        }
    }

    talus_base := f32(s) * 1.10
    k_edge_base := max(f32(4.0), amp * 0.45)
    for step in 0 ..< CASCADE_DIFFUSION_STEPS {
        for idx in 0 ..< N do h_a[idx] += delta_buf[idx]
        h_b = h_a
        dt := f32(0.16) * (1.0 - f32(step) * 0.12)

        for j in 1 ..< P - 1 {
            row := j * P
            for i in 1 ..< P - 1 {
                pidx := row + i
                hc, hl, hr, hu, hd := h_a[pidx], h_a[pidx - 1], h_a[pidx + 1], h_a[pidx - P], h_a[pidx + P]
                gx := (hr - hl) * 0.5
                gz := (hd - hu) * 0.5
                grad2 := gx*gx + gz*gz
                grad := math.sqrt(grad2)

                rp, tp := rp_buf[pidx], tp_buf[pidx]
                lap := (hl + hr + hu + hd) - 4.0 * hc
                aniso_lap := lap
                if grad > 1e-3 {
                    nx, nz := gx / grad, gz / grad
                    hxx := hl - 2.0 * hc + hr
                    hzz := hu - 2.0 * hc + hd
                    hxz := (h_a[pidx + P + 1] - h_a[pidx - P + 1] - h_a[pidx + P - 1] + h_a[pidx - P - 1]) * 0.25
                    d_nn := hxx * nx * nx + 2.0 * hxz * nx * nz + hzz * nz * nz
                    d_tt := (hxx + hzz) - d_nn
                    k_edge := k_edge_base * (0.65 + 0.70 * tp)
                    pm := 1.0 / (1.0 + grad2 / (k_edge * k_edge))
                    aniso_lap = d_tt * 0.80 + d_nn * (0.20 + 0.65 * pm)
                }

                diff_w := (0.90 - 0.45 * rp) * (1.0 - 0.35 * tp)
                talus_flux: f32 = 0.0
                talus_lim := talus_base * (0.95 + 0.55 * tp)
                for nh in ([4]f32{hl, hr, hu, hd}) {
                    dh := nh - hc
                    if abs(dh) > talus_lim {
                        excess := dh - talus_lim if dh > 0 else dh + talus_lim
                        talus_flux += excess * 0.18
                    }
                }
                h_b[pidx] = hc + dt * (aniso_lap * diff_w + talus_flux)
            }
        }
        h_a = h_b
    }

    min_h, max_h := f32(1e9), f32(-1e9)
    for j in 0 ..< CASCADE_TILE {
        pj := j + CASCADE_TILE_PAD
        for i in 0 ..< CASCADE_TILE {
            pi := i + CASCADE_TILE_PAD
            pidx := pj * P + pi
            idx := j * CASCADE_TILE + i

            val := h_a[pidx]
            if level == 2 && val > 140.0 {
                orog := max(tp_buf[pidx], rp_buf[pidx])
                terr_strength := geo.smoothstep_f32(0.38, 0.68, orog)
                if terr_strength > 0.05 {
                    w_terr := geo.smoothstep_f32(-0.20, 0.0, lf_noise[pidx]) * (1.0 - geo.smoothstep_f32(0.20, 0.40, lf_noise[pidx]))
                    if w_terr > 0.05 {
                        terr_val := smooth_terrace_f32(val, TERRACE_STEP_HEIGHT)
                        val = val + (terr_val - val) * (w_terr * terr_strength * 0.70)
                    }
                }
            }

            if level == CASCADE_STEPS {
                gx := tx * CASCADE_TILE + i64(i)
                gz := tz * CASCADE_TILE + i64(j)
                if c.rivers != nil do val = rv.river_sample_at(c.rivers, face, gx, gz, val).out_h
                val, _, _, _ = perched_lake_at(c, face, gx, gz, val)
            }

            t.h[idx], t.rough[idx], t.tect[idx] = val, rp_buf[pidx], tp_buf[pidx]
            if val < min_h do min_h = val
            if val > max_h do max_h = val
        }
    }
    t.min_h, t.max_h = min_h, max_h
}

perched_lake_at :: proc(c: ^Height_Cascade, face: geo.Cube_Face, gx, gz: i64, base_h: f32) -> (out_h, lake_wy: f32, has_lake, in_basin: bool) {
    out_h = base_h
    cx := geo.octa_floor_div(gx, POND_CELL_SIZE)
    cz := geo.octa_floor_div(gz, POND_CELL_SIZE)
    HALF_PONDS :: geo.CUBE_FACE_HALF / POND_CELL_SIZE
    w := geo.cube_wrap_cell(face, cx, cz, HALF_PONDS)
    if !w.ok do return

    h := pond_hash64(c.seed + 4242, w.face, w.x, w.z)
    if pond_rand_f32(&h) > POND_CHANCE do return

    lx := 0.25 + 0.50 * pond_rand_f32(&h)
    lz := 0.25 + 0.50 * pond_rand_f32(&h)
    // Поворот локальной доли внутри ячейки при переходе через ребро
    rx, rz: f32
    switch w.rot90 & 3 {
    case 0: rx, rz = lx, lz
    case 1: rx, rz = 1.0 - lz, lx
    case 2: rx, rz = 1.0 - lx, 1.0 - lz
    case:   rx, rz = lz, 1.0 - lx
    }
    ox := (f32(cx) + rx) * f32(POND_CELL_SIZE)
    oz := (f32(cz) + rz) * f32(POND_CELL_SIZE)
    ox_w := (f32(w.x) + lx) * f32(POND_CELL_SIZE)
    oz_w := (f32(w.z) + lz) * f32(POND_CELL_SIZE)

    radius := 14.0 + 18.0 * pond_rand_f32(&h)
    depth  := 4.0  + 5.0  * pond_rand_f32(&h)

    dx, dz := f32(gx) - ox, f32(gz) - oz
    ang := math.atan2(dz, dx)
    r_eff := radius * (1.0 + 0.16 * math.sin(ang * 3.0 + f32(w.x)) + 0.09 * math.cos(ang * 5.0 - f32(w.z)))
    dist := math.sqrt(dx*dx + dz*dz)
    if dist > r_eff + 10.0 do return

    gs := geo.geo_sample_all(c.geo_map, w.face, i64(ox_w), i64(oz_w))
    if gs.humidity < 0.38 do return

    rim_min, rim_max := f32(1e9), f32(-1e9)
    rim_r := radius + 6.0
    for k in 0 ..< 8 {
        a := f32(k) * (6.2831853 / 8.0)
        sx := geo.octa_floor_div(i64(ox + math.cos(a) * rim_r), CASCADE_RATIO)
        sz := geo.octa_floor_div(i64(oz + math.sin(a) * rim_r), CASCADE_RATIO)
        rh, _, _ := cascade_get(c, CASCADE_STEPS - 1, face, sx, sz)
        if rh < rim_min do rim_min = rh
        if rh > rim_max do rim_max = rh
    }
    if rim_min < 8.0 || (rim_max - rim_min) > 9.0 do return

    in_basin = true
    wy := rim_min - 1.2
    if dist <= r_eff {
        t := dist / r_eff
        bed := wy - depth * (1.0 - t * t)
        if bed < out_h do out_h = bed
        lake_wy = wy
        has_lake = true
    } else {
        rise := geo.smoothstep_f32(r_eff, r_eff + 3.0, dist)
        fade := 1.0 - geo.smoothstep_f32(r_eff + 3.0, r_eff + 10.0, dist)
        min_rim := wy + 1.1 * rise * fade
        if out_h < min_rim do out_h = min_rim
    }
    return
}

@(private = "file")
strata_from_palette :: #force_inline proc "contextless" (bp: ^Gen_Block_Palette) -> Rock_Strata_Palette {
    stone := bp.stone != 0 ? bp.stone : BLOCK_STONE
    return Rock_Strata_Palette{
        granite   = bp.granite   != 0 ? bp.granite   : stone,
        limestone = bp.limestone != 0 ? bp.limestone : stone,
        sandstone = bp.sandstone != 0 ? bp.sandstone : stone,
        shale     = bp.shale     != 0 ? bp.shale     : stone,
        basalt    = bp.basalt    != 0 ? bp.basalt    : stone,
        gravel    = bp.gravel    != 0 ? bp.gravel    : stone,
    }
}

@(private = "file")
chunk_sample_slope :: proc(c: ^Height_Cascade, t: ^Height_Tile, face: geo.Cube_Face, world_x, world_z: i64, lx, lz: int) -> f32 {
    h_l, h_r, h_u, h_d: f32
    if lx > 0 do h_l = t.h[(lx - 1) + lz * ct.CHUNK_EDGE]
    else      do h_l, _, _ = cascade_get(c, CASCADE_STEPS, face, world_x - 1, world_z + i64(lz))

    if lx < ct.CHUNK_EDGE - 1 do h_r = t.h[(lx + 1) + lz * ct.CHUNK_EDGE]
    else                      do h_r, _, _ = cascade_get(c, CASCADE_STEPS, face, world_x + ct.CHUNK_EDGE, world_z + i64(lz))

    if lz > 0 do h_u = t.h[lx + (lz - 1) * ct.CHUNK_EDGE]
    else      do h_u, _, _ = cascade_get(c, CASCADE_STEPS, face, world_x + i64(lx), world_z - 1)

    if lz < ct.CHUNK_EDGE - 1 do h_d = t.h[lx + (lz + 1) * ct.CHUNK_EDGE]
    else                      do h_d, _, _ = cascade_get(c, CASCADE_STEPS, face, world_x + i64(lx), world_z + ct.CHUNK_EDGE)

    dx, dz := (h_r - h_l) * 0.5, (h_d - h_u) * 0.5
    return math.sqrt(dx*dx + dz*dz)
}

@(private = "file")
chunk_eval_columns :: proc(
c: ^Height_Cascade,
t: ^Height_Tile,
pal: ^Rock_Strata_Palette,
bp: ^Gen_Block_Palette,
face: geo.Cube_Face,
world_x, world_z, sea: i64,
check_rivers: bool,
sc: ^Chunk_Column_Scratch,
) {
    sc.max_karst, sc.max_tect, sc.max_overh, sc.max_water_y = 0, 0, 0, sea
    gp := c.planet

    for lz in 0 ..< ct.CHUNK_EDGE {
        for lx in 0 ..< ct.CHUNK_EDGE {
            idx := lx + lz * ct.CHUNK_EDGE
            h := t.h[idx]
            sc.surf[idx] = sea + i64(math.round(h))

            gx, gz := world_x + i64(lx), world_z + i64(lz)
            gs := geo.geo_sample_all(c.geo_map, face, gx, gz)
            sc.geo_cols[idx] = gs

            temp_c := geo.climate_sea_level_temperature(gp, face, gx, gz) + gs.temp_delta_c - max(0.0, h) * geo.CLIMATE_LAPSE_RATE
            sc.temp_c[idx] = temp_c

            wy := sea
            in_water := false
            if check_rivers {
                rs := rv.river_sample_at(c.rivers, face, gx, gz, h)
                if rs.has_water {
                    wy = max(sea, sea + i64(math.round(rs.water_y)))
                    in_water = true
                    if wy > sc.max_water_y do sc.max_water_y = wy
                }
            }
            _, lake_wy, in_lake, in_basin := perched_lake_at(c, face, gx, gz, h)
            if in_lake {
                lwy := sea + i64(math.round(lake_wy))
                if lwy > wy do wy = lwy
                in_water = true
                if wy > sc.max_water_y do sc.max_water_y = wy
            }
            sc.water_y[idx] = wy

            slope := chunk_sample_slope(c, t, face, world_x, world_z, lx, lz)
            sc.slope[idx] = slope

            ov_amp: f32 = 0.0
            if !in_water && !in_basin && sc.surf[idx] > wy + 4 && slope > 1.35 && gs.roughness > 0.45 && gs.tectonic > 0.35 {
                ov_amp = clamp((slope - 1.35) * 7.0, 0.0, OVERHANG_MAX_AMP) * (0.35 + 0.65 * gs.roughness)
            }
            sc.overhang[idx] = ov_amp
            if ov_amp > sc.max_overh do sc.max_overh = ov_amp

            beach_h := BEACH_HEIGHT + clamp((gs.ocean_fetch - 0.5) * 6.0, 0.0, 4.0)
            top, filler := bp.grass, bp.dirt
            if in_water || sc.surf[idx] < wy {
                top    = pal.gravel if slope > SLOPE_SCREE_START else bp.sand
                filler = bp.sand
            } else if slope > SLOPE_CLIFF_START || h > 520.0 {
                rock := rock_kind_to_block(pal, geo.geo_pick_rock_kind(&gs, face, gx, sc.surf[idx], gz, sc.surf[idx]))
                top, filler = rock, rock
            } else if temp_c < -1.5 {
                top = bp.snow
                if h > 1600.0 do filler = pal.granite
                else if slope > SLOPE_SCREE_START do filler = pal.gravel
            } else if slope > SLOPE_SCREE_START {
                top    = pal.gravel if h > 120.0 else bp.grass
                filler = pal.gravel
            } else if h < beach_h {
                top, filler = bp.sand, bp.sand
            } else if temp_c > 24.0 && gs.humidity < 0.35 {
                top, filler = bp.sand, bp.sand
            }

            sc.top[idx]    = top
            sc.filler[idx] = filler
            sc.karst[idx]  = gs.karst
            if gs.karst > sc.max_karst   do sc.max_karst = gs.karst
            if t.tect[idx] > sc.max_tect do sc.max_tect  = t.tect[idx]
        }
    }
}

@(private = "file")
chunk_eval_ores :: proc(
c: ^Height_Cascade,
t: ^Height_Tile,
bp: ^Gen_Block_Palette,
face: geo.Cube_Face,
sea, world_x, chunk_y_min, world_z: i64,
res_blocks: ^[len(Resource_Kind)]ct.Block,
res_grid: ^[len(Resource_Kind)][CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32,
) -> bool {
    res_blocks^ = {bp.iron_ore, bp.coal_ore, bp.copper_ore, bp.gold_ore, bp.sulfur_ore}
    if bp.iron_ore == BLOCK_AIR && bp.coal_ore == BLOCK_AIR && bp.copper_ore == BLOCK_AIR && bp.gold_ore == BLOCK_AIR && bp.sulfur_ore == BLOCK_AIR {
        return false
    }

    has_any := false
    chunk_mid_y := chunk_y_min + ct.CHUNK_EDGE / 2
    for gz_i in 0 ..< CAVE_GRID_EDGE {
        lz := min(gz_i * ct.TILE_EDGE, ct.CHUNK_EDGE - 1)
        for gx_i in 0 ..< CAVE_GRID_EDGE {
            lx := min(gx_i * ct.TILE_EDGE, ct.CHUNK_EDGE - 1)
            surf_y := sea + i64(math.round(t.h[lx + lz * ct.CHUNK_EDGE]))
            gy_rel := chunk_mid_y - surf_y

            gx, gz := world_x + i64(gx_i * ct.TILE_EDGE), world_z + i64(gz_i * ct.TILE_EDGE)
            gidx := gx_i + gz_i * CAVE_GRID_EDGE
            for k in Resource_Kind {
                ki := int(k)
                if res_blocks[ki] == BLOCK_AIR { res_grid[ki][gidx] = 0; continue }
                v := geo.geo_resource_concentration_at(c.geo_map, resource_to_geo(k), face, gx, gy_rel, gz)
                res_grid[ki][gidx] = v
                if v > 0.08 do has_any = true
            }
        }
    }
    return has_any
}

@(private = "file")
chunk_sample_ore_block :: #force_inline proc(
tx, tz, ox, oz: int,
depth: i64,
roll: f32,
res_blocks: ^[len(Resource_Kind)]ct.Block,
res_grid: ^[len(Resource_Kind)][CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32,
) -> (ct.Block, bool) {
    fx, fz := f32(ox) * 0.25, f32(oz) * 0.25
    g00 := tx + tz * CAVE_GRID_EDGE
    g10, g01, g11 := g00 + 1, g00 + CAVE_GRID_EDGE, g00 + CAVE_GRID_EDGE + 1

    for k in Resource_Kind {
        ki := int(k)
        if res_blocks[ki] == BLOCK_AIR do continue
        r0 := res_grid[ki][g00] + (res_grid[ki][g10] - res_grid[ki][g00]) * fx
        r1 := res_grid[ki][g01] + (res_grid[ki][g11] - res_grid[ki][g01]) * fx
        conc := r0 + (r1 - r0) * fz
        if conc <= 0.08 do continue

        in_depth := false
        switch k {
        case .Coal:   in_depth = depth >= 6  && depth <= 45
        case .Iron:   in_depth = depth >= 12 && depth <= 90
        case .Copper: in_depth = depth >= 8  && depth <= 65
        case .Sulfur: in_depth = depth >= 25 && depth <= 110
        case .Gold:   in_depth = depth >= 45 && depth <= 160
        }
        if in_depth && roll < conc * 0.22 do return res_blocks[ki], true
    }
    return 0, false
}

chunk_climate_at :: proc(face: geo.Cube_Face, world_x, world_z: i64, c: ^Height_Cascade) -> (temp_c: f32, hum: f32) {
    if c != nil && c.geo_map != nil {
        gs := geo.geo_sample_all(c.geo_map, face, world_x, world_z)
        temp_c = geo.climate_sea_level_temperature(c.planet, face, world_x, world_z) + gs.temp_delta_c - max(0.0, gs.elev) * geo.CLIMATE_LAPSE_RATE
        hum    = clamp(gs.humidity, 0.0, 1.0)
        return
    }
    freq := 0.005
    base_temp := c.planet.avg_temperature if c != nil else AVG_TEMPERATURE_DEFAULT
    temp_noise := f32(math.sin(f64(world_x) * freq * 0.31 + f64(world_z) * freq * 0.71) * 0.5 + 0.5)
    temp_c = base_temp - 7.5 + temp_noise * 15.0
    hum_base := 0.5 + 0.25 * math.sin(f64(world_x) * freq * 0.17 - f64(world_z) * freq * 0.29)
    hum_rand := 0.5 + 0.5 * math.sin(f64(world_x) * freq * 0.13 + f64(world_z) * freq * 0.23)
    hum = clamp(f32(hum_base * 0.6 + hum_rand * 0.4), 0.2, 0.9)
    return
}

@(private = "file")
fill_solid_chunk :: proc(hdr: ^ct.Chunk_Header, b: ct.Block) {
    if b == 0 do return
    for slot in 0 ..< ct.TILES_PER_CHUNK {
        tile := &hdr.tiles[slot]
        for i in 0 ..< ct.BLOCKS_PER_TILE do tile.blocks[i] = b
    }
    hdr.flags |= ct.CHUNK_FLAG_DIRTY
    hdr.version = 0
}

// Изотропная 3D-сферическая генерация для пещер и свесов (без швов через рёбра куба)
@(private = "file")
chunk_gen_3d_grid :: proc(
face: geo.Cube_Face,
world_x, chunk_y_min, world_z: i64,
freq: f32,
seed: i32,
out: ^[CAVE_GRID_EDGE * CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32,
) {
    TOTAL :: CAVE_GRID_EDGE * CAVE_GRID_EDGE * CAVE_GRID_EDGE
    px, py, pz: [TOTAL]f32
    f := f64(freq)
    for gz_i in 0 ..< CAVE_GRID_EDGE {
        bz := f64(world_z + i64(gz_i * ct.TILE_EDGE)) + 0.5
        for gx_i in 0 ..< CAVE_GRID_EDGE {
            bx := f64(world_x + i64(gx_i * ct.TILE_EDGE)) + 0.5
            u, v_coord := geo.cube_norm(bx, bz)
            sv := geo.cube_decode(face, u, v_coord)
            for gy_i in 0 ..< CAVE_GRID_EDGE {
                r := (PLANET_SPHERE_RADIUS + f64(chunk_y_min + i64(gy_i * ct.TILE_EDGE))) * f
                idx := gx_i + gy_i * CAVE_GRID_EDGE + gz_i * CAVE_GRID_EDGE * CAVE_GRID_EDGE
                px[idx] = f32(sv[0] * r)
                py[idx] = f32(sv[1] * r)
                pz[idx] = f32(sv[2] * r)
            }
        }
    }
    ns_gen.simplex3_pos_array(out[:], px[:], py[:], pz[:], seed)
}

world_gen_plants :: proc(
hdr: ^ct.Chunk_Header,
c: ^Height_Cascade,
sea: i32,
face: geo.Cube_Face,
world_x, world_z: i64,
pal: ^Rock_Strata_Palette,
sc: ^Chunk_Column_Scratch,
) {
    _ = pal
    center_x, center_z := ct.CHUNK_EDGE / 2, ct.CHUNK_EDGE / 2
    cidx := center_x + center_z * ct.CHUNK_EDGE

    surface_y, water_y := sc.surf[cidx], sc.water_y[cidx]
    if surface_y <= i64(sea) || surface_y < water_y do return
    if sc.slope[cidx] > SLOPE_SCREE_START || sc.overhang[cidx] > 0.5 do return
    if sc.top[cidx] != c.blocks.grass && sc.top[cidx] != c.blocks.dirt do return

    chunk_y_min := i64(hdr.coord.y) * ct.CHUNK_EDGE
    chunk_y_max := chunk_y_min + ct.CHUNK_EDGE - 1
    if chunk_y_max < surface_y + 1 || chunk_y_min > surface_y + PLANT_MAX_HEIGHT do return

    gx, gz := world_x + i64(center_x), world_z + i64(center_z)
    temp_c, hum := chunk_climate_at(face, gx, gz, c)
    if c != nil && c.geo_map != nil {
        gs := &sc.geo_cols[cidx]
        h := f32(surface_y - i64(sea))
        temp_c = geo.climate_sea_level_temperature(c.planet, face, gx, gz) + gs.temp_delta_c - max(0.0, h) * geo.CLIMATE_LAPSE_RATE
        hum    = clamp(gs.humidity, 0.0, 1.0)
    }

    temp_sim, hum_sim := f32(0.0), f32(0.0)
    if temp_c >= 5.0 && temp_c <= 30.0 do temp_sim = 1.0 - math.abs(temp_c - 17.5) / 12.5
    if hum >= 0.4 && hum <= 0.8        do hum_sim  = 1.0 - math.abs(hum - 0.6) / 0.2
    prob := (clamp(temp_sim, 0.0, 1.0) + clamp(hum_sim, 0.0, 1.0)) * 0.5

    cx, cz := geo.octa_floor_div(world_x, ct.CHUNK_EDGE), geo.octa_floor_div(world_z, ct.CHUNK_EDGE)
    h_seed := pond_hash64(c.seed + 7919, face, cx, cz)
    if prob * 0.8 + pond_rand_f32(&h_seed) * 0.2 < 0.3 do return

    tree_type := Plant_Kind.Oak
    switch {
    case temp_c >= 18.0 && hum >= 0.6:  tree_type = .Jungle
    case temp_c >= 12.0 && hum >= 0.5:  tree_type = .Birch
    case temp_c >= 5.0  && hum >= 0.45: tree_type = .Oak
    case temp_c >= -1.5 && hum >= 0.45: tree_type = .Pine
    case: return
    }

    log_id, leaves_id := c.blocks.log, c.blocks.leaves
    if log_id == 0 || leaves_id == 0 do return

    trunk_height, crown_radius_base := 6, 3
    switch tree_type {
    case .Oak:    trunk_height = 6; crown_radius_base = 3
    case .Birch:  trunk_height = 5; crown_radius_base = 2
    case .Pine:   trunk_height = 8; crown_radius_base = 2
    case .Jungle: trunk_height = 5; crown_radius_base = 4
    case .Acacia: trunk_height = 4; crown_radius_base = 2
    case .Cherry: trunk_height = 6; crown_radius_base = 3
    }

    placed := false
    for i in 0 ..< 3 {
        radius := crown_radius_base - i
        ly := int(surface_y + i64(trunk_height) + i64(i) - chunk_y_min)
        if ly < 0 || ly >= ct.CHUNK_EDGE do continue
        for dx_tmp in -radius ..= radius {
            lx := center_x + dx_tmp
            if lx < 0 || lx >= ct.CHUNK_EDGE do continue
            for dz_tmp in -radius ..= radius {
                lz := center_z + dz_tmp
                if lz < 0 || lz >= ct.CHUNK_EDGE do continue
                if abs(dx_tmp) + abs(dz_tmp) <= radius {
                    if dx_tmp == 0 && dz_tmp == 0 && i == 0 do continue
                    cr.chunk_set_block(hdr, lx, ly, lz, leaves_id)
                    placed = true
                }
            }
        }
    }
    for i in 0 ..< trunk_height {
        ly := int(surface_y + 1 + i64(i) - chunk_y_min)
        if ly >= 0 && ly < ct.CHUNK_EDGE {
            cr.chunk_set_block(hdr, center_x, ly, center_z, log_id)
            placed = true
        }
    }
    if placed do hdr.flags |= ct.CHUNK_FLAG_DIRTY
}

world_gen_chunk_cascade :: proc(hdr: ^ct.Chunk_Header, c: ^Height_Cascade, sea_level: i32) {
    face, w_sheet := cascade_unpack_cw(hdr.coord.w)
    wc := geo.cube_wrap_cell_4d(face, i64(hdr.coord.x), i64(hdr.coord.z), w_sheet, HALF_CHUNKS)
    if !wc.ok {
        hdr.version = 0
        return
    }
    w_face := wc.face
    t := cascade_tile(c, CASCADE_STEPS, w_face, wc.x, wc.z)

    sea := i64(sea_level)
    chunk_y_min := i64(hdr.coord.y) * ct.CHUNK_EDGE
    chunk_y_max := chunk_y_min + ct.CHUNK_EDGE - 1

    surf_min := sea + i64(math.floor(t.min_h))
    surf_max := sea + i64(math.ceil(t.max_h))

    if chunk_y_min > surf_max && chunk_y_max <= sea {
        fill_solid_chunk(hdr, c.blocks.water)
        return
    }

    world_x, world_z := wc.x * ct.CHUNK_EDGE, wc.z * ct.CHUNK_EDGE
    check_rivers := c.rivers != nil && rv.river_chunk_may_have_rivers(c.rivers, w_face, world_x, world_z, ct.CHUNK_EDGE)

    bp := c.blocks
    if bp.stone == 0 do bp.stone = BLOCK_STONE
    if bp.dirt  == 0 do bp.dirt  = BLOCK_DIRT
    if bp.grass == 0 do bp.grass = BLOCK_GRASS

    pal := strata_from_palette(&c.blocks)
    sc: Chunk_Column_Scratch
    chunk_eval_columns(c, t, &pal, &c.blocks, w_face, world_x, world_z, sea, check_rivers, &sc)

    overh_pad := i64(math.ceil(sc.max_overh)) + 1
    if chunk_y_min > surf_max + overh_pad && chunk_y_min > sc.max_water_y {
        if chunk_y_min <= surf_max + PLANT_MAX_HEIGHT {
            world_gen_plants(hdr, c, sea_level, w_face, world_x, world_z, &pal, &sc)
            world_gen_ground_flora(hdr, c, sea_level, w_face, world_x, world_z, &sc)
        }
        hdr.version = 0
        return
    }

    cave_grid: [CAVE_GRID_EDGE * CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32
    has_caves := chunk_y_min <= surf_max - 2 && (sc.max_karst > 0.20 || sc.max_tect > 0.25)
    if has_caves do chunk_gen_3d_grid(w_face, world_x, chunk_y_min, world_z, CAVE_FREQUENCY, c.seed + 9113, &cave_grid)

    overh_grid: [CAVE_GRID_EDGE * CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32
    has_overh := sc.max_overh > 0.5 && chunk_y_max >= surf_min - overh_pad && chunk_y_min <= surf_max + overh_pad
    if has_overh do chunk_gen_3d_grid(w_face, world_x, chunk_y_min, world_z, OVERHANG_FREQUENCY, c.seed + 5151, &overh_grid)

    res_blocks: [len(Resource_Kind)]ct.Block
    res_grid: [len(Resource_Kind)][CAVE_GRID_EDGE * CAVE_GRID_EDGE]f32
    has_any_res := false
    if chunk_y_min <= surf_max - 5 {
        has_any_res = chunk_eval_ores(c, t, &c.blocks, w_face, sea, world_x, chunk_y_min, world_z, &res_blocks, &res_grid)
    }

    grid_idx :: #force_inline proc "contextless" (gx, gy, gz: int) -> int {
        return gx + gy * CAVE_GRID_EDGE + gz * CAVE_GRID_EDGE * CAVE_GRID_EDGE
    }

    ice_id := c.blocks.ice
    has_ice := ice_id != 0

    dirty := false
    for tz in 0 ..< ct.TILES_PER_EDGE {
        for ty in 0 ..< ct.TILES_PER_EDGE {
            for tx in 0 ..< ct.TILES_PER_EDGE {
                tile_y_min := chunk_y_min + i64(ty * ct.TILE_EDGE)
                if tile_y_min > surf_max + overh_pad && tile_y_min > sc.max_water_y do continue

                c000, c100, c010, c110, c001, c101, c011, c111: f32
                tile_may_have_cave := false
                if has_caves && tile_y_min <= surf_max {
                    c000 = cave_grid[grid_idx(tx, ty, tz)];     c100 = cave_grid[grid_idx(tx + 1, ty, tz)]
                    c010 = cave_grid[grid_idx(tx, ty + 1, tz)]; c110 = cave_grid[grid_idx(tx + 1, ty + 1, tz)]
                    c001 = cave_grid[grid_idx(tx, ty, tz + 1)]; c101 = cave_grid[grid_idx(tx + 1, ty, tz + 1)]
                    c011 = cave_grid[grid_idx(tx, ty + 1, tz + 1)]; c111 = cave_grid[grid_idx(tx + 1, ty + 1, tz + 1)]
                    min_c := min(min(min(c000, c100), min(c010, c110)), min(min(c001, c101), min(c011, c111)))
                    max_c := max(max(max(c000, c100), max(c010, c110)), max(max(c001, c101), max(c011, c111)))
                    tile_may_have_cave = min_c <= 0.28 && max_c >= -0.28
                }

                o000, o100, o010, o110, o001, o101, o011, o111: f32
                if has_overh {
                    o000 = overh_grid[grid_idx(tx, ty, tz)];     o100 = overh_grid[grid_idx(tx + 1, ty, tz)]
                    o010 = overh_grid[grid_idx(tx, ty + 1, tz)]; o110 = overh_grid[grid_idx(tx + 1, ty + 1, tz)]
                    o001 = overh_grid[grid_idx(tx, ty, tz + 1)]; o101 = overh_grid[grid_idx(tx + 1, ty, tz + 1)]
                    o011 = overh_grid[grid_idx(tx, ty + 1, tz + 1)]; o111 = overh_grid[grid_idx(tx + 1, ty + 1, tz + 1)]
                }

                slot := cr.morton_encode_3d(u32(tx), u32(ty), u32(tz))
                tile := &hdr.tiles[slot]

                for oz in 0 ..< ct.TILE_EDGE {
                    lz := tz * ct.TILE_EDGE + oz
                    fz := f32(oz) * 0.25
                    for oy in 0 ..< ct.TILE_EDGE {
                        gy := tile_y_min + i64(oy)
                        fy, fy_above := f32(oy) * 0.25, f32(oy + 1) * 0.25
                        for ox in 0 ..< ct.TILE_EDGE {
                            lx := tx * ct.TILE_EDGE + ox
                            fx := f32(ox) * 0.25
                            cidx := lx + lz * ct.CHUNK_EDGE
                            surface_y, water_y, ov_amp := sc.surf[cidx], sc.water_y[cidx], sc.overhang[cidx]

                            is_solid := gy <= surface_y
                            above_solid := (gy + 1) <= surface_y
                            if has_overh && ov_amp > 0.5 && abs(gy - surface_y) <= overh_pad {
                                ov_cur   := trilerp_grid(o000, o100, o010, o110, o001, o101, o011, o111, fx, fy, fz)
                                ov_above := trilerp_grid(o000, o100, o010, o110, o001, o101, o011, o111, fx, fy_above, fz)
                                is_solid    = (f32(surface_y - gy)     + ov_cur   * ov_amp) >= 0.0
                                above_solid = (f32(surface_y - gy - 1) + ov_above * ov_amp) >= 0.0
                            }

                            b: ct.Block
                            if !is_solid {
                                if gy <= water_y {
                                    b = ice_id if (gy == water_y && has_ice && sc.temp_c[cidx] < -1.5) else c.blocks.water
                                }
                            } else if !above_solid {
                                if sc.slope[cidx] > SLOPE_CLIFF_START {
                                    b = rock_kind_to_block(&pal, geo.geo_pick_rock_kind(&sc.geo_cols[cidx], w_face, world_x + i64(lx), gy, world_z + i64(lz), surface_y))
                                } else {
                                    b = sc.top[cidx]
                                }
                            } else if gy > surface_y - 4 && sc.slope[cidx] <= SLOPE_SCREE_START {
                                b = sc.filler[cidx]
                            } else {
                                gx, gz := world_x + i64(lx), world_z + i64(lz)
                                b = rock_kind_to_block(&pal, geo.geo_pick_rock_kind(&sc.geo_cols[cidx], w_face, gx, gy, gz, surface_y))

                                if tile_may_have_cave && gy <= surface_y - 4 && (surface_y >= water_y || gy < surface_y - 6) {
                                    cave_val := abs(trilerp_grid(c000, c100, c010, c110, c001, c101, c011, c111, fx, fy, fz))
                                    threshold := 0.04 + sc.karst[cidx] * 0.09 + t.tect[cidx] * 0.05
                                    if cave_val < threshold do b = BLOCK_AIR
                                }

                                if b != BLOCK_AIR && has_any_res {
                                    h32 := (u32(w_face) * 2654435761) ~ (u32(gx) * 73856093) ~ (u32(gy) * 19349663) ~ (u32(gz) * 83492791)
                                    roll := f32(h32 & 0xFF) / 255.0
                                    if ore, ok := chunk_sample_ore_block(tx, tz, ox, oz, surface_y - gy, roll, &res_blocks, &res_grid); ok {
                                        b = ore
                                    }
                                }
                            }

                            if b != BLOCK_AIR {
                                tile.blocks[ox + oy * ct.TILE_EDGE + oz * ct.TILE_EDGE * ct.TILE_EDGE] = b
                                dirty = true
                            }
                        }
                    }
                }
            }
        }
    }

    if dirty do hdr.flags |= ct.CHUNK_FLAG_DIRTY
    if chunk_y_max >= surf_min && chunk_y_min <= surf_max + PLANT_MAX_HEIGHT {
        world_gen_plants(hdr, c, sea_level, w_face, world_x, world_z, &pal, &sc)
        world_gen_ground_flora(hdr, c, sea_level, w_face, world_x, world_z, &sc)
    }
    hdr.version = 0
}

world_gen_ground_flora :: proc(
hdr: ^ct.Chunk_Header,
c: ^Height_Cascade,
sea: i32,
face: geo.Cube_Face,
world_x, world_z: i64,
sc: ^Chunk_Column_Scratch,
) {
    tg_id := c.blocks.tall_grass
    if tg_id == 0 do return

    chunk_y_min := i64(hdr.coord.y) * ct.CHUNK_EDGE
    chunk_y_max := chunk_y_min + ct.CHUNK_EDGE - 1
    placed := false

    for lz in 0 ..< ct.CHUNK_EDGE {
        for lx in 0 ..< ct.CHUNK_EDGE {
            cidx := lx + lz * ct.CHUNK_EDGE
            surface_y := sc.surf[cidx]
            target_y  := surface_y + 1
            if target_y < chunk_y_min || target_y > chunk_y_max do continue
            if surface_y <= i64(sea) || surface_y < sc.water_y[cidx] do continue
            if sc.top[cidx] != c.blocks.grass do continue
            if sc.slope[cidx] > SLOPE_SCREE_START || sc.overhang[cidx] > 0.5 do continue

            temp_c := sc.temp_c[cidx]
            hum    := clamp(sc.geo_cols[cidx].humidity, 0.0, 1.0)
            if temp_c < 4.0 || temp_c > 34.0 || hum < 0.25 do continue

            ly := int(target_y - chunk_y_min)
            if cr.chunk_get_block(hdr, lx, ly, lz) != BLOCK_AIR do continue

            gx, gz := world_x + i64(lx), world_z + i64(lz)
            h := pond_hash64(c.seed + 54321, face, gx, gz)
            prob := clamp(0.08 + hum * 0.28, 0.05, 0.38)
            if pond_rand_f32(&h) < prob {
                cr.chunk_set_block(hdr, lx, ly, lz, tg_id)
                placed = true
            }
        }
    }
    if placed do hdr.flags |= ct.CHUNK_FLAG_DIRTY
}

world_gen_chunk :: proc(hdr: ^ct.Chunk_Header, params: ^World_Gen_Params) {
    if params.cascade != nil {
        world_gen_chunk_cascade(hdr, params.cascade, params.sea_level)
        return
    }

    heightmap: [ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32
    world_x, world_z, world_y := hdr.coord.x * ct.CHUNK_EDGE, hdr.coord.z * ct.CHUNK_EDGE, hdr.coord.y * ct.CHUNK_EDGE

    ns_gen.simplex2_grid(
    heightmap[:],
    f32(f64(world_x) * f64(params.frequency)),
    f32(f64(world_z) * f64(params.frequency)),
    ct.CHUNK_EDGE, ct.CHUNK_EDGE,
    params.frequency, params.frequency,
    params.seed,
    )

    b_stone := params.blocks.stone != 0 ? params.blocks.stone : BLOCK_STONE
    b_dirt  := params.blocks.dirt  != 0 ? params.blocks.dirt  : BLOCK_DIRT
    b_grass := params.blocks.grass != 0 ? params.blocks.grass : BLOCK_GRASS

    dirty := false
    for lz in 0 ..< ct.CHUNK_EDGE {
        for lx in 0 ..< ct.CHUNK_EDGE {
            surface_y := i32(params.base_height + heightmap[lx + lz * ct.CHUNK_EDGE] * params.height_amp)
            for ly in 0 ..< ct.CHUNK_EDGE {
                gy := world_y + i32(ly)
                block: ct.Block
                switch {
                case gy > surface_y:     block = BLOCK_AIR
                case gy == surface_y:    block = b_grass
                case gy > surface_y - 4: block = b_dirt
                case:                    block = b_stone
                }
                if block != BLOCK_AIR {
                    cr.chunk_set_block(hdr, lx, ly, lz, block)
                    dirty = true
                }
            }
        }
    }
    if dirty do hdr.flags |= ct.CHUNK_FLAG_DIRTY
    hdr.version = 0
}

// ============================================================================
// Исполняемый код, ранее лежавший в Data.odin (слой Data не содержит процедур, п. 2.1)
// ============================================================================

cascade_unpack_cw :: #force_inline proc "contextless" (cw: i32) -> (face: geo.Cube_Face, w_sheet: i32) {
    raw_f := geo.octa_floor_div(i64(cw), geo.W_FACE_STRIDE_CHUNKS)
    w_sheet = cw - i32(raw_f) * geo.W_FACE_STRIDE_CHUNKS
    f_idx := ((raw_f % geo.CUBE_FACE_COUNT) + geo.CUBE_FACE_COUNT) % geo.CUBE_FACE_COUNT
    face = geo.Cube_Face(f_idx)
    return
}

cascade_spacing :: #force_inline proc "contextless" (level: int) -> i64 {
    return geo.WORLD_SEGMENT_EDGE >> uint(CASCADE_SHIFT * level)
}

cascade_half_cells :: #force_inline proc "contextless" (level: int) -> i64 {
    return geo.CUBE_FACE_HALF / cascade_spacing(level)
}

cascade_amplitude :: proc(level: int) -> f64 {
    return CASCADE_BASE_AMPLITUDE * math.pow(f64(CASCADE_RATIO), -CASCADE_HURST * f64(level - 1))
}

smooth_terrace_f32 :: #force_inline proc "contextless" (h, step: f32) -> f32 {
    scaled := h / step
    base   := math.floor(scaled)
    frac   := scaled - base
    shelf  := geo.smoothstep_f32(0.68, 0.98, frac)
    return (base + shelf) * step
}

landform_shape_detail :: #force_inline proc "contextless" (n, lf, rp, tp: f32) -> (detail_out, amp_scale: f32) {
    orogeny   := geo.smoothstep_f32(0.22, 0.60, max(rp, tp))
    w_crag    := geo.smoothstep_f32(0.15, 0.45, lf) * orogeny
    w_terrace := clamp(geo.smoothstep_f32(-0.20, 0.25, lf) - w_crag, 0.0, 1.0) * orogeny
    w_plain   := clamp(1.0 - w_crag - w_terrace, 0.0, 1.0)

    ridged := 1.0 - 2.0 * abs(n)
    detail_out = n * (1.0 - w_crag * 0.75) + ridged * (w_crag * 0.75)
    amp_scale  = w_plain * 0.65 + w_terrace * 0.92 + w_crag * 1.28
    return
}

pond_hash64 :: #force_inline proc "contextless" (seed: i32, face: geo.Cube_Face, cx, cz: i64) -> u64 {
    z := u64(seed) * 0x9E3779B97F4A7C15
    z ~= u64(face) * 0x517CC1B727220A95
    z ~= u64(cx)   * 0x94D049BB133111EB
    z ~= u64(cz)   * 0xD6E8FEB86659FD93
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    return z ~ (z >> 31)
}

pond_rand_f32 :: #force_inline proc "contextless" (h: ^u64) -> f32 {
    h^ = (h^ ~ (h^ >> 30)) * 0xBF58476D1CE4E5B9
    return f32(h^ & 0xFFFFFF) / f32(0x1000000)
}

trilerp_grid :: #force_inline proc "contextless" (v000, v100, v010, v110, v001, v101, v011, v111, fx, fy, fz: f32) -> f32 {
    a00 := v000 + (v100 - v000) * fx
    a10 := v010 + (v110 - v010) * fx
    a01 := v001 + (v101 - v001) * fx
    a11 := v011 + (v111 - v011) * fx
    b0  := a00 + (a10 - a00) * fy
    b1  := a01 + (a11 - a01) * fy
    return b0 + (b1 - b0) * fz
}

rock_kind_to_block :: #force_inline proc "contextless" (pal: ^Rock_Strata_Palette, rk: geo.Rock_Kind) -> ct.Block {
    switch rk {
    case .Granite:   return pal.granite
    case .Shale:     return pal.shale
    case .Limestone: return pal.limestone
    case .Sandstone: return pal.sandstone
    case .Basalt:    return pal.basalt
    case .Gravel:    return pal.gravel
    }
    return pal.granite
}

resource_to_geo :: #force_inline proc "contextless" (k: Resource_Kind) -> geo.Mineral_Kind {
    switch k {
    case .Iron:   return .Iron_BIF
    case .Coal:   return .Coal_Bituminous
    case .Copper: return .Copper_Porph
    case .Gold:   return .Gold_Vein
    case .Sulfur: return .Sulfur_Volcanic
    }
    return .Iron_BIF
}
