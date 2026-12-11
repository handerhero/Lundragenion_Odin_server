package geologial

import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"
import ts "../../../../AspidTS/aspid_tasks"

// =============================================================================
// ORCHESTRATION: Координация Task_Scheduler для 6-гранной кубосферы:
//   - многопоточная планетарная PDE-диффузия рельефа L1 со сшивкой через рёбра куба,
//   - параллельная сборка L1 -> L1b -> (L2 || L4) -> L3 -> L5,
//   - высокоуровневый запуск geo_setup_or_load.
// =============================================================================

@(private = "file")
Row_Scratch :: struct {
    vx, vy, vz:  []f32,
    px, py, pz:  []f32,
    tmp:         []f32,
    wx, wy, wz:  []f32,
    crust_macro: []f32,
    crust_rough: []f32,
    belt_n:      []f32,
    ridge_n:     []f32,
    rough:       []f32,
    temp:        []f32,
    humid:       []f32,
    karst:       []f32,
    n_hydro:     []f32,
    n_eh:        []f32,
    n_ph:        []f32,
    n_silica:    []f32,
    n_sal:       []f32,
    n_plume:     []f32,
}

@(private = "file")
scratch_make :: proc(max_cols: int) -> Row_Scratch {
    return Row_Scratch{
        vx          = make([]f32, max_cols),
        vy          = make([]f32, max_cols),
        vz          = make([]f32, max_cols),
        px          = make([]f32, max_cols),
        py          = make([]f32, max_cols),
        pz          = make([]f32, max_cols),
        tmp         = make([]f32, max_cols),
        wx          = make([]f32, max_cols),
        wy          = make([]f32, max_cols),
        wz          = make([]f32, max_cols),
        crust_macro = make([]f32, max_cols),
        crust_rough = make([]f32, max_cols),
        belt_n      = make([]f32, max_cols),
        ridge_n     = make([]f32, max_cols),
        rough       = make([]f32, max_cols),
        temp        = make([]f32, max_cols),
        humid       = make([]f32, max_cols),
        karst       = make([]f32, max_cols),
        n_hydro     = make([]f32, max_cols),
        n_eh        = make([]f32, max_cols),
        n_ph        = make([]f32, max_cols),
        n_silica    = make([]f32, max_cols),
        n_sal       = make([]f32, max_cols),
        n_plume     = make([]f32, max_cols),
    }
}

@(private = "file")
scratch_destroy :: proc(s: ^Row_Scratch) {
    delete(s.vx); delete(s.vy); delete(s.vz)
    delete(s.px); delete(s.py); delete(s.pz)
    delete(s.tmp)
    delete(s.wx); delete(s.wy); delete(s.wz)
    delete(s.crust_macro); delete(s.crust_rough); delete(s.belt_n)
    delete(s.ridge_n); delete(s.rough)
    delete(s.temp); delete(s.humid); delete(s.karst)
    delete(s.n_hydro); delete(s.n_eh); delete(s.n_ph)
    delete(s.n_silica); delete(s.n_sal); delete(s.n_plume)
}

@(private = "file")
fill_sphere_coords_row :: proc(s: ^Row_Scratch, face: Cube_Face, edge, half, step, row: int) {
    sz := i64(row) - i64(half)
    f_step := f64(step)
    for col in 0 ..< edge {
        sx := i64(col) - i64(half)
        u, w := cube_norm((f64(sx) + 0.5) * f_step, (f64(sz) + 0.5) * f_step)
        v := cube_decode(face, u, w)
        s.vx[col], s.vy[col], s.vz[col] = f32(v[0]), f32(v[1]), f32(v[2])
    }
}

@(private = "file")
Diffusion_Ctx :: struct {
    m:        ^Planet_Geo_Map,
    h_in:     []f32,
    h_out:    []f32,
    flow_in:  []f32,
    flow_out: []f32,
    sed_in:   []f32,
    sed_out:  []f32,
    step_idx: int,
}

@(private = "file")
sample_l1_f32 :: #force_inline proc "contextless" (buf: []f32, face: Cube_Face, x, z: int) -> f32 {
    if x >= 0 && x < L1_EDGE && z >= 0 && z < L1_EDGE {
        return buf[int(face) * L1_FACE_COUNT + z * L1_EDGE + x]
    }
    w := cube_wrap_cell(face, i64(x - L1_HALF), i64(z - L1_HALF), L1_HALF)
    if !w.ok do return 0.0
    return buf[l1_idx(w.face, w.x, w.z)]
}

@(private = "file")
Gen_Ctx :: struct {
    m:         ^Planet_Geo_Map,
    plates:    ^[TECTONIC_PLATE_COUNT]Tectonic_Plate,
    noise:     Geo_Noise_API,
    seed:      i32,
    sea_bias:  f32,
    planet:    Geo_Planet_Params,
    scratches: []Row_Scratch,
}

@(private = "file")
Feature_Item :: struct {
    morton: u64,
    feat:   Geo_Feature,
    attr:   Geo_Feature_Attr,
    state:  u8,
}

@(private = "file")
L5_Ctx :: struct {
    m:          ^Planet_Geo_Map,
    seed:       i32,
    planet:     Geo_Planet_Params,
    per_thread: [][dynamic]Feature_Item,
}

@(private = "file")
l5_hash64 :: #force_inline proc "contextless" (seed: i32, face: Cube_Face, x, z, salt: i64) -> u64 {
    h := u64(seed) * 0x9E3779B97F4A7C15
    h ~= u64(face) * 0x517CC1B727220A95
    h ~= u64(x)    * 0x94D049BB133111EB
    h ~= u64(z)    * 0xD6E8FEB86659FD93
    h ~= u64(salt) * 0xBF58476D1CE4E5B9
    h = (h ~ (h >> 30)) * 0xBF58476D1CE4E5B9
    h = (h ~ (h >> 27)) * 0x94D049BB133111EB
    return h ~ (h >> 31)
}

@(private = "file")
l5_rand_f32 :: #force_inline proc "contextless" (h: ^u64) -> f32 {
    h^ = (h^ ~ (h^ >> 30)) * 0xBF58476D1CE4E5B9
    return f32(h^ & 0xFFFFFF) / f32(0x1000000)
}

// --- Фаза 1b: Планетарная диффузия рельефа L1 (6 x 1024x1024) ---

geo_diffuse_terrain_l1 :: proc(m: ^Planet_Geo_Map, sched: ^ts.Task_Scheduler, seed: i32) {
    _ = seed
    if m == nil || sched == nil do return

    TOTAL_ROWS :: CUBE_FACE_COUNT * L1_EDGE
    h_a    := make([]f32, L1_COUNT)
    h_b    := make([]f32, L1_COUNT)
    flow_a := make([]f32, L1_COUNT)
    flow_b := make([]f32, L1_COUNT)
    sed_a  := make([]f32, L1_COUNT)
    sed_b  := make([]f32, L1_COUNT)
    defer {
        delete(h_a); delete(h_b)
        delete(flow_a); delete(flow_b)
        delete(sed_a); delete(sed_b)
    }

    ctx := Diffusion_Ctx{
        m        = m,
        h_in     = h_a,
        h_out    = h_b,
        flow_in  = flow_a,
        flow_out = flow_b,
        sed_in   = sed_a,
        sed_out  = sed_b,
    }

    t_init: ts.Task_Set
    ts.task_set_init(&t_init, TOTAL_ROWS, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Diffusion_Ctx)(raw)
        for row_g in int(start) ..< int(end) {
            off := row_g * L1_EDGE
            for col in 0 ..< L1_EDGE {
                idx := off + col
                h := elev_decode(c.m.elev[idx])
                c.h_in[idx]    = h
                c.flow_in[idx] = 1.0 if h > 0.0 else 0.0
                c.sed_in[idx]  = 0.0
            }
        }
    }, &ctx, min_range = 16, priority = .High)
    ts.sched_add_task_set(sched, &t_init)
    ts.sched_wait_for_task(sched, &t_init.base)

    for step in 0 ..< DIFFUSION_L1_STEPS {
        ctx.step_idx = step

        for _ in 0 ..< DIFFUSION_FLOW_PASSES {
            t_flow: ts.Task_Set
            ts.task_set_init(&t_flow, TOTAL_ROWS, proc(start, end, tid: u32, raw: rawptr) {
                c := (^Diffusion_Ctx)(raw)
                for row_g in int(start) ..< int(end) {
                    face := Cube_Face(row_g / L1_EDGE)
                    row  := row_g % L1_EDGE
                    off  := row_g * L1_EDGE
                    for col in 0 ..< L1_EDGE {
                        idx := off + col
                        hc := c.h_in[idx]
                        if hc <= 0.0 {
                            c.flow_out[idx] = 0.0
                            continue
                        }

                        acc: f32 = 1.0
                        for dz in -1 ..= 1 {
                            for dx in -1 ..= 1 {
                                if dx == 0 && dz == 0 do continue
                                nx := col + dx
                                nz := row + dz
                                hn := sample_l1_f32(c.h_in, face, nx, nz)
                                if hn > hc {
                                    w := cube_wrap_cell(face, i64(nx - L1_HALF), i64(nz - L1_HALF), L1_HALF)
                                    fn := c.flow_in[l1_idx(w.face, w.x, w.z)] if w.ok else f32(0.0)
                                    dh := hn - hc
                                    w_dir := f32(0.22) if (dx == 0 || dz == 0) else f32(0.14)
                                    acc += fn * w_dir * clamp(dh / 80.0, 0.05, 1.0)
                                }
                            }
                        }
                        c.flow_out[idx] = min(acc, 64.0)
                    }
                }
            }, &ctx, min_range = 16, priority = .High)
            ts.sched_add_task_set(sched, &t_flow)
            ts.sched_wait_for_task(sched, &t_flow.base)
            ctx.flow_in, ctx.flow_out = ctx.flow_out, ctx.flow_in
        }

        t_diff: ts.Task_Set
        ts.task_set_init(&t_diff, TOTAL_ROWS, proc(start, end, tid: u32, raw: rawptr) {
            c := (^Diffusion_Ctx)(raw)
            dt := f32(0.14) * (1.0 - f32(c.step_idx) * 0.08)

            for row_g in int(start) ..< int(end) {
                face := Cube_Face(row_g / L1_EDGE)
                row  := row_g % L1_EDGE
                off  := row_g * L1_EDGE
                interior_z := row > 0 && row < L1_EDGE - 1
                for col in 0 ..< L1_EDGE {
                    idx := off + col
                    hc := c.h_in[idx]

                    hl, hr, hu, hd, hlu, hru, hld, hrd: f32
                    if interior_z && col > 0 && col < L1_EDGE - 1 {
                        hl  = c.h_in[idx - 1]
                        hr  = c.h_in[idx + 1]
                        hu  = c.h_in[idx - L1_EDGE]
                        hd  = c.h_in[idx + L1_EDGE]
                        hlu = c.h_in[idx - L1_EDGE - 1]
                        hru = c.h_in[idx - L1_EDGE + 1]
                        hld = c.h_in[idx + L1_EDGE - 1]
                        hrd = c.h_in[idx + L1_EDGE + 1]
                    } else {
                        hl  = sample_l1_f32(c.h_in, face, col - 1, row)
                        hr  = sample_l1_f32(c.h_in, face, col + 1, row)
                        hu  = sample_l1_f32(c.h_in, face, col,     row - 1)
                        hd  = sample_l1_f32(c.h_in, face, col,     row + 1)
                        hlu = sample_l1_f32(c.h_in, face, col - 1, row - 1)
                        hru = sample_l1_f32(c.h_in, face, col + 1, row - 1)
                        hld = sample_l1_f32(c.h_in, face, col - 1, row + 1)
                        hrd = sample_l1_f32(c.h_in, face, col + 1, row + 1)
                    }

                    gx := (hr - hl) * 0.5
                    gz := (hd - hu) * 0.5
                    grad2 := gx*gx + gz*gz
                    grad  := math.sqrt(grad2)

                    lap_card := (hl + hr + hu + hd) - 4.0 * hc
                    lap_diag := (hlu + hru + hld + hrd) - 4.0 * hc
                    lap_iso  := lap_card * 0.70 + lap_diag * 0.30

                    tect := f32(c.m.tectonic[idx]) / 255.0

                    lap_tan: f32 = lap_iso
                    if grad > 1e-3 {
                        nx := gx / grad
                        nz := gz / grad
                        hxx := hl - 2.0 * hc + hr
                        hzz := hu - 2.0 * hc + hd
                        hxz := (hrd - hru - hld + hlu) * 0.25
                        d_nn := hxx * nx * nx + 2.0 * hxz * nx * nz + hzz * nz * nz
                        d_tt := (hxx + hzz) - d_nn
                        k_ridge := 120.0 + 180.0 * tect
                        pm := 1.0 / (1.0 + grad2 / (k_ridge * k_ridge))
                        lap_tan = d_tt * 0.85 + d_nn * (0.15 + 0.70 * pm)
                    }

                    coastal_k: f32 = 1.0
                    if hc > -320.0 && hc < 40.0 {
                        coastal_k = 1.45
                    } else if hc < -320.0 {
                        coastal_k = 1.15
                    }
                    rock_resist := 1.0 - 0.55 * tect

                    talus_flux: f32 = 0.0
                    talus_lim := DIFFUSION_TALUS_MAX_DH * (0.75 + 0.50 * tect)
                    for nh in ([4]f32{hl, hr, hu, hd}) {
                        dh := nh - hc
                        if abs(dh) > talus_lim {
                            excess := dh - talus_lim if dh > 0 else dh + talus_lim
                            talus_flux += excess * 0.16
                        }
                    }

                    sed_inflow: f32 = 0.0
                    if hl > hc do sed_inflow += sample_l1_f32(c.sed_in, face, col - 1, row) * 0.18
                    if hr > hc do sed_inflow += sample_l1_f32(c.sed_in, face, col + 1, row) * 0.18
                    if hu > hc do sed_inflow += sample_l1_f32(c.sed_in, face, col, row - 1) * 0.18
                    if hd > hc do sed_inflow += sample_l1_f32(c.sed_in, face, col, row + 1) * 0.18

                    fluvial_dh: f32 = 0.0
                    sed_cur := c.sed_in[idx] * 0.65 + sed_inflow
                    if hc > 0.0 {
                        flow := c.flow_in[idx]
                        stream_power := math.sqrt(flow) * grad
                        erode := min(hc * 0.08, 0.018 * stream_power * (1.0 - 0.35 * tect))
                        plain_k := 1.0 - smoothstep_f32(18.0, 95.0, grad)
                        deposit := min(sed_cur * 0.35, 18.0) * plain_k
                        fluvial_dh = deposit - erode
                        c.sed_out[idx] = clamp(sed_cur + erode * 0.65 - deposit, 0.0, 120.0)
                    } else {
                        shelf_k := 1.0 - smoothstep_f32(-350.0, -5.0, hc)
                        deposit := sed_cur * 0.40 * (1.0 - shelf_k * 0.6)
                        fluvial_dh = deposit * 0.35
                        c.sed_out[idx] = clamp(sed_cur * 0.60 - deposit, 0.0, 120.0)
                    }

                    dh_total := dt * (lap_tan * coastal_k * rock_resist + talus_flux) + fluvial_dh
                    c.h_out[idx] = clamp(hc + dh_total, -MAX_OCEAN_DEPTH * 1.25, MAX_MOUNTAIN_UPLIFT * 1.15)
                }
            }
        }, &ctx, min_range = 16, priority = .High)
        ts.sched_add_task_set(sched, &t_diff)
        ts.sched_wait_for_task(sched, &t_diff.base)

        ctx.h_in, ctx.h_out     = ctx.h_out, ctx.h_in
        ctx.sed_in, ctx.sed_out = ctx.sed_out, ctx.sed_in
    }

    t_store: ts.Task_Set
    ts.task_set_init(&t_store, TOTAL_ROWS, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Diffusion_Ctx)(raw)
        for row_g in int(start) ..< int(end) {
            off := row_g * L1_EDGE
            for col in 0 ..< L1_EDGE {
                idx := off + col
                c.m.elev[idx] = elev_encode(c.h_in[idx])
            }
        }
    }, &ctx, min_range = 16, priority = .High)
    ts.sched_add_task_set(sched, &t_store)
    ts.sched_wait_for_task(sched, &t_store.base)
}

// --- Фаза 6: Параллельная генерация объектов L5 и CSR-индекса по 6 граням ---

@(private = "file")
geo_generate_features_parallel :: proc(m: ^Planet_Geo_Map, sched: ^ts.Task_Scheduler, seed: i32, planet: Geo_Planet_Params) {
    geo_map_clear_features(m)

    n_threads := int(ts.scheduler_num_threads(sched))
    per_thread := make([][dynamic]Feature_Item, n_threads)
    for i in 0 ..< n_threads {
        per_thread[i] = make([dynamic]Feature_Item, 0, 8192)
    }
    defer {
        for &arr in per_thread do delete(arr)
        delete(per_thread)
    }

    l5_ctx := L5_Ctx{
        m          = m,
        seed       = seed,
        planet     = planet,
        per_thread = per_thread,
    }

    TOTAL_L3_ROWS :: CUBE_FACE_COUNT * L3_EDGE
    tf: ts.Task_Set
    ts.task_set_init(&tf, TOTAL_L3_ROWS, proc(start, end, tid: u32, raw: rawptr) {
        c := (^L5_Ctx)(raw)
        out := &c.per_thread[tid]
        gm := c.m
        scores: [NUM_MINERALS]f32

        for row_g in int(start) ..< int(end) {
            face := Cube_Face(row_g / L3_EDGE)
            row  := row_g % L3_EDGE
            fi   := int(face)
            bz   := i64(row) - L3_HALF

            l1_r := row * 4 + 2
            l2_r := row * 2 + 1
            l4_r := row / 2
            for col in 0 ..< L3_EDGE {
                bx := i64(col) - L3_HALF
                i1 := fi * L1_FACE_COUNT + l1_r * L1_EDGE + col * 4 + 2
                i2 := fi * L2_FACE_COUNT + l2_r * L2_EDGE + col * 2 + 1
                i3 := fi * L3_FACE_COUNT + row  * L3_EDGE + col
                i4 := fi * L4_FACE_COUNT + l4_r * L4_EDGE + col / 2

                elev_m  := elev_decode(gm.elev[i1])
                tect    := f32(gm.tectonic[i1])       / 255.0
                rough   := f32(gm.roughness[i2])      / 255.0
                magma   := f32(gm.magmatism[i2])      / 255.0
                sed     := f32(gm.sediment[i2])       / 255.0
                meta    := f32(gm.metamorph[i2])      / 255.0
                age     := f32(gm.crust_age[i2])      / 255.0
                fetch   := f32(gm.ocean_fetch[i3])    / 255.0
                fert    := f32(gm.soil_fertility[i3]) / 255.0
                humid   := f32(gm.humidity[i4])       / 255.0
                karst   := f32(gm.karst[i4])          / 255.0
                temp_dc := f32(gm.temp_delta[i4])     * 0.25

                op := gm.ore_packed[i3]
                u_hyd := f32(op.u_hyd)  / 31.0
                u_eh  := f32(op.redox)  / 63.0
                u_ph  := f32(op.ph_alk) / 63.0
                u_sil := f32(op.silica) / 63.0
                u_sal := f32(op.u_sal)  / 7.0
                u_plm := f32(op.plume)  / 63.0

                hydro, redox, ph_alk, silica, sal, plume := reconstruct_ore_factors(
                u_hyd, u_eh, u_ph, u_sil, u_sal, u_plm,
                elev_m, fetch, magma, meta, sed, humid,
                )

                base_x   := bx * L3_STEP
                base_z   := bz * L3_STEP
                center_x := base_x + L3_STEP / 2
                center_z := base_z + L3_STEP / 2

                temp_c := climate_sea_level_temperature(c.planet, face, center_x, center_z) + temp_dc - max(f32(0.0), elev_m) * CLIMATE_LAPSE_RATE
                factors := geo_build_factors_array(
                elev_m, fetch, tect, rough, magma, sed, meta, age,
                humid, temp_c, karst, fert,
                hydro, redox, ph_alk, silica, sal, plume,
                )

                eval_all_minerals_2d(&factors, face, center_x, center_z, &scores)
                h := l5_hash64(c.seed, face, bx, bz, 0xA11CE)

                is_deep_sea := elev_m < -120.0
                for k in Mineral_Kind {
                    sc := scores[int(k)]
                    if sc < 0.34 do continue

                    if is_deep_sea {
                        #partial switch k {
                        case .Manganese_Nod, .Phosphate_Marine, .Cobalt_Crust, .Helium3_Clathrate, .Oil_Shelf, .Natural_Gas:
                        case: continue
                        }
                    }

                    spawn_prob := clamp((sc - 0.24) * 0.26, 0.0, 0.45)
                    if l5_rand_f32(&h) > spawn_prob do continue

                    gx := base_x + i64(l5_rand_f32(&h) * f32(L3_STEP))
                    gz := base_z + i64(l5_rand_f32(&h) * f32(L3_STEP))
                    wx_q := geo_block_to_wq(gx)
                    wz_q := geo_block_to_wq(gz)

                    rule := MINERAL_TABLE[k]
                    fkind := Geo_Feature_Kind.Phenomenon if rule.tier == .Exotic else Geo_Feature_Kind.Ore_Deposit

                    depth_f := f32(rule.depth_min) + l5_rand_f32(&h) * f32(max(i16(1), rule.depth_max - rule.depth_min))
                    wy_rel  := geo_wy_rel_pack(-depth_f)
                    rad_q   := u8(clamp(int(4.0 + l5_rand_f32(&h) * 16.0), 1, 31))

                    append(out, Feature_Item{
                        morton = morton_face_2d(face, wx_q, wz_q),
                        feat   = Geo_Feature{
                            fkind    = fkind,
                            sub_id   = u16(k),
                            face     = face,
                            wx_q     = wx_q,
                            wz_q     = wz_q,
                            wy_rel   = wy_rel,
                            radius_q = rad_q,
                        },
                        attr = Geo_Feature_Attr{
                            intensity = u8(clamp(int(sc * 31.0), 8, 31)),
                            shape     = u8(l5_rand_f32(&h) * 3.99),
                        },
                        state = 255,
                    })
                }

                if elev_m >= 3.0 && elev_m < 1400.0 {
                    iron_sc := max(scores[int(Mineral_Kind.Iron_BIF)], scores[int(Mineral_Kind.Iron_Skarn)])
                    gold_sc := max(scores[int(Mineral_Kind.Gold_Placer)], scores[int(Mineral_Kind.Gold_Vein)])
                    copp_sc := max(scores[int(Mineral_Kind.Native_Copper)], scores[int(Mineral_Kind.Copper_Porph)])

                    if max(iron_sc, max(gold_sc, copp_sc)) > 0.50 && l5_rand_f32(&h) < 0.25 {
                        gx := base_x + i64(l5_rand_f32(&h) * f32(L3_STEP))
                        gz := base_z + i64(l5_rand_f32(&h) * f32(L3_STEP))
                        wx_q, wz_q := geo_block_to_wq(gx), geo_block_to_wq(gz)
                        append(out, Feature_Item{
                            morton = morton_face_2d(face, wx_q, wz_q),
                            feat   = Geo_Feature{
                                fkind    = .Mine_Struct,
                                sub_id   = u16(int(l5_rand_f32(&h) * 8.0)),
                                face     = face,
                                wx_q     = wx_q,
                                wz_q     = wz_q,
                                wy_rel   = 48,
                                radius_q = 4,
                            },
                            attr  = Geo_Feature_Attr{intensity = 24, shape = 0},
                            state = 255,
                        })
                    }

                    if fert > 0.35 && rough < 0.65 && elev_m < 420.0 && l5_rand_f32(&h) < 0.30 {
                        gx := base_x + i64(l5_rand_f32(&h) * f32(L3_STEP))
                        gz := base_z + i64(l5_rand_f32(&h) * f32(L3_STEP))
                        wx_q, wz_q := geo_block_to_wq(gx), geo_block_to_wq(gz)
                        append(out, Feature_Item{
                            morton = morton_face_2d(face, wx_q, wz_q),
                            feat   = Geo_Feature{
                                fkind    = .Settlement,
                                sub_id   = u16(int(l5_rand_f32(&h) * 16.0)),
                                face     = face,
                                wx_q     = wx_q,
                                wz_q     = wz_q,
                                wy_rel   = 48,
                                radius_q = u8(clamp(int(3.0 + fert * 8.0), 3, 14)),
                            },
                            attr  = Geo_Feature_Attr{intensity = u8(clamp(int(fert * 31.0), 10, 31)), shape = 0},
                            state = 255,
                        })
                    }
                }
            }
        }
    }, &l5_ctx, min_range = 8, priority = .Med)
    ts.sched_add_task_set(sched, &tf)
    ts.sched_wait_for_task(sched, &tf.base)

    total := 0
    for arr in per_thread do total += len(arr)
    if total == 0 do return

    merged := make([dynamic]Feature_Item, 0, total, context.temp_allocator)
    for arr in per_thread do append(&merged, ..arr[:])
    slice.sort_by(merged[:], proc(a, b: Feature_Item) -> bool { return a.morton < b.morton })

    reserve(&m.features, total)
    reserve(&m.feat_attrs, total)
    reserve(&m.feat_states, total)
    for item in merged {
        append(&m.features,    item.feat)
        append(&m.feat_attrs,  item.attr)
        append(&m.feat_states, item.state)
    }

    // Построение CSR-индекса по бакетам L3 (6 x 256x256) со сквозным выходом на соседние грани
    for f in m.features {
        gx := geo_wq_to_block(f.wx_q)
        gz := geo_wq_to_block(f.wz_q)
        rad := i64(u32(f.radius_q) + 1) * 16
        min_bx := octa_floor_div(gx - rad, L3_STEP)
        max_bx := octa_floor_div(gx + rad, L3_STEP)
        min_bz := octa_floor_div(gz - rad, L3_STEP)
        max_bz := octa_floor_div(gz + rad, L3_STEP)

        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                w := cube_wrap_cell(f.face, bx, bz, L3_HALF)
                if !w.ok do continue
                bi := l3_idx(w.face, w.x, w.z)
                m.bucket_count[bi] += 1
            }
        }
    }

    total_refs: i32 = 0
    for i in 0 ..< L3_COUNT {
        m.bucket_start[i] = total_refs
        total_refs += i32(m.bucket_count[i])
        m.bucket_count[i] = 0
    }
    resize(&m.bucket_items, int(total_refs))

    for f, fi in m.features {
        gx := geo_wq_to_block(f.wx_q)
        gz := geo_wq_to_block(f.wz_q)
        rad := i64(u32(f.radius_q) + 1) * 16
        min_bx := octa_floor_div(gx - rad, L3_STEP)
        max_bx := octa_floor_div(gx + rad, L3_STEP)
        min_bz := octa_floor_div(gz - rad, L3_STEP)
        max_bz := octa_floor_div(gz + rad, L3_STEP)

        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                w := cube_wrap_cell(f.face, bx, bz, L3_HALF)
                if !w.ok do continue
                bi := l3_idx(w.face, w.x, w.z)
                pos := m.bucket_start[bi] + i32(m.bucket_count[bi])
                m.bucket_items[pos] = i32(fi)
                m.bucket_count[bi] += 1
            }
        }
    }
}

// --- Главный многопоточный конвейер генерации геологии кубосферы ---

geo_map_generate_parallel :: proc(
m: ^Planet_Geo_Map,
sched: ^ts.Task_Scheduler,
noise: Geo_Noise_API,
seed: i32,
planet: Geo_Planet_Params,
) {
    t_start := time.tick_now()
    m.planet = planet
    plates := generate_tectonic_plates(seed)

    n_threads := int(ts.scheduler_num_threads(sched))
    scratches := make([]Row_Scratch, n_threads)
    for i in 0 ..< n_threads {
        scratches[i] = scratch_make(L1_EDGE)
    }
    defer {
        for &sc in scratches do scratch_destroy(&sc)
        delete(scratches)
    }

    water_ratio := f32(planet.water_world) / 65535.0
    ctx := Gen_Ctx{
        m         = m,
        plates    = &plates,
        noise     = noise,
        seed      = seed,
        sea_bias  = (0.5 - water_ratio) * 1.15,
        planet    = planet,
        scratches = scratches,
    }

    // 1. L1 (6 x 1024x1024): рельеф и тектонический стресс
    t1: ts.Task_Set
    ts.task_set_init(&t1, CUBE_FACE_COUNT * L1_EDGE, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Gen_Ctx)(raw)
        sc := &c.scratches[tid]
        n := L1_EDGE
        for row_g in int(start) ..< int(end) {
            face := Cube_Face(row_g / n)
            row  := row_g % n
            fill_sphere_coords_row(sc, face, n, L1_HALF, L1_STEP, row)
            sphere_fbm(c.noise,        sc.wx[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 101, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.wy[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 202, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.wz[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 303, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.crust_macro[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 8, 2.0, c.seed + 707, 2.05, 0.54)
            sphere_fbm(c.noise,        sc.crust_rough[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 7, 6.5, c.seed + 808, 2.08, 0.52)
            sphere_fbm(c.noise,        sc.belt_n[:n],      sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 5, 4.2, c.seed + 616, 2.05, 0.50)
            sphere_ridged_fbm(c.noise, sc.ridge_n[:n],     sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 6, 6.8, c.seed + 909, 2.12, 0.52)

            off := row_g * n
            for col in 0 ..< n {
                el, tc := eval_l1_column(
                c.plates,
                {sc.vx[col], sc.vy[col], sc.vz[col]},
                {sc.wx[col], sc.wy[col], sc.wz[col]},
                sc.crust_macro[col], sc.crust_rough[col], sc.belt_n[col], sc.ridge_n[col], c.sea_bias,
                )
                c.m.elev[off + col]     = el
                c.m.tectonic[off + col] = tc
            }
        }
    }, &ctx, min_range = 16, priority = .High)
    ts.sched_add_task_set(sched, &t1)
    ts.sched_wait_for_task(sched, &t1.base)

    // 1b. Планетарная диффузия рельефа L1 через все рёбра куба
    geo_diffuse_terrain_l1(m, sched, seed)

    // 2. L2 (6 x 512x512): фундаментальная геология
    t2: ts.Task_Set
    ts.task_set_init(&t2, CUBE_FACE_COUNT * L2_EDGE, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Gen_Ctx)(raw)
        sc := &c.scratches[tid]
        n := L2_EDGE
        for row_g in int(start) ..< int(end) {
            face := Cube_Face(row_g / n)
            row  := row_g % n
            fill_sphere_coords_row(sc, face, n, L2_HALF, L2_STEP, row)
            sphere_fbm(c.noise,        sc.wx[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 101, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.wy[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 202, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.wz[:n],          sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 1.8, c.seed + 303, 2.05, 0.50)
            sphere_fbm(c.noise,        sc.crust_macro[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 8, 2.0, c.seed + 707, 2.05, 0.54)
            sphere_fbm(c.noise,        sc.crust_rough[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 7, 6.5, c.seed + 808, 2.08, 0.52)
            sphere_fbm(c.noise,        sc.belt_n[:n],      sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 5, 4.2, c.seed + 616, 2.05, 0.50)
            sphere_ridged_fbm(c.noise, sc.ridge_n[:n],     sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 6, 6.8, c.seed + 909, 2.12, 0.52)
            sphere_fbm(c.noise,        sc.rough[:n],       sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 6, 3.5, c.seed + 1009, 2.05, 0.52)

            off := row_g * n
            l1_base := int(face) * L1_FACE_COUNT + (row * 2) * L1_EDGE
            for col in 0 ..< n {
                elev_m := elev_decode(c.m.elev[l1_base + col * 2])
                r_u8, mg_u8, sd_u8, mt_u8, ag_u8 := eval_l2_column(
                c.plates,
                {sc.vx[col], sc.vy[col], sc.vz[col]},
                {sc.wx[col], sc.wy[col], sc.wz[col]},
                sc.crust_macro[col], sc.crust_rough[col], sc.belt_n[col], sc.ridge_n[col], sc.rough[col],
                c.sea_bias, elev_m,
                )
                c.m.roughness[off + col] = r_u8
                c.m.magmatism[off + col] = mg_u8
                c.m.sediment[off + col]  = sd_u8
                c.m.metamorph[off + col] = mt_u8
                c.m.crust_age[off + col] = ag_u8
            }
        }
    }, &ctx, min_range = 16, priority = .High)
    ts.sched_add_task_set(sched, &t2)

    // 3. L4 (6 x 128x128): климат и карст — параллельно с L2
    t4: ts.Task_Set
    ts.task_set_init(&t4, CUBE_FACE_COUNT * L4_EDGE, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Gen_Ctx)(raw)
        sc := &c.scratches[tid]
        n := L4_EDGE
        for row_g in int(start) ..< int(end) {
            face := Cube_Face(row_g / n)
            row  := row_g % n
            fill_sphere_coords_row(sc, face, n, L4_HALF, L4_STEP, row)
            sphere_fbm(c.noise, sc.temp[:n],  sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 2.2, c.seed + 2003, 2.05, 0.50)
            sphere_fbm(c.noise, sc.humid[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 2.8, c.seed + 3001, 2.05, 0.50)
            sphere_fbm(c.noise, sc.karst[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 4.0, c.seed + 5003, 2.05, 0.50)

            off := row_g * n
            for col in 0 ..< n {
                h_f := clamp(sc.humid[col] * 1.6 * 0.5 + 0.5, 0.0, 1.0)
                k_f := clamp(sc.karst[col] * 1.6 * 0.5 + 0.5, 0.0, 1.0)
                c.m.temp_delta[off + col] = i8(clamp(math.round(sc.temp[col] * 1.6 * 36.0), -128.0, 127.0))
                c.m.humidity[off + col]   = u8(clamp(math.round(h_f * 255.0), 0.0, 255.0))
                c.m.karst[off + col]      = u8(clamp(math.round(k_f * 255.0), 0.0, 255.0))
            }
        }
    }, &ctx, min_range = 16, priority = .High)
    ts.sched_add_task_set(sched, &t4)

    ts.sched_wait_for_task(sched, &t2.base)
    ts.sched_wait_for_task(sched, &t4.base)

    // 4. L3: океаничность (6 граней Chamfer со сквозными рёбрами)
    compute_ocean_fetch_l3(m)

    // 5. L3 (6 x 256x256): плодородие почв + 6 проторесурсных параметров
    t3: ts.Task_Set
    ts.task_set_init(&t3, CUBE_FACE_COUNT * L3_EDGE, proc(start, end, tid: u32, raw: rawptr) {
        c := (^Gen_Ctx)(raw)
        sc := &c.scratches[tid]
        n := L3_EDGE
        for row_g in int(start) ..< int(end) {
            face := Cube_Face(row_g / n)
            row  := row_g % n
            fi   := int(face)
            fill_sphere_coords_row(sc, face, n, L3_HALF, L3_STEP, row)
            sphere_fbm(c.noise, sc.n_hydro[:n],  sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 4.5, c.seed + 7101, 2.05, 0.50)
            sphere_fbm(c.noise, sc.n_eh[:n],     sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 3.8, c.seed + 7207, 2.05, 0.50)
            sphere_fbm(c.noise, sc.n_ph[:n],     sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 4.2, c.seed + 7309, 2.05, 0.50)
            sphere_fbm(c.noise, sc.n_silica[:n], sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 3.2, c.seed + 7411, 2.05, 0.50)
            sphere_fbm(c.noise, sc.n_sal[:n],    sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 4, 5.0, c.seed + 7517, 2.05, 0.50)
            sphere_fbm(c.noise, sc.n_plume[:n],  sc.tmp[:n], sc.vx[:n], sc.vy[:n], sc.vz[:n], sc.px[:n], sc.py[:n], sc.pz[:n], 3, 2.8, c.seed + 7621, 2.05, 0.50)

            off := row_g * n
            l1_r := row * 4 + 2
            l2_r := row * 2 + 1
            l4_r := row / 2
            gz   := (i64(row) - L3_HALF) * L3_STEP + L3_STEP / 2

            for col in 0 ..< n {
                i1 := fi * L1_FACE_COUNT + l1_r * L1_EDGE + col * 4 + 2
                i2 := fi * L2_FACE_COUNT + l2_r * L2_EDGE + col * 2 + 1
                i3 := off + col
                i4 := fi * L4_FACE_COUNT + l4_r * L4_EDGE + col / 2

                elev_m := elev_decode(c.m.elev[i1])
                magma  := f32(c.m.magmatism[i2]) / 255.0
                sed    := f32(c.m.sediment[i2])  / 255.0
                humid  := f32(c.m.humidity[i4])  / 255.0
                karst  := f32(c.m.karst[i4])     / 255.0

                gx := (i64(col) - L3_HALF) * L3_STEP + L3_STEP / 2
                temp_sea := climate_sea_level_temperature(c.planet, face, gx, gz) + f32(c.m.temp_delta[i4]) * 0.25
                temp_c   := temp_sea - max(f32(0.0), elev_m) * CLIMATE_LAPSE_RATE
                temp_k   := smoothstep_f32(-5.0, 14.0, temp_c) * (1.0 - smoothstep_f32(28.0, 42.0, temp_c))
                fert     := clamp((sed * 0.55 + magma * 0.25 + 0.25) * humid * temp_k * (1.0 if elev_m >= 0 else 0.1), 0.0, 1.0)
                c.m.soil_fertility[i3] = u8(clamp(math.round(fert * 255.0), 0.0, 255.0))

                temp_norm := geo_normalize_temp(temp_c)
                c.m.ore_packed[i3] = pack_ore_forming_factors(
                magma, karst, humid, temp_norm,
                sc.n_hydro[col], sc.n_eh[col], sc.n_ph[col],
                sc.n_silica[col], sc.n_sal[col], sc.n_plume[col],
                )
            }
        }
    }, &ctx, min_range = 8, priority = .High)
    ts.sched_add_task_set(sched, &t3)
    ts.sched_wait_for_task(sched, &t3.base)

    // 6. L5: генерация мутабельных объектов и CSR-индекса по 6 граням
    geo_generate_features_parallel(m, sched, seed, planet)

    fmt.printf("[geological] кубосфера построена за %.2f с (%d объектов L5)\n",
    time.duration_seconds(time.tick_since(t_start)), len(m.features))
}

geo_setup_or_load :: proc(
m: ^Planet_Geo_Map,
sched: ^ts.Task_Scheduler,
noise: Geo_Noise_API,
seed: i32,
planet: Geo_Planet_Params,
save_dir: string,
) {
    if geo_map_load(m, seed, planet, save_dir) {
        fmt.println("[geological] планетарная геология (кубосфера) загружена с диска")
        return
    }
    geo_map_generate_parallel(m, sched, noise, seed, planet)
    geo_map_save(m, seed, planet, save_dir)
}