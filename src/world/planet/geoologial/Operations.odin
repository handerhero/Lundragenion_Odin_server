package geologial

import "../../../noise"
import "core:math"
import "core:sync"

// =============================================================================
// OPERATION: Вычислительные ядра без управления потоками для кубосферы:
//   - сферические шумы (thread-safe по скретч-буферам),
//   - тектоника плит и расчёт колонок L1/L2,
//   - расчёт 6 проторесурсных факторов и 48 фазовых правил MINERAL_TABLE,
//   - вычисление океаничности L3 со сквозным обменом через рёбра 6 граней,
//   - бикубические/билинейные выборки с переходом через рёбра куба,
//   - породы, L5-поиск и атомарные мутации, адаптер гидрологической сетки.
// =============================================================================

// --- Шумы на сфере ---

sphere_fbm :: proc(
out, tmp, vx, vy, vz: []f32,
octaves: int,
base_radius: f32,
seed: i32,
lac: f32 = 2.0,
gain: f32 = 0.5,
) {
    n := len(out)
    total: f32 = 0
    r := base_radius
    w: f32 = 1.0
    for o in 0 ..< octaves {
        noise.simplex3_pos_array(tmp, vx, vy, vz, seed + i32(o) * 101, r)
        for i in 0 ..< n {
            out[i] = (o == 0 ? 0 : out[i]) + w * tmp[i]
        }
        total += w
        r *= lac
        w *= gain
    }
    inv_total := 1.0 / max(total, 1e-6)
    for i in 0 ..< n do out[i] *= inv_total
}

sphere_ridged_fbm :: proc(
out, tmp, vx, vy, vz: []f32,
octaves: int,
base_radius: f32,
seed: i32,
lac: f32 = 2.12,
gain: f32 = 0.52,
) {
    n := len(out)
    r := base_radius
    amp: f32 = 1.0
    total: f32 = 0.0
    for i in 0 ..< n do out[i] = 0.0

    for o in 0 ..< octaves {
        noise.simplex3_pos_array(tmp, vx, vy, vz, seed + i32(o) * 131, r)
        for i in 0 ..< n {
            sig := clamp(1.0 - abs(tmp[i]) * 1.35, 0.0, 1.0)
            sig = sig * sig
            if o > 0 {
                prev := clamp(out[i] / max(total, 1e-4) * 1.6, 0.15, 1.0)
                sig *= prev
            }
            out[i] += amp * sig
        }
        total += amp
        r *= lac
        amp *= gain
    }
    inv_total := 1.0 / max(total, 1e-6)
    for i in 0 ..< n do out[i] = clamp(out[i] * inv_total, 0.0, 1.0)
}


// --- Тектоника плит Вороного ---

@(private = "file")
plate_rng_u32 :: #force_inline proc "contextless" (state: ^u32) -> u32 {
    x := state^
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    state^ = x
    return x
}

@(private = "file")
plate_rng_f32 :: #force_inline proc "contextless" (state: ^u32, lo, hi: f32) -> f32 {
    t := f32(plate_rng_u32(state) & 0xFFFFFF) / f32(0x1000000)
    return lo + (hi - lo) * t
}

@(private = "file")
plate_rng_unit_vec3 :: proc "contextless" (state: ^u32) -> [3]f32 {
    for _ in 0 ..< 32 {
        v := [3]f32{
            plate_rng_f32(state, -1.0, 1.0),
            plate_rng_f32(state, -1.0, 1.0),
            plate_rng_f32(state, -1.0, 1.0),
        }
        l2 := v[0]*v[0] + v[1]*v[1] + v[2]*v[2]
        if l2 <= 1.0 && l2 > 1e-4 {
            inv := 1.0 / math.sqrt(l2)
            return {v[0] * inv, v[1] * inv, v[2] * inv}
        }
    }
    return {0, 0, 1}
}

generate_tectonic_plates :: proc(seed: i32) -> [TECTONIC_PLATE_COUNT]Tectonic_Plate {
    plates: [TECTONIC_PLATE_COUNT]Tectonic_Plate
    st := u32(seed) ~ 0x9E3779B9
    if st == 0 do st = 1

    for i in 0 ..< TECTONIC_PLATE_COUNT {
        best_v: [3]f32
        best_d: f32 = -1.0
        for _ in 0 ..< 60 {
            cand := plate_rng_unit_vec3(&st)
            if i == 0 {
                best_v = cand
                break
            }
            min_c: f32 = 1e9
            for j in 0 ..< i {
                cp := plates[j].center
                dot := cand[0]*cp[0] + cand[1]*cp[1] + cand[2]*cp[2]
                chord := math.sqrt(max(f32(0.0), 2.0 - 2.0 * dot))
                if chord < min_c do min_c = chord
            }
            if min_c >= 0.45 {
                best_v = cand
                break
            }
            if min_c > best_d {
                best_d = min_c
                best_v = cand
            }
        }
        plates[i].center = best_v
        plates[i].weight = plate_rng_f32(&st, -0.05, 0.06)
        plates[i].omega = {
            plate_rng_f32(&st, -1.0, 1.0),
            plate_rng_f32(&st, -1.0, 1.0),
            plate_rng_f32(&st, -1.0, 1.0),
        }
    }

    order: [TECTONIC_PLATE_COUNT]int
    for i in 0 ..< TECTONIC_PLATE_COUNT do order[i] = i
    for i := TECTONIC_PLATE_COUNT - 1; i > 0; i -= 1 {
        j := int(plate_rng_u32(&st) % u32(i + 1))
        order[i], order[j] = order[j], order[i]
    }

    plates[order[0]].is_cont = true
    for _ in 1 ..< TECTONIC_SPACED_CONTINENTS {
        best_i := -1
        best_score: f32 = -1e9
        for i in 0 ..< TECTONIC_PLATE_COUNT {
            if plates[i].is_cont do continue
            min_d: f32 = 1e9
            for j in 0 ..< TECTONIC_PLATE_COUNT {
                if !plates[j].is_cont do continue
                dx := plates[i].center[0] - plates[j].center[0]
                dy := plates[i].center[1] - plates[j].center[1]
                dz := plates[i].center[2] - plates[j].center[2]
                d := math.sqrt(dx*dx + dy*dy + dz*dz)
                if d < min_d do min_d = d
            }
            score := min_d + plate_rng_f32(&st, -0.14, 0.14)
            if score > best_score {
                best_score = score
                best_i = i
            }
        }
        if best_i >= 0 do plates[best_i].is_cont = true
    }

    added := 0
    for idx in order {
        if added >= TECTONIC_EXTRA_CONTINENTS do break
        if !plates[idx].is_cont {
            plates[idx].is_cont = true
            added += 1
        }
    }

    for i in 0 ..< TECTONIC_PLATE_COUNT {
        plates[i].base_elev = 0.18 if plates[i].is_cont else -0.24
    }
    return plates
}

@(private = "file")
tectonic_calc_convergence :: #force_inline proc "contextless" (a, b: Tectonic_Plate, p: [3]f32) -> f32 {
    v1 := vec3_cross(a.omega, p)
    v2 := vec3_cross(b.omega, p)
    n12 := [3]f32{
        b.center[0] - a.center[0],
        b.center[1] - a.center[1],
        b.center[2] - a.center[2],
    }
    ndot := n12[0]*p[0] + n12[1]*p[1] + n12[2]*p[2]
    n12 = vec3_norm({
        n12[0] - ndot * p[0],
        n12[1] - ndot * p[1],
        n12[2] - ndot * p[2],
    })
    return (v1[0] - v2[0])*n12[0] + (v1[1] - v2[1])*n12[1] + (v1[2] - v2[2])*n12[2]
}

@(private = "file")
tectonic_find_plates_and_bias :: #force_inline proc "contextless" (
plates: ^[TECTONIC_PLATE_COUNT]Tectonic_Plate,
p: [3]f32,
) -> (p1, p2, p3: int, s1, s2, s3, plate_bias: f32) {
    s_dists: [TECTONIC_PLATE_COUNT]f32
    p1, p2, p3 = 0, 1, 2
    s1, s2, s3 = 1e9, 1e9, 1e9

    for i in 0 ..< TECTONIC_PLATE_COUNT {
        cp := plates[i].center
        dot := p[0]*cp[0] + p[1]*cp[1] + p[2]*cp[2]
        dist := (2.0 - 2.0 * dot) - plates[i].weight
        sd := math.sqrt(max(f32(0.0), dist + 0.10))
        s_dists[i] = sd

        if sd < s1 {
            s3 = s2; p3 = p2
            s2 = s1; p2 = p1
            s1 = sd; p1 = i
        } else if sd < s2 {
            s3 = s2; p3 = p2
            s2 = sd; p2 = i
        } else if sd < s3 {
            s3 = sd; p3 = i
        }
    }

    w_sum, e_sum: f32
    for i in 0 ..< TECTONIC_PLATE_COUNT {
        wi := math.exp(-(s_dists[i] - s1) * 26.0)
        w_sum += wi
        e_sum += wi * plates[i].base_elev
    }
    plate_bias = e_sum / max(w_sum, 1e-6)
    return
}

tectonic_eval_pair_geo :: #force_inline proc "contextless" (
pa, pb: Tectonic_Plate,
p_warp: [3]f32,
bd, ridge_val, land_gate, belt_mod: f32,
) -> (uplift, stress, magma, meta, rift: f32) {
    conv := tectonic_calc_convergence(pa, pb, p_warp)
    belt := math.exp(-(bd / 0.065) * (bd / 0.065))
    stress = belt * clamp(abs(conv) * 0.90, 0.0, 1.0)
    edge_fade := smoothstep_f32(0.0, 0.055, bd)

    if conv > 0.0 {
        conv_k := smoothstep_f32(0.02, 0.35, conv) * clamp(conv, 0.0, 1.5) * belt_mod
        ridge_peak := 0.25 + 0.90 * math.pow(ridge_val, 1.5)
        if pa.is_cont && pb.is_cont {
            uplift = belt * conv_k * land_gate * ridge_peak * (MAX_MOUNTAIN_UPLIFT * 0.80)
            meta   = belt * clamp(conv * 1.40, 0.0, 1.0)
            magma  = belt * clamp(conv * 0.45, 0.0, 1.0) * ridge_val
        } else if pa.is_cont && !pb.is_cont {
            uplift = belt * edge_fade * conv_k * land_gate * ridge_peak * (MAX_MOUNTAIN_UPLIFT * 0.64)
            magma  = math.exp(-((bd - 0.04) / 0.075) * ((bd - 0.04) / 0.075)) * clamp(conv * 1.60, 0.0, 1.0)
            meta   = belt * clamp(conv * 0.70, 0.0, 1.0)
        } else if !pa.is_cont && pb.is_cont {
            trench_belt := math.exp(-((bd - 0.04) / 0.065) * ((bd - 0.04) / 0.065))
            uplift = -trench_belt * edge_fade * conv_k * 520.0
            meta   = trench_belt * 0.50
        } else {
            arc_k := smoothstep_f32(0.22, 0.45, conv)
            arc_peaks := math.pow(max(f32(0.0), ridge_val - 0.50), 1.6)
            uplift = belt * conv_k * arc_k * arc_peaks * 3800.0
            magma  = belt * arc_k * clamp(ridge_val * 1.30, 0.0, 1.0)
        }
    } else {
        div_k := smoothstep_f32(0.10, 0.45, -conv) * clamp(-conv, 0.0, 1.5) * belt_mod
        rift  = belt * clamp(-conv * 1.30, 0.0, 1.0)
        magma = belt * clamp(-conv * 0.90, 0.0, 1.0)
        if pa.is_cont {
            uplift = -belt * edge_fade * div_k * 420.0
        } else {
            uplift = belt * edge_fade * div_k * 260.0
        }
    }
    return
}

@(private = "file")
eval_crust_c_val :: #force_inline proc "contextless" (plate_bias, sea_bias, crust_macro_n, crust_rough_n: f32) -> f32 {
    c_macro  := plate_bias - 0.03 + sea_bias + crust_macro_n * 1.12
    margin_k := 1.0 - smoothstep_f32(0.0, 0.52, abs(c_macro))
    billow_n := (1.0 - abs(crust_rough_n) * 2.0) * 0.14
    return c_macro + crust_rough_n * (0.34 + 0.24 * margin_k) + billow_n * clamp(c_macro + 0.3, 0.0, 1.0)
}

eval_l1_column :: proc "contextless" (
plates: ^[TECTONIC_PLATE_COUNT]Tectonic_Plate,
v, w_vec: [3]f32,
crust_macro_n, crust_rough_n, belt_n, ridge_n, sea_bias: f32,
) -> (elev: i16, tectonic: u8) {
    p_warp := vec3_norm({
        v[0] + w_vec[0] * 0.27,
        v[1] + w_vec[1] * 0.27,
        v[2] + w_vec[2] * 0.27,
    })
    p1, p2, p3, s1, s2, s3, plate_bias := tectonic_find_plates_and_bias(plates, p_warp)

    rough_scale := clamp(1.0 + crust_rough_n * 0.55, 0.55, 1.45)
    bd12 := (s2 - s1) * rough_scale
    bd13 := (s3 - s1) * rough_scale

    c_val := eval_crust_c_val(plate_bias, sea_bias, crust_macro_n, crust_rough_n)

    base_elev: f32
    if c_val >= 0 {
        base_elev = math.pow(fast_tanh_f32(c_val * 2.0), 1.05) * 460.0
    } else {
        base_elev = -math.pow(fast_tanh_f32(-c_val * 2.2), 1.25) * MAX_OCEAN_DEPTH
    }

    land_gate := clamp((c_val + 0.15) / 0.30, 0.0, 1.0)
    belt_mod  := clamp(belt_n * 1.2 + 0.55, 0.10, 1.0)
    ridge_val := clamp(ridge_n, 0.0, 1.0)

    u12, st12, _, _, _ := tectonic_eval_pair_geo(plates[p1], plates[p2], p_warp, bd12, ridge_val, land_gate, belt_mod)
    u13, st13, _, _, _ := tectonic_eval_pair_geo(plates[p1], plates[p3], p_warp, bd13, ridge_val, land_gate, belt_mod)

    inland_ridge := ridge_val * ridge_val * max(f32(0.0), c_val) * (180.0 + 140.0 * belt_mod)

    elev_f   := base_elev + u12 + u13 + inland_ridge
    stress_f := clamp(max(st12, st13) * (0.4 + 0.6 * belt_mod) + ridge_val * 0.12 * land_gate, 0.0, 1.0)

    elev     = elev_encode(elev_f)
    tectonic = u8(clamp(math.round(stress_f * 255.0), 0.0, 255.0))
    return
}

eval_l2_column :: proc "contextless" (
plates: ^[TECTONIC_PLATE_COUNT]Tectonic_Plate,
v, w_vec: [3]f32,
crust_macro_n, crust_rough_n, belt_n, ridge_n, rough_n, sea_bias, elev_m: f32,
) -> (rough, magma, sediment, metamorph, crust_age: u8) {
    p_warp := vec3_norm({
        v[0] + w_vec[0] * 0.27,
        v[1] + w_vec[1] * 0.27,
        v[2] + w_vec[2] * 0.27,
    })
    p1, p2, p3, s1, s2, s3, plate_bias := tectonic_find_plates_and_bias(plates, p_warp)

    rough_scale := clamp(1.0 + crust_rough_n * 0.55, 0.55, 1.45)
    bd12 := (s2 - s1) * rough_scale
    bd13 := (s3 - s1) * rough_scale

    c_val     := eval_crust_c_val(plate_bias, sea_bias, crust_macro_n, crust_rough_n)
    land_gate := clamp((c_val + 0.15) / 0.30, 0.0, 1.0)
    belt_mod  := clamp(belt_n * 1.2 + 0.55, 0.10, 1.0)
    ridge_val := clamp(ridge_n, 0.0, 1.0)

    _, st12, mg12, mt12, rf12 := tectonic_eval_pair_geo(plates[p1], plates[p2], p_warp, bd12, ridge_val, land_gate, belt_mod)
    _, st13, mg13, mt13, rf13 := tectonic_eval_pair_geo(plates[p1], plates[p3], p_warp, bd13, ridge_val, land_gate, belt_mod)

    stress_f := clamp(max(st12, st13) * (0.4 + 0.6 * belt_mod), 0.0, 1.0)
    magma_f  := clamp(max(mg12, mg13) * (0.5 + 0.5 * belt_mod) + (1.0 - land_gate) * 0.12, 0.0, 1.0)
    meta_f   := clamp(max(mt12, mt13) * (0.4 + 0.6 * belt_mod), 0.0, 1.0)
    rift_f   := clamp(max(rf12, rf13), 0.0, 1.0)

    rough_f := clamp((rough_n * 1.6 * 0.5 + 0.5) * 0.55 + stress_f * 0.45, 0.0, 1.0)

    lowland := smoothstep_f32(-600.0, 60.0, elev_m) * (1.0 - smoothstep_f32(180.0, 750.0, elev_m))
    sed_f   := clamp(lowland * (1.0 - stress_f * 0.85) * (1.0 - rough_f * 0.45) + (1.0 - abs(c_val)) * 0.20, 0.0, 1.0)

    cont_k := f32(1.0) if plates[p1].is_cont else f32(0.15)
    age_f  := clamp(cont_k * (1.0 - stress_f * 0.75) * (1.0 - rift_f * 0.80) * (0.55 + 0.45 * crust_macro_n), 0.0, 1.0)

    rough     = u8(clamp(math.round(rough_f * 255.0), 0.0, 255.0))
    magma     = u8(clamp(math.round(magma_f * 255.0), 0.0, 255.0))
    sediment  = u8(clamp(math.round(sed_f   * 255.0), 0.0, 255.0))
    metamorph = u8(clamp(math.round(meta_f  * 255.0), 0.0, 255.0))
    crust_age = u8(clamp(math.round(age_f   * 255.0), 0.0, 255.0))
    return
}

// --- Расчёт океаничности на L3 (6 x 256x256 со сквозной сшивкой граней) ---

compute_ocean_fetch_l3 :: proc(m: ^Planet_Geo_Map) {
    n :: L3_EDGE
    dist  := make([]u16, L3_COUNT)
    fetch := make([]u8,  L3_COUNT)
    defer {
        delete(dist)
        delete(fetch)
    }

    for f in Cube_Face {
        for r in 0 ..< n {
            l1_r := clamp(r * 4 + 2, 0, L1_EDGE - 1)
            for col in 0 ..< n {
                l1_c := clamp(col * 4 + 2, 0, L1_EDGE - 1)
                e := m.elev[int(f) * L1_FACE_COUNT + l1_r * L1_EDGE + l1_c]
                dist[int(f) * L3_FACE_COUNT + r * n + col] = 0 if e >= 0 else 200
            }
        }
    }

    get_dist :: #force_inline proc "contextless" (d_arr: []u16, f: Cube_Face, col, row: int) -> u16 {
        w := cube_wrap_cell(f, i64(col - L3_HALF), i64(row - L3_HALF), L3_HALF)
        if !w.ok do return 200
        return d_arr[l3_idx(w.face, w.x, w.z)]
    }

    // 3 глобальных прохода Chamfer (гарантируют точное распространение расстояний через рёбра куба)
    for _ in 0 ..< 3 {
        for f in Cube_Face {
            f_off := int(f) * L3_FACE_COUNT
            for r in 0 ..< n {
                row := f_off + r * n
                for col in 0 ..< n {
                    idx := row + col
                    d := dist[idx]
                    if d == 0 do continue
                    d = min(d, get_dist(dist, f, col,     r - 1) + 2)
                    d = min(d, get_dist(dist, f, col - 1, r - 1) + 3)
                    d = min(d, get_dist(dist, f, col + 1, r - 1) + 3)
                    d = min(d, get_dist(dist, f, col - 1, r)     + 2)
                    dist[idx] = d
                }
            }
            for r := n - 1; r >= 0; r -= 1 {
                row := f_off + r * n
                for col := n - 1; col >= 0; col -= 1 {
                    idx := row + col
                    d := dist[idx]
                    if d == 0 do continue
                    d = min(d, get_dist(dist, f, col,     r + 1) + 2)
                    d = min(d, get_dist(dist, f, col - 1, r + 1) + 3)
                    d = min(d, get_dist(dist, f, col + 1, r + 1) + 3)
                    d = min(d, get_dist(dist, f, col + 1, r)     + 2)
                    dist[idx] = d
                }
            }
        }
    }

    for i in 0 ..< L3_COUNT {
        if dist[i] == 0 do continue
        d_cells := dist[i] / 2 // единица = 32 км
        if d_cells >= 8 {
            fetch[i] = 255
        } else if d_cells >= 2 {
            fetch[i] = 140
        } else {
            fetch[i] = u8(min(90, int(d_cells) * 45))
        }
    }

    get_fetch :: #force_inline proc "contextless" (f_arr: []u8, f: Cube_Face, col, row: int) -> int {
        w := cube_wrap_cell(f, i64(col - L3_HALF), i64(row - L3_HALF), L3_HALF)
        if !w.ok do return 0
        return int(f_arr[l3_idx(w.face, w.x, w.z)])
    }

    for _ in 0 ..< 2 {
        for f in Cube_Face {
            f_off := int(f) * L3_FACE_COUNT
            for r in 0 ..< n {
                row := f_off + r * n
                for col in 0 ..< n {
                    idx := row + col
                    decay := 8 if dist[idx] > 0 else 160
                    v := int(fetch[idx])
                    v = max(v, get_fetch(fetch, f, col, r - 1) - decay)
                    v = max(v, get_fetch(fetch, f, col - 1, r) - decay)
                    fetch[idx] = u8(clamp(v, 0, 255))
                }
            }
            for r := n - 1; r >= 0; r -= 1 {
                row := f_off + r * n
                for col := n - 1; col >= 0; col -= 1 {
                    idx := row + col
                    decay := 8 if dist[idx] > 0 else 160
                    v := int(fetch[idx])
                    v = max(v, get_fetch(fetch, f, col, r + 1) - decay)
                    v = max(v, get_fetch(fetch, f, col + 1, r) - decay)
                    fetch[idx] = u8(clamp(v, 0, 255))
                }
            }
        }
    }

    for i in 0 ..< L3_COUNT {
        m.ocean_fetch[i] = fetch[i]
    }
}

// --- Нормализация факторов, 6 проторесурсов и 48 фазовых правил ---

geo_normalize_elev :: #force_inline proc "contextless" (elev_m: f32) -> f32 {
    if elev_m < 0.0 {
        return clamp(0.42 * (1.0 + elev_m / MAX_OCEAN_DEPTH), 0.0, 0.42)
    }
    return clamp(0.42 + 0.58 * (elev_m / MAX_MOUNTAIN_UPLIFT), 0.42, 1.0)
}

geo_normalize_temp :: #force_inline proc "contextless" (temp_c: f32) -> f32 {
    return clamp((temp_c + 25.0) / 65.0, 0.0, 1.0)
}

geo_calc_coast_prox :: #force_inline proc "contextless" (elev_m, ocean_fetch: f32) -> f32 {
    elev_band := smoothstep_f32(-320.0, -30.0, elev_m) * (1.0 - smoothstep_f32(30.0, 220.0, elev_m))
    shelf_k   := 1.0 - smoothstep_f32(0.35, 0.85, ocean_fetch)
    return clamp(elev_band * shelf_k, 0.0, 1.0)
}

geo_build_factors_array :: #force_inline proc "contextless" (
elev_m, ocean_fetch, tectonic, rough, magma, sediment, metamorph, crust_age: f32,
humid, temp_c, karst, soil_fert: f32,
ore_hydro, ore_redox, ore_ph_alk, ore_silica, ore_salinity, ore_plume: f32,
) -> (f: [NUM_FACTORS]f32) {
    f[int(Factor_Kind.Elev)]        = geo_normalize_elev(elev_m)
    f[int(Factor_Kind.Ocean_Fetch)] = ocean_fetch
    f[int(Factor_Kind.Coast_Prox)]  = geo_calc_coast_prox(elev_m, ocean_fetch)
    f[int(Factor_Kind.Tectonic)]    = tectonic
    f[int(Factor_Kind.Rough)]       = rough
    f[int(Factor_Kind.Magma)]       = magma
    f[int(Factor_Kind.Sediment)]    = sediment
    f[int(Factor_Kind.Metamorph)]   = metamorph
    f[int(Factor_Kind.Crust_Age)]   = crust_age
    f[int(Factor_Kind.Humid)]       = humid
    f[int(Factor_Kind.Temp)]        = geo_normalize_temp(temp_c)
    f[int(Factor_Kind.Karst)]       = karst
    f[int(Factor_Kind.Soil_Fert)]   = soil_fert
    f[int(Factor_Kind.Hydro)]       = ore_hydro
    f[int(Factor_Kind.Redox_Eh)]    = ore_redox
    f[int(Factor_Kind.Ph_Alk)]      = ore_ph_alk
    f[int(Factor_Kind.Silica)]      = ore_silica
    f[int(Factor_Kind.Salinity)]    = ore_salinity
    f[int(Factor_Kind.Plume)]       = ore_plume
    return
}

geo_sample_to_factors :: #force_inline proc "contextless" (
gs: ^Geo_Sample,
planet: Geo_Planet_Params,
face: Cube_Face, gx, gz: i64,
) -> [NUM_FACTORS]f32 {
    temp_c := climate_sea_level_temperature(planet, face, gx, gz) + gs.temp_delta_c - max(f32(0.0), gs.elev) * CLIMATE_LAPSE_RATE
    return geo_build_factors_array(
    gs.elev, gs.ocean_fetch, gs.tectonic, gs.roughness,
    gs.magmatism, gs.sediment, gs.metamorph, gs.crust_age,
    gs.humidity, temp_c, gs.karst, gs.soil_fertility,
    gs.ore_hydro, gs.ore_redox, gs.ore_ph_alk,
    gs.ore_silica, gs.ore_salinity, gs.ore_plume,
    )
}

// 0-байтная сферически-непрерывная волна: разносит конкурирующие руды по всей S^2 без швов
@(private = "file")
mineral_niche_gate :: #force_inline proc "contextless" (kind: Mineral_Kind, face: Cube_Face, gx, gz: i64) -> f32 {
    px, pz := cube_norm(f64(gx) + 0.5, f64(gz) + 0.5)
    v := cube_decode(face, px, pz)
    mi := f32(int(kind))
    freq := 14.0 + f32(int(kind) % 7) * 2.5
    p1 := f32(v[0]) * freq * math.cos(mi * 1.13) + f32(v[1]) * freq * math.sin(mi * 0.79) + f32(v[2]) * freq * 0.61 + mi * 1.3
    p2 := f32(v[1]) * freq * math.cos(mi * 1.71) - f32(v[2]) * freq * math.sin(mi * 1.41) + f32(v[0]) * freq * 0.53 + mi * 0.7
    w := 0.5 + 0.5 * math.sin(p1) * math.cos(p2)
    return 0.45 + 0.55 * w
}

eval_mineral_2d :: #force_inline proc "contextless" (
factors: ^[NUM_FACTORS]f32,
kind: Mineral_Kind,
face: Cube_Face, gx, gz: i64,
) -> f32 {
    rule := MINERAL_TABLE[kind]
    sum_d2: f32 = 0.0
    cnt := int(rule.count)
    for i in 0 ..< cnt {
        c := rule.constraints[i]
        d := factors[int(c.factor)] - c.center
        sum_d2 += d * d * c.inv_2s2
    }
    mean_d2 := sum_d2 / f32(max(1, cnt))
    s := max(f32(0.0), 1.0 - 0.45 * mean_d2)
    if s <= 0.0 do return 0.0

    val := s * s * mineral_niche_gate(kind, face, gx, gz) * rule.gain
    return min(val, 1.0)
}

eval_mineral_3d :: #force_inline proc "contextless" (
factors: ^[NUM_FACTORS]f32,
kind: Mineral_Kind,
face: Cube_Face, gx, gz, depth: i64,
) -> f32 {
    rule := MINERAL_TABLE[kind]
    d_min := i64(rule.depth_min)
    d_max := i64(rule.depth_max)
    if depth < d_min - 6 || depth > d_max + 6 do return 0.0

    s2d := eval_mineral_2d(factors, kind, face, gx, gz)
    if s2d <= 0.0 do return 0.0

    vert_k: f32 = 1.0
    if depth < d_min {
        vert_k = 1.0 - f32(d_min - depth) / 6.0
    } else if depth > d_max {
        vert_k = 1.0 - f32(depth - d_max) / 6.0
    }
    return clamp(s2d * vert_k, 0.0, 1.0)
}

eval_all_minerals_2d :: proc "contextless" (
factors: ^[NUM_FACTORS]f32,
face: Cube_Face, gx, gz: i64,
out_scores: ^[NUM_MINERALS]f32,
) {
    for k in Mineral_Kind {
        out_scores[int(k)] = eval_mineral_2d(factors, k, face, gx, gz)
    }
}

pick_dominant_mineral :: proc "contextless" (
factors: ^[NUM_FACTORS]f32,
face: Cube_Face, gx, gz, depth: i64,
max_tier: Mineral_Tier = .Exotic,
) -> (best_kind: Mineral_Kind, best_score: f32, found: bool) {
    for k in Mineral_Kind {
        if MINERAL_TABLE[k].tier > max_tier do continue
        sc := eval_mineral_3d(factors, k, face, gx, gz, depth)
        if sc > best_score {
            best_score = sc
            best_kind  = k
            found      = true
        }
    }
    return
}

// --- Быстрая бикубическая / билинейная выборка из иерархии L1..L4 через рёбра куба ---

@(private = "file")
sample_u8_bilerp :: #force_inline proc(plane: []u8, edge, half, step: i64, face: Cube_Face, gx, gz: i64) -> f32 {
    ux := (f64(gx) + 0.5) / f64(step) - 0.5
    uz := (f64(gz) + 0.5) / f64(step) - 0.5
    x0 := i64(math.floor(ux))
    z0 := i64(math.floor(uz))
    fx := f32(ux - f64(x0))
    fz := f32(uz - f64(z0))
    fc := int(edge * edge)

    get :: #force_inline proc(p: []u8, f: Cube_Face, e, fc, h, x, z: i64) -> f32 {
        w := cube_wrap_cell(f, x, z, h)
        if !w.ok do return 0.0
        return f32(p[int(w.face) * int(fc) + int(w.z + h) * int(e) + int(w.x + h)]) / 255.0
    }

    return bilerp_f32(
    get(plane, face, edge, i64(fc), half, x0,     z0),
    get(plane, face, edge, i64(fc), half, x0 + 1, z0),
    get(plane, face, edge, i64(fc), half, x0,     z0 + 1),
    get(plane, face, edge, i64(fc), half, x0 + 1, z0 + 1),
    fx, fz,
    )
}

@(private = "file")
sample_u8_bicubic :: proc(plane: []u8, edge, half, step: i64, face: Cube_Face, gx, gz: i64) -> f32 {
    ux := (f64(gx) + 0.5) / f64(step) - 0.5
    uz := (f64(gz) + 0.5) / f64(step) - 0.5
    x1 := i64(math.floor(ux))
    z1 := i64(math.floor(uz))
    fx := f32(ux - f64(x1))
    fz := f32(uz - f64(z1))
    fc := int(edge * edge)

    rows: [4]f32
    for dz in -1 ..= 2 {
        c: [4]f32
        for dx in -1 ..= 2 {
            w := cube_wrap_cell(face, x1 + i64(dx), z1 + i64(dz), half)
            if w.ok {
                c[dx + 1] = f32(plane[int(w.face) * fc + int(w.z + half) * int(edge) + int(w.x + half)]) / 255.0
            }
        }
        rows[dz + 1] = cubic4_f32(c[0], c[1], c[2], c[3], fx)
    }
    return clamp(cubic4_f32(rows[0], rows[1], rows[2], rows[3], fz), 0.0, 1.0)
}

@(private = "file")
sample_i8_bicubic :: proc(plane: []i8, edge, half, step: i64, face: Cube_Face, gx, gz: i64) -> f32 {
    ux := (f64(gx) + 0.5) / f64(step) - 0.5
    uz := (f64(gz) + 0.5) / f64(step) - 0.5
    x1 := i64(math.floor(ux))
    z1 := i64(math.floor(uz))
    fx := f32(ux - f64(x1))
    fz := f32(uz - f64(z1))
    fc := int(edge * edge)

    rows: [4]f32
    for dz in -1 ..= 2 {
        c: [4]f32
        for dx in -1 ..= 2 {
            w := cube_wrap_cell(face, x1 + i64(dx), z1 + i64(dz), half)
            if w.ok {
                c[dx + 1] = f32(plane[int(w.face) * fc + int(w.z + half) * int(edge) + int(w.x + half)])
            }
        }
        rows[dz + 1] = cubic4_f32(c[0], c[1], c[2], c[3], fx)
    }
    return clamp(cubic4_f32(rows[0], rows[1], rows[2], rows[3], fz), -128.0, 127.0)
}

geo_sample_elev_l1 :: proc(m: ^Planet_Geo_Map, face: Cube_Face, gx, gz: i64) -> f32 {
    ux := (f64(gx) + 0.5) / f64(L1_STEP) - 0.5
    uz := (f64(gz) + 0.5) / f64(L1_STEP) - 0.5
    x1 := i64(math.floor(ux))
    z1 := i64(math.floor(uz))
    fx := f32(ux - f64(x1))
    fz := f32(uz - f64(z1))

    rows: [4]f32
    for dz in -1 ..= 2 {
        c: [4]f32
        for dx in -1 ..= 2 {
            w := cube_wrap_cell(face, x1 + i64(dx), z1 + i64(dz), L1_HALF)
            if w.ok {
                c[dx + 1] = elev_decode(m.elev[l1_idx(w.face, w.x, w.z)])
            }
        }
        rows[dz + 1] = cubic4_f32(c[0], c[1], c[2], c[3], fx)
    }
    return cubic4_f32(rows[0], rows[1], rows[2], rows[3], fz)
}

// Для Height_Cascade уровень 0 (шаг 4096 блоков) -> читает из L1 (8192 блока) на заданной грани
geo_sample_cascade_l0 :: proc(m: ^Planet_Geo_Map, face: Cube_Face, sx, sz: i64) -> (elev, rough, tect: f32) {
    gx := sx * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
    gz := sz * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
    w := cube_wrap_cell(face, gx, gz, CUBE_FACE_HALF)
    elev  = geo_sample_elev_l1(m, w.face, w.x, w.z)
    tect  = sample_u8_bicubic(m.tectonic,  L1_EDGE, L1_HALF, L1_STEP, w.face, w.x, w.z)
    rough = sample_u8_bicubic(m.roughness, L2_EDGE, L2_HALF, L2_STEP, w.face, w.x, w.z)
    return
}

// Полная выборка геологической опоры на грани (допускается выход gx/gz за границу грани)
geo_sample_all :: proc(m: ^Planet_Geo_Map, face: Cube_Face, gx, gz: i64) -> Geo_Sample {
    w := cube_wrap_cell(face, gx, gz, CUBE_FACE_HALF)
    cf, cx, cz := w.face, w.x, w.z

    out: Geo_Sample
    out.elev           = geo_sample_elev_l1(m, cf, cx, cz)
    out.tectonic       = sample_u8_bicubic(m.tectonic,       L1_EDGE, L1_HALF, L1_STEP, cf, cx, cz)
    out.roughness      = sample_u8_bicubic(m.roughness,      L2_EDGE, L2_HALF, L2_STEP, cf, cx, cz)
    out.magmatism      = sample_u8_bicubic(m.magmatism,      L2_EDGE, L2_HALF, L2_STEP, cf, cx, cz)
    out.sediment       = sample_u8_bicubic(m.sediment,       L2_EDGE, L2_HALF, L2_STEP, cf, cx, cz)
    out.metamorph      = sample_u8_bicubic(m.metamorph,      L2_EDGE, L2_HALF, L2_STEP, cf, cx, cz)
    out.crust_age      = sample_u8_bicubic(m.crust_age,      L2_EDGE, L2_HALF, L2_STEP, cf, cx, cz)
    out.ocean_fetch    = sample_u8_bilerp (m.ocean_fetch,    L3_EDGE, L3_HALF, L3_STEP, cf, cx, cz)
    out.soil_fertility = sample_u8_bicubic(m.soil_fertility, L3_EDGE, L3_HALF, L3_STEP, cf, cx, cz)
    out.temp_delta_c   = sample_i8_bicubic(m.temp_delta,     L4_EDGE, L4_HALF, L4_STEP, cf, cx, cz) * 0.25
    out.humidity       = sample_u8_bicubic(m.humidity,       L4_EDGE, L4_HALF, L4_STEP, cf, cx, cz)
    out.karst          = sample_u8_bicubic(m.karst,          L4_EDGE, L4_HALF, L4_STEP, cf, cx, cz)
    u_hyd, rdx, ph, sil, u_sal, plm := sample_ore_packed_bilerp(m.ore_packed, cf, cx, cz)
    out.ore_hydro, out.ore_redox, out.ore_ph_alk, out.ore_silica, out.ore_salinity, out.ore_plume =
    reconstruct_ore_factors(u_hyd, rdx, ph, sil, u_sal, plm,
    out.elev, out.ocean_fetch, out.magmatism, out.metamorph, out.sediment, out.humidity)
    return out
}

pack_ore_forming_factors :: #force_inline proc "contextless" (
magma, karst, humid, temp_norm: f32,
n_hydro, n_eh, n_ph, n_silica, n_sal, n_plume: f32,
) -> Ore_Packed {
    u_hyd := clamp(n_hydro  * 1.65 * 0.5 + 0.5, 0.0, 1.0)
    u_eh  := clamp(n_eh     * 1.65 * 0.5 + 0.5, 0.0, 1.0)
    u_ph  := clamp(n_ph     * 1.65 * 0.5 + 0.5, 0.0, 1.0)
    u_sil := clamp(n_silica * 1.65 * 0.5 + 0.5, 0.0, 1.0)
    u_sal := clamp(n_sal    * 1.65 * 0.5 + 0.5, 0.0, 1.0)
    u_plm := clamp(n_plume  * 1.65 * 0.5 + 0.5, 0.0, 1.0)

    redox_eh := clamp(0.50 - humid * 0.35 + temp_norm * 0.18 + (u_eh - 0.5) * 0.85, 0.0, 1.0)
    ph_alk   := clamp(0.50 + karst * 0.40 - magma * 0.35     + (u_ph - 0.5) * 0.75, 0.0, 1.0)
    plume    := clamp(u_plm * u_plm * math.sqrt(u_plm) * 1.15, 0.0, 1.0)

    return Ore_Packed{
        u_hyd  = u8(clamp(math.round(u_hyd    * 31.0), 0.0, 31.0)),
        redox  = u8(clamp(math.round(redox_eh * 63.0), 0.0, 63.0)),
        ph_alk = u8(clamp(math.round(ph_alk   * 63.0), 0.0, 63.0)),
        silica = u8(clamp(math.round(u_sil    * 63.0), 0.0, 63.0)),
        u_sal  = u8(clamp(math.round(u_sal    *  7.0), 0.0,  7.0)),
        plume  = u8(clamp(math.round(plume    * 63.0), 0.0, 63.0)),
    }
}

reconstruct_ore_factors :: #force_inline proc "contextless" (
u_hyd, redox, ph_alk, silica, u_sal, plume: f32,
elev_m, ocean_fetch, magma, metam, sed, humid: f32,
) -> (hydro, out_redox, out_ph_alk, out_silica, salinity, out_plume: f32) {
    coast_prox := geo_calc_coast_prox(elev_m, ocean_fetch)
    hydro      = clamp(magma * 0.60 + metam * 0.35 * u_hyd + u_hyd * 0.15, 0.0, 1.0)
    out_redox  = redox
    out_ph_alk = ph_alk
    out_silica = silica
    salinity   = clamp((1.0 - humid) * 0.55 + coast_prox * 0.25 + sed * 0.25 * u_sal, 0.0, 1.0)
    out_plume  = plume
    return
}

@(private = "file")
sample_ore_packed_bilerp :: #force_inline proc(plane: []Ore_Packed, face: Cube_Face, gx, gz: i64) -> (u_hyd, redox, ph_alk, silica, u_sal, plume: f32) {
    ux := (f64(gx) + 0.5) / f64(L3_STEP) - 0.5
    uz := (f64(gz) + 0.5) / f64(L3_STEP) - 0.5
    x0 := i64(math.floor(ux))
    z0 := i64(math.floor(uz))
    fx := f32(ux - f64(x0))
    fz := f32(uz - f64(z0))

    get :: #force_inline proc(p: []Ore_Packed, f: Cube_Face, x, z: i64) -> Ore_Packed {
        w := cube_wrap_cell(f, x, z, L3_HALF)
        if !w.ok do return {}
        return p[l3_idx(w.face, w.x, w.z)]
    }

    a := get(plane, face, x0,     z0)
    b := get(plane, face, x0 + 1, z0)
    c := get(plane, face, x0,     z0 + 1)
    d := get(plane, face, x0 + 1, z0 + 1)

    u_hyd  = bilerp_f32(f32(a.u_hyd),  f32(b.u_hyd),  f32(c.u_hyd),  f32(d.u_hyd),  fx, fz) * (1.0 / 31.0)
    redox  = bilerp_f32(f32(a.redox),  f32(b.redox),  f32(c.redox),  f32(d.redox),  fx, fz) * (1.0 / 63.0)
    ph_alk = bilerp_f32(f32(a.ph_alk), f32(b.ph_alk), f32(c.ph_alk), f32(d.ph_alk), fx, fz) * (1.0 / 63.0)
    silica = bilerp_f32(f32(a.silica), f32(b.silica), f32(c.silica), f32(d.silica), fx, fz) * (1.0 / 63.0)
    u_sal  = bilerp_f32(f32(a.u_sal),  f32(b.u_sal),  f32(c.u_sal),  f32(d.u_sal),  fx, fz) * (1.0 /  7.0)
    plume  = bilerp_f32(f32(a.plume),  f32(b.plume),  f32(c.plume),  f32(d.plume),  fx, fz) * (1.0 / 63.0)
    return
}

geo_sample_factors_at :: proc(m: ^Planet_Geo_Map, face: Cube_Face, gx, gz: i64) -> [NUM_FACTORS]f32 {
    w := cube_wrap_cell(face, gx, gz, CUBE_FACE_HALF)
    gs := geo_sample_all(m, w.face, w.x, w.z)
    return geo_sample_to_factors(&gs, m.planet, w.face, w.x, w.z)
}

// --- Геологически обоснованный выбор горной породы ---

geo_pick_rock_kind :: proc(gs: ^Geo_Sample, face: Cube_Face, gx, gy, gz, surface_y: i64) -> Rock_Kind {
    depth := surface_y - gy
    px, pz := cube_norm(f64(gx) + 0.5, f64(gz) + 0.5)
    v := cube_decode(face, px, pz)
    wave := math.sin(f32(v[0])*42000.0 + f32(v[1])*27000.0)*9.0 + math.cos(f32(v[2])*51000.0 - f32(v[0])*21000.0)*6.0
    sy := gy + i64(wave)

    if gs.magmatism > 0.45 {
        if depth < 40 || gy < 40 do return .Basalt
        return .Granite
    }

    if gs.sediment > 0.45 && depth < 140 {
        if gs.karst > 0.52 && ((sy >> 4) & 3) != 0 do return .Limestone
        band := (sy / 16) %% 3
        if band < 0 do band += 3
        switch band {
        case 0: return .Sandstone
        case 1: return .Limestone
        case:   return .Shale
        }
    }

    if gs.metamorph > 0.45 {
        return .Shale if ((sy / 20) & 1) == 0 else .Granite
    }

    if gs.crust_age > 0.65 || depth > 140 {
        return .Granite if ((sy / 28) & 3) != 0 else .Basalt
    }

    return .Limestone if ((sy / 18) & 1) == 0 else .Sandstone
}

// --- Работа с L5 (конкретные жилы, рудники, поселения, аномалии в CSR 6 x 256x256) ---

geo_bucket_idx_at :: #force_inline proc(face: Cube_Face, gx, gz: i64) -> (int, bool) {
    bx := octa_floor_div(gx, L3_STEP)
    bz := octa_floor_div(gz, L3_STEP)
    w := cube_wrap_cell(face, bx, bz, L3_HALF)
    if !w.ok do return 0, false
    return l3_idx(w.face, w.x, w.z), true
}

@(private = "file")
eval_l5_bucket_deposit :: proc(
m: ^Planet_Geo_Map,
bi: int,
kind: Mineral_Kind,
face: Cube_Face, gx, gy_rel, gz: i64,
) -> f32 {
    if m.bucket_count[bi] == 0 do return 0.0
    best_deposit: f32 = 0.0
    start := int(m.bucket_start[bi])
    cnt   := int(m.bucket_count[bi])
    for k in 0 ..< cnt {
        fid := m.bucket_items[start + k]
        st  := sync.atomic_load_explicit(&m.feat_states[fid], .Relaxed)
        if st == 0 do continue

        f := m.features[fid]
        if f.fkind != .Ore_Deposit && f.fkind != .Phenomenon do continue
        if Mineral_Kind(f.sub_id) != kind do continue

        fx_raw := geo_wq_to_block(f.wx_q)
        fz_raw := geo_wq_to_block(f.wz_q)
        fx, fz, uok := cube_unwrap_neighbor(face, f.face, fx_raw, fz_raw, CUBE_FACE_HALF)
        if !uok do continue

        fy  := geo_wy_rel_unpack(f.wy_rel)
        rad := f32(u32(f.radius_q) + 1) * 16.0

        dx := f32(gx - fx)
        dz := f32(gz - fz)
        dy := f32(gy_rel - fy) * 1.6
        d2 := (dx*dx + dz*dz + dy*dy) / (rad * rad)
        if d2 < 1.0 {
            attr := m.feat_attrs[fid]
            falloff := (1.0 - d2) * (1.0 - d2)
            conc := falloff * (f32(attr.intensity) / 31.0) * (f32(st) / 255.0)
            if conc > best_deposit do best_deposit = conc
        }
    }
    return best_deposit
}

geo_resource_concentration_at :: proc(m: ^Planet_Geo_Map, kind: Mineral_Kind, face: Cube_Face, gx, gy_rel, gz: i64) -> f32 {
    w := cube_wrap_cell(face, gx, gz, CUBE_FACE_HALF)
    factors := geo_sample_factors_at(m, w.face, w.x, w.z)
    depth := -gy_rel
    prov := eval_mineral_3d(&factors, kind, w.face, w.x, w.z, depth)
    if prov < 0.05 do return 0.0

    bi, ok := geo_bucket_idx_at(w.face, w.x, w.z)
    best_deposit: f32 = 0.0
    if ok {
        best_deposit = eval_l5_bucket_deposit(m, bi, kind, w.face, w.x, gy_rel, w.z)
    }

    bg := prov * 0.22
    return clamp(max(bg, best_deposit * (0.45 + 0.55 * prov)), 0.0, 1.0)
}

geo_deplete_feature :: proc(m: ^Planet_Geo_Map, fid: i32, delta: u8) -> u8 {
    if fid < 0 || int(fid) >= len(m.feat_states) do return 0
    ptr := &m.feat_states[fid]
    for {
        cur := sync.atomic_load_explicit(ptr, .Relaxed)
        if cur == 0 do return 0
        next := cur - delta if cur > delta else 0
        _, ok := sync.atomic_compare_exchange_weak_explicit(ptr, cur, next, .Acq_Rel, .Relaxed)
        if ok do return next
    }
}

geo_set_feature_state :: proc(m: ^Planet_Geo_Map, fid: i32, state: u8) {
    if fid < 0 || int(fid) >= len(m.feat_states) do return
    sync.atomic_store_explicit(&m.feat_states[fid], state, .Release)
}

geo_find_nearest_feature :: proc(
m: ^Planet_Geo_Map,
face: Cube_Face, gx, gz: i64,
kind: Geo_Feature_Kind,
max_dist_blocks: f32 = 16384.0,
) -> (fid: i32, feat: Geo_Feature, state: u8, dist: f32, found: bool) {
    w0 := cube_wrap_cell(face, gx, gz, CUBE_FACE_HALF)
    bx0 := octa_floor_div(w0.x, L3_STEP)
    bz0 := octa_floor_div(w0.z, L3_STEP)
    best_d2 := max_dist_blocks * max_dist_blocks

    for dz in -1 ..= 1 {
        for dx in -1 ..= 1 {
            w := cube_wrap_cell(w0.face, bx0 + i64(dx), bz0 + i64(dz), L3_HALF)
            if !w.ok do continue
            bi := l3_idx(w.face, w.x, w.z)
            start := int(m.bucket_start[bi])
            cnt   := int(m.bucket_count[bi])
            for k in 0 ..< cnt {
                id := m.bucket_items[start + k]
                f := m.features[id]
                if f.fkind != kind do continue
                fx, fz, uok := cube_unwrap_neighbor(w0.face, f.face, geo_wq_to_block(f.wx_q), geo_wq_to_block(f.wz_q), CUBE_FACE_HALF)
                if !uok do continue
                ddx := f32(w0.x - fx)
                ddz := f32(w0.z - fz)
                d2 := ddx*ddx + ddz*ddz
                if d2 < best_d2 {
                    best_d2 = d2
                    fid     = id
                    feat    = f
                    state   = sync.atomic_load_explicit(&m.feat_states[id], .Relaxed)
                    found   = true
                }
            }
        }
    }
    if found do dist = math.sqrt(best_d2)
    return
}

geo_query_8x8_chunks :: proc(
m: ^Planet_Geo_Map,
face: Cube_Face,
start_cx, start_cz: i64,
chunk_edge: i64,
out: ^[NUM_MINERALS]Geo_Report,
) {
    SAMPLES :: 16
    step    := (8 * chunk_edge) / SAMPLES
    x0      := start_cx * chunk_edge
    z0      := start_cz * chunk_edge

    sums:  [NUM_MINERALS]f32
    peaks: [NUM_MINERALS]f32
    hits:  [NUM_MINERALS]int

    for sz in 0 ..< SAMPLES {
        gz_raw := z0 + i64(sz) * step + step / 2
        for sx in 0 ..< SAMPLES {
            gx_raw := x0 + i64(sx) * step + step / 2
            w := cube_wrap_cell(face, gx_raw, gz_raw, CUBE_FACE_HALF)
            factors := geo_sample_factors_at(m, w.face, w.x, w.z)
            bi, ok  := geo_bucket_idx_at(w.face, w.x, w.z)

            for k in Mineral_Kind {
                ki := int(k)
                rule := MINERAL_TABLE[k]
                mid_depth := i64((i32(rule.depth_min) + i32(rule.depth_max)) / 2)
                prov := eval_mineral_3d(&factors, k, w.face, w.x, w.z, mid_depth)
                if prov < 0.05 do continue

                best_deposit: f32 = 0.0
                if ok {
                    best_deposit = eval_l5_bucket_deposit(m, bi, k, w.face, w.x, -mid_depth, w.z)
                }
                c := clamp(max(prov * 0.22, best_deposit * (0.45 + 0.55 * prov)), 0.0, 1.0)
                sums[ki] += c
                if c > peaks[ki] do peaks[ki] = c
                if c > 0.12 do hits[ki] += 1
            }
        }
    }

    inv_samples := 1.0 / f32(SAMPLES * SAMPLES)
    for k in Mineral_Kind {
        ki := int(k)
        rule := MINERAL_TABLE[k]
        out[ki] = Geo_Report{
            kind      = k,
            avg_conc  = sums[ki] * inv_samples,
            peak_conc = peaks[ki],
            prob_hit  = f32(hits[ki]) * inv_samples,
            depth_min = i32(rule.depth_min),
            depth_max = i32(rule.depth_max),
        }
    }
}

// --- Адаптер гидрологической сетки ---
// Поддерживает как 6-гранную кубосферу (len == L2_COUNT = 6 * 512x512),
// так и внешнюю равнопрямоугольную сетку 1024x1024.
geo_prepare_hydro_grid :: proc(m: ^Planet_Geo_Map, min_sea_fetch: u8, out_cells: []Geo_Hydro_Cell) {
    if len(out_cells) == L2_COUNT {
        for f in Cube_Face {
            fi := int(f)
            for hz in -L2_HALF ..< L2_HALF {
                l1_r := int(hz + L2_HALF) * 2
                l3_r := int(hz + L2_HALF) / 2
                l4_r := int(hz + L2_HALF) / 4
                for hx in -L2_HALF ..< L2_HALF {
                    l1_c := int(hx + L2_HALF) * 2
                    l3_c := int(hx + L2_HALF) / 2
                    l4_c := int(hx + L2_HALF) / 4

                    e     := elev_decode(m.elev[fi * L1_FACE_COUNT + l1_r * L1_EDGE + l1_c])
                    humid := f32(m.humidity[fi * L4_FACE_COUNT + l4_r * L4_EDGE + l4_c]) / 255.0
                    fetch := m.ocean_fetch[fi * L3_FACE_COUNT + l3_r * L3_EDGE + l3_c]

                    id := l2_idx(f, i64(hx), i64(hz))
                    out_cells[id] = Geo_Hydro_Cell{
                        elev   = e,
                        humid  = humid,
                        is_sea = (e < 0.0 && fetch >= min_sea_fetch),
                    }
                }
            }
        }
        return
    }

    // Совместимость со сторонним 1024x1024 буфером гидрологии (проекция сферы на 1024x1024)
    side := int(math.sqrt(f64(len(out_cells))))
    if side * side != len(out_cells) || side <= 0 do return
    for py in 0 ..< side {
        lat := (0.5 - (f64(py) + 0.5) / f64(side)) * math.PI
        clat, slat := math.cos(lat), math.sin(lat)
        for px in 0 ..< side {
            lon := ((f64(px) + 0.5) / f64(side) - 0.5) * 2.0 * math.PI
            v := Vec3d{clat * math.cos(lon), clat * math.sin(lon), slat}
            f, u, w := cube_encode(v)
            gx := clamp(i64(math.floor(u * f64(CUBE_FACE_HALF))), -CUBE_FACE_HALF, CUBE_FACE_HALF - 1)
            gz := clamp(i64(math.floor(w * f64(CUBE_FACE_HALF))), -CUBE_FACE_HALF, CUBE_FACE_HALF - 1)

            l1_c := clamp(int((gx + CUBE_FACE_HALF) / L1_STEP), 0, L1_EDGE - 1)
            l1_r := clamp(int((gz + CUBE_FACE_HALF) / L1_STEP), 0, L1_EDGE - 1)
            l3_c := clamp(int((gx + CUBE_FACE_HALF) / L3_STEP), 0, L3_EDGE - 1)
            l3_r := clamp(int((gz + CUBE_FACE_HALF) / L3_STEP), 0, L3_EDGE - 1)
            l4_c := clamp(int((gx + CUBE_FACE_HALF) / L4_STEP), 0, L4_EDGE - 1)
            l4_r := clamp(int((gz + CUBE_FACE_HALF) / L4_STEP), 0, L4_EDGE - 1)

            fi := int(f)
            e     := elev_decode(m.elev[fi * L1_FACE_COUNT + l1_r * L1_EDGE + l1_c])
            humid := f32(m.humidity[fi * L4_FACE_COUNT + l4_r * L4_EDGE + l4_c]) / 255.0
            fetch := m.ocean_fetch[fi * L3_FACE_COUNT + l3_r * L3_EDGE + l3_c]

            out_cells[py * side + px] = Geo_Hydro_Cell{
                elev   = e,
                humid  = humid,
                is_sea = (e < 0.0 && fetch >= min_sea_fetch),
            }
        }
    }
}

// ============================================================================
// Исполняемый код, ранее лежавший в Data.odin (слой Data не содержит процедур, п. 2.1)
// ============================================================================

smoothstep_f32 :: #force_inline proc "contextless" (edge0, edge1, x: f32) -> f32 {
    t := clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)
}

fast_tanh_f32 :: #force_inline proc "contextless" (x: f32) -> f32 {
    c := clamp(x, -8.0, 8.0)
    e2 := math.exp(2.0 * c)
    return (e2 - 1.0) / (e2 + 1.0)
}

vec3_norm :: #force_inline proc "contextless" (v: [3]f32) -> [3]f32 {
    l := math.sqrt(v[0]*v[0] + v[1]*v[1] + v[2]*v[2])
    if l < 1e-8 do return {0, 0, 1}
    inv := 1.0 / l
    return {v[0] * inv, v[1] * inv, v[2] * inv}
}

vec3_cross :: #force_inline proc "contextless" (a, b: [3]f32) -> [3]f32 {
    return {
        a[1]*b[2] - a[2]*b[1],
        a[2]*b[0] - a[0]*b[2],
        a[0]*b[1] - a[1]*b[0],
    }
}

bilerp_f32 :: #force_inline proc "contextless" (a, b, c, d, tx, tz: f32) -> f32 {
    v0 := a + (b - a) * tx
    v1 := c + (d - c) * tx
    return v0 + (v1 - v0) * tz
}

cubic4_f32 :: #force_inline proc "contextless" (p0, p1, p2, p3, t: f32) -> f32 {
    return p1 + 0.5 * t * (p2 - p0 + t * (2*p0 - 5*p1 + 4*p2 - p3 + t * (3*(p1 - p2) + p3 - p0)))
}

elev_encode :: #force_inline proc "contextless" (h: f32) -> i16 {
    q: f32
    if h > 512.0 {
        q = 8192.0 + (h - 512.0) * 2.0
    } else if h < -256.0 {
        q = -4096.0 + (h + 256.0) * 2.0
    } else {
        q = h * 16.0
    }
    return i16(clamp(math.round(q), -32000.0, 32000.0))
}

elev_decode :: #force_inline proc "contextless" (q: i16) -> f32 {
    if q > 8192  do return 512.0  + f32(q - 8192) * 0.5
    if q < -4096 do return -256.0 + f32(q + 4096) * 0.5
    return f32(q) * 0.0625
}

octa_floor_div :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    q := a / b
    if a % b != 0 && (a < 0) != (b < 0) do q -= 1
    return q
}

cube_rot_cell :: #force_inline proc "contextless" (x, z: i64, rot90: u8) -> (rx, rz: i64) {
    switch rot90 & 3 {
    case 0: return x, z
    case 1: return -z - 1, x
    case 2: return -x - 1, -z - 1
    case:   return z, -x - 1
    }
}

cube_rot_vec :: #force_inline proc "contextless" (dx, dz: i64, rot90: u8) -> (rx, rz: i64) {
    switch rot90 & 3 {
    case 0: return dx, dz
    case 1: return -dz, dx
    case 2: return -dx, -dz
    case:   return dz, -dx
    }
}

// Сферически-непрерывная обёртка ячейки по граням кубосферы (без изменения 4D-листа)
cube_wrap_cell :: proc "contextless" (face: Cube_Face, x, z, half: i64) -> Cube_Wrap {
    return cube_wrap_cell_4d(face, x, z, 0, half)
}

// Полная 4D-обёртка ячейки: 12 рёбер склеиваются изометрически, а 8 углов (out_x && out_z)
// разводятся по 4D-листам Римана w_sheet ∈ [0..3], устраняя коническую сингулярность 270° vs 360°
cube_wrap_cell_4d :: proc "contextless" (face: Cube_Face, x, z: i64, w_sheet: i32, half: i64) -> Cube_Wrap {
    f := face
    nx, nz := x, z
    sh := w_sheet & W_CORNER_SHEETS_MASK
    rot_tot: u8 = 0
    edge := half * 2

    for _ in 0 ..< 8 {
        out_x := nx >= half || nx < -half
        out_z := nz >= half || nz < -half
        if !out_x && !out_z {
            return Cube_Wrap{f, nx, nz, sh, rot_tot, true}
        }

        if out_x && out_z {
            ox := (nx - half) if nx >= half else (-half - 1 - nx)
            oz := (nz - half) if nz >= half else (-half - 1 - nz)
            if ox >= oz {
                dir := 0 if nx >= half else 2
                tr := CUBE_EDGE_TABLE[f][dir]
                tx := nx - edge if nx >= half else nx + edge
                nx, nz = cube_rot_cell(tx, nz, tr.rot90)
                f = tr.next_face
                rot_tot = (rot_tot + tr.rot90) & 3
                sh = (sh + 1) & W_CORNER_SHEETS_MASK
            } else {
                dir := 1 if nz >= half else 3
                tr := CUBE_EDGE_TABLE[f][dir]
                tz := nz - edge if nz >= half else nz + edge
                nx, nz = cube_rot_cell(nx, tz, tr.rot90)
                f = tr.next_face
                rot_tot = (rot_tot + tr.rot90) & 3
                sh = (sh - 1) & W_CORNER_SHEETS_MASK
            }
            continue
        }

        if nx >= half {
            tr := CUBE_EDGE_TABLE[f][0]
            nx, nz = cube_rot_cell(nx - edge, nz, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else if nx < -half {
            tr := CUBE_EDGE_TABLE[f][2]
            nx, nz = cube_rot_cell(nx + edge, nz, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else if nz >= half {
            tr := CUBE_EDGE_TABLE[f][1]
            nx, nz = cube_rot_cell(nx, nz - edge, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else {
            tr := CUBE_EDGE_TABLE[f][3]
            nx, nz = cube_rot_cell(nx, nz + edge, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        }
    }
    return Cube_Wrap{f, nx, nz, sh, rot_tot, false}
}

// Обратная развёртка координат соседней грани в касательную плоскость ref_face (для L5 через рёбра)
cube_unwrap_neighbor :: proc "contextless" (
ref_face, target_face: Cube_Face,
tx, tz, half: i64,
) -> (ux, uz: i64, ok: bool) {
    if ref_face == target_face do return tx, tz, true
    edge := half * 2
    for d in 0 ..< 4 {
        tr := CUBE_EDGE_TABLE[ref_face][d]
        if tr.next_face != target_face do continue
        rx, rz := cube_rot_cell(tx, tz, (4 - tr.rot90) & 3)
        switch d {
        case 0: rx += edge
        case 1: rz += edge
        case 2: rx -= edge
        case:   rz -= edge
        }
        return rx, rz, true
    }
    return 0, 0, false
}

cube_norm :: #force_inline proc "contextless" (x, z: f64) -> (px, pz: f64) {
    return x / CUBE_FACE_HALF, z / CUBE_FACE_HALF
}

// Равноугловая (equi-angular) проекция кубосферы -> единичная сфера S^2
cube_decode :: proc "contextless" (face: Cube_Face, px, pz: f64) -> Vec3d {
    b := CUBE_FACE_BASIS[face]
    tx := math.tan(clamp(px, -1.25, 1.25) * (math.PI * 0.25))
    tz := math.tan(clamp(pz, -1.25, 1.25) * (math.PI * 0.25))
    vx := b.n[0] + b.u[0]*tx + b.v[0]*tz
    vy := b.n[1] + b.u[1]*tx + b.v[1]*tz
    vz := b.n[2] + b.u[2]*tx + b.v[2]*tz
    inv := 1.0 / math.sqrt(vx*vx + vy*vy + vz*vz)
    return {vx * inv, vy * inv, vz * inv}
}

// Обратная равноугловая проекция единичной сферы S^2 -> (face, px, pz ∈ [-1..1])
cube_encode :: proc "contextless" (v: Vec3d) -> (face: Cube_Face, px, pz: f64) {
    ax, ay, az := abs(v[0]), abs(v[1]), abs(v[2])
    if az >= ax && az >= ay {
        face = .Pos_Z if v[2] >= 0 else .Neg_Z
    } else if ax >= ay && ax >= az {
        face = .Pos_X if v[0] >= 0 else .Neg_X
    } else {
        face = .Pos_Y if v[1] >= 0 else .Neg_Y
    }
    b := CUBE_FACE_BASIS[face]
    dn := v[0]*b.n[0] + v[1]*b.n[1] + v[2]*b.n[2]
    if dn < 1e-12 do return face, 0, 0
    du := (v[0]*b.u[0] + v[1]*b.u[1] + v[2]*b.u[2]) / dn
    dv := (v[0]*b.v[0] + v[1]*b.v[1] + v[2]*b.v[2]) / dn
    INV_PI4 :: 4.0 / math.PI
    px = math.atan(du) * INV_PI4
    pz = math.atan(dv) * INV_PI4
    return
}

cube_block_polarity :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> f64 {
    px, pz := cube_norm(f64(x) + 0.5, f64(z) + 0.5)
    v := cube_decode(face, px, pz)
    return v[2] * v[2]
}

climate_sea_level_temperature :: proc "contextless" (planet: Geo_Planet_Params, face: Cube_Face, x, z: i64) -> f32 {
    pol := cube_block_polarity(face, x, z)
    return planet.avg_temperature + f32((CLIMATE_POLARITY_MEAN - pol) * CLIMATE_POLE_EQUATOR_SPREAD)
}

// Мортон 2D (до 19 бит на ось = 38 бит) + 3 бита грани = 41 бит
morton_2d :: #force_inline proc "contextless" (x, z: u32) -> u64 {
    part1by1 :: #force_inline proc "contextless" (n: u32) -> u64 {
        v := u64(n & 0xFFFFF)
        v = (v | (v << 16)) & 0x0000_FFFF_0000_FFFF
        v = (v | (v << 8))  & 0x00FF_00FF_00FF_00FF
        v = (v | (v << 4))  & 0x0F0F_0F0F_0F0F_0F0F
        v = (v | (v << 2))  & 0x3333_3333_3333_3333
        v = (v | (v << 1))  & 0x5555_5555_5555_5555
        return v
    }
    return part1by1(x) | (part1by1(z) << 1)
}

morton_face_2d :: #force_inline proc "contextless" (face: Cube_Face, x, z: u32) -> u64 {
    return (u64(face) << 38) | morton_2d(x, z)
}

// Индексы в плоских массивах уровней (6 граней последовательно)
l1_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L1_FACE_COUNT + int(z + L1_HALF) * L1_EDGE + int(x + L1_HALF)
}

l2_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L2_FACE_COUNT + int(z + L2_HALF) * L2_EDGE + int(x + L2_HALF)
}

l3_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L3_FACE_COUNT + int(z + L3_HALF) * L3_EDGE + int(x + L3_HALF)
}

l4_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L4_FACE_COUNT + int(z + L4_HALF) * L4_EDGE + int(x + L4_HALF)
}

// Упаковка/распаковка координаты Geo_Feature (16-блочная сетка на грани 8.38M)
geo_block_to_wq :: #force_inline proc "contextless" (gx: i64) -> u32 {
    return u32(clamp((gx + CUBE_FACE_HALF) >> 4, 0, (1 << 19) - 1))
}

geo_wq_to_block :: #force_inline proc "contextless" (wq: u32) -> i64 {
    return (i64(wq) << 4) - CUBE_FACE_HALF + 8
}

// Упаковка/распаковка смещения от поверхности для 6-битного wy_rel (шаг 8 блоков, 48 = 0м)
geo_wy_rel_pack :: #force_inline proc "contextless" (wy_rel_blocks: f32) -> u16 {
    return u16(clamp(i32(math.round(wy_rel_blocks / 8.0)) + 48, 0, 63))
}

geo_wy_rel_unpack :: #force_inline proc "contextless" (wy_rel: u16) -> i64 {
    return (i64(wy_rel) - 48) * 8
}
