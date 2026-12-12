package world

import "core:fmt"
import "core:math"
import "core:os"
import "core:time"
import ts "../../AspidTS/aspid_tasks"
import gen "chunk_generation"
import geo "planet/geoologial"
import rv "planet/rivers"
import ck "../chunk"
import ct "../contracts"

// =============================================================================
// ORCHESTRATION: Инициализация мира/каскада, экспорт развёртки и карт кубосферы,
//                поиск спавна по всем 6 граням планеты.
// =============================================================================

world_gen_init :: proc(
params: ^WorldGenParams,
seed: i32,
frequency, base_height, height_amp: f32,
) -> bool {
    params.seed        = seed
    params.frequency   = frequency
    params.base_height = base_height
    params.height_amp  = height_amp
    params.planet      = geo.Geo_Planet_Params{
        avg_temperature = DEFAULT_PLANET.avg_temperature,
        water_world     = DEFAULT_PLANET.water_world,
    }
    return true
}

world_gen_shutdown :: proc(params: ^WorldGenParams) {
    _ = params
}

world_cascade_setup :: proc(
params: ^WorldGenParams,
seed: i32,
sea_level: i32,
planet := DEFAULT_PLANET,
save_dir := WORLD_SAVE_DIR,
sched: ^ts.Task_Scheduler = nil,
) -> bool {
    p := planet
    if p.planetary_rotation_period == 0 do p.planetary_rotation_period = PLANETARY_ROTATION_PERIOD_DEFAULT
    gp := geo.Geo_Planet_Params{
        avg_temperature = p.avg_temperature,
        water_world     = p.water_world,
    }
    params.planet = gp

    local_sched: ts.Task_Scheduler
    active_sched := sched
    owns_sched := false
    if active_sched == nil {
        if ts.scheduler_init(&local_sched, 0) {
            active_sched = &local_sched
            owns_sched = true
        }
    }
    defer if owns_sched do ts.scheduler_destroy(&local_sched)

    geo_map := new(geo.Planet_Geo_Map)
    geo_map^ = geo.geo_map_make()

    t0 := time.tick_now()
    geo.geo_setup_or_load(geo_map, active_sched, seed, gp, save_dir)
    fmt.println("[world] геология кубосферы готова за", time.duration_seconds(time.tick_since(t0)), "с")

    rivers := new(rv.River_Network)
    rivers^ = rv.river_network_make(WORLD_EDGE)
    t_riv := time.tick_now()
    if rv.river_network_load(rivers, seed, WORLD_EDGE, save_dir) {
        fmt.println("[world] речная сеть загружена за", time.duration_seconds(time.tick_since(t_riv)), "с")
    } else {
        geo_hydro := make([]geo.Geo_Hydro_Cell, rv.HYDRO_COUNT)
        hydro     := make([]rv.Hydro_Cell, rv.HYDRO_COUNT)
        defer {
            delete(geo_hydro)
            delete(hydro)
        }
        geo.geo_prepare_hydro_grid(geo_map, gen.RIVER_MIN_SEA_FETCH, geo_hydro)
        for i in 0 ..< rv.HYDRO_COUNT {
            hydro[i] = rv.Hydro_Cell{elev = geo_hydro[i].elev, humid = geo_hydro[i].humid, is_sea = geo_hydro[i].is_sea}
        }
        rv.river_network_generate(rivers, hydro, seed)
        fmt.println("[world] речная сеть построена за", time.duration_seconds(time.tick_since(t_riv)), "с")
        rv.river_network_save(rivers, seed, save_dir)
    }

    cascade := new(Height_Cascade)
    gen.height_cascade_init(cascade, geo_map, seed, gp, params.blocks)
    cascade.rivers   = rivers
    params.cascade   = cascade
    params.sea_level = sea_level
    return true
}


world_cascade_shutdown :: proc(params: ^WorldGenParams) {
    if params.cascade == nil do return
    if params.cascade.rivers != nil {
        rv.river_network_destroy(params.cascade.rivers)
        free(params.cascade.rivers)
        params.cascade.rivers = nil
    }
    gen.height_cascade_destroy(params.cascade)
    if params.cascade.geo_map != nil {
        geo.geo_map_destroy(params.cascade.geo_map)
        free(params.cascade.geo_map)
        params.cascade.geo_map = nil
    }
    free(params.cascade)
    params.cascade = nil
}


// --- 2. Экспорт карт планеты (BMP): развёртка куба 4x3 (2048x1536) + equirect (2048x1024) ---

@(private = "file")
bmp_set_pixel :: #force_inline proc "contextless" (buf: []u8, width, height, x, y: int, r, g, b: u8) {
    if x < 0 || x >= width || y < 0 || y >= height do return
    off := 54 + (y * width + x) * 3
    buf[off + 0] = b
    buf[off + 1] = g
    buf[off + 2] = r
}

@(private = "file")
bmp_draw_cross :: proc "contextless" (buf: []u8, width, height, cx, cy, radius: int, r, g, b: u8) {
    for d in -radius ..= radius {
        bmp_set_pixel(buf, width, height, cx + d, cy, r, g, b)
        bmp_set_pixel(buf, width, height, cx, cy + d, r, g, b)
    }
}

@(private = "file")
write_bmp_24 :: proc(path: string, width, height: int, buf: []u8) -> bool {
    img_bytes := u32(width * height * 3)
    (^BMP_File_Header)(&buf[0])^ = BMP_File_Header{bf_type = 0x4D42, bf_size = 54 + img_bytes, bf_off_bits = 54}
    (^BMP_Info_Header)(&buf[14])^ = BMP_Info_Header{
        bi_size = 40, bi_width = i32(width), bi_height = -i32(height),
        bi_planes = 1, bi_bit_count = 24, bi_size_image = img_bytes,
    }
    if err := os.write_entire_file(path, buf); err != nil {
        fmt.eprintln("[world] не удалось записать карту планеты:", path, err)
        return false
    }
    return true
}

@(private = "file")
lerp_rgb :: #force_inline proc "contextless" (a, b: [3]u8, t: f32) -> (u8, u8, u8) {
    k := clamp(t, 0.0, 1.0)
    return u8(f32(a[0]) + (f32(b[0]) - f32(a[0])) * k),
    u8(f32(a[1]) + (f32(b[1]) - f32(a[1])) * k),
    u8(f32(a[2]) + (f32(b[2]) - f32(a[2])) * k)
}

@(private = "file")
eval_relief_pixel :: proc "contextless" (h, temp: f32) -> (u8, u8, u8) {
    if h < 0 {
        if h > -180.0 do return 52, 155, 210
        t := clamp((-h - 180.0) / (geo.MAX_OCEAN_DEPTH - 180.0), 0.0, 1.0)
        return lerp_rgb({34, 118, 182}, {8, 22, 72}, t)
    }
    if temp < -1.5 do return lerp_rgb({215, 224, 240}, {255, 255, 255}, clamp((-temp - 1.5) / 14.0, 0.0, 1.0))
    if h < 4.0     do return 218, 204, 140
    if h < 450.0   do return lerp_rgb({48, 142, 54}, {140, 165, 72}, (h - 4.0) / 446.0)
    return lerp_rgb({135, 112, 74}, {132, 130, 136}, clamp((h - 450.0) / 1800.0, 0.0, 1.0))
}

// Сетка развёртки куба 4x3 без швов: [Pos_Z вверху], [Neg_X | Neg_Y | Pos_X | Pos_Y в центре], [Neg_Z внизу]
@(private = "file")
CUBE_NET_SLOT := [Cube_Face][2]int{
    .Pos_Z = {1, 0},
    .Neg_Z = {1, 2},
    .Pos_X = {2, 1},
    .Neg_X = {0, 1},
    .Pos_Y = {3, 1},
    .Neg_Y = {1, 1},
}

world_export_planet_maps :: proc{
    world_export_planet_maps_geo,
    world_export_planet_maps_planet,
    world_export_planet_maps_geo_2d,
    world_export_planet_maps_planet_2d,
}

world_export_planet_maps_geo_2d :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
save_dir: string,
spawn_bx, spawn_bz: i64,
planet := gen.DEFAULT_GEO_PLANET,
rivers: ^rv.River_Network = nil,
) {
    world_export_planet_maps_geo(m, sea_level, save_dir, .Pos_Z, spawn_bx, spawn_bz, planet, rivers)
}

world_export_planet_maps_planet_2d :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
save_dir: string,
spawn_bx, spawn_bz: i64,
planet: Planet_Data,
rivers: ^rv.River_Network = nil,
) {
    world_export_planet_maps_planet(m, sea_level, save_dir, .Pos_Z, spawn_bx, spawn_bz, planet, rivers)
}

world_export_planet_maps_planet :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
save_dir: string,
spawn_face: Cube_Face,
spawn_bx, spawn_bz: i64,
planet: Planet_Data,
rivers: ^rv.River_Network = nil,
) {
    gp := geo.Geo_Planet_Params{avg_temperature = planet.avg_temperature, water_world = planet.water_world}
    world_export_planet_maps_geo(m, sea_level, save_dir, spawn_face, spawn_bx, spawn_bz, gp, rivers)
}

world_export_planet_maps_geo :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
save_dir: string,
spawn_face: Cube_Face,
spawn_bx, spawn_bz: i64,
planet := gen.DEFAULT_GEO_PLANET,
rivers: ^rv.River_Network = nil,
) {
    _ = sea_level
    if m == nil do return

    FACE_SZ :: geo.L2_EDGE // 512
    NET_W   :: FACE_SZ * 4 // 2048
    NET_H   :: FACE_SZ * 3 // 1536
    EQ_W    :: 2048
    EQ_H    :: 1024
    gp := planet

    relief_buf  := make([]u8, 54 + NET_W * NET_H * 3)
    climate_buf := make([]u8, 54 + NET_W * NET_H * 3)
    geology_buf := make([]u8, 54 + NET_W * NET_H * 3)
    eq_buf      := make([]u8, 54 + EQ_W * EQ_H * 3)
    defer {
        delete(relief_buf); delete(climate_buf); delete(geology_buf); delete(eq_buf)
    }

    for f in Cube_Face {
        slot := CUBE_NET_SLOT[f]
        ox := slot[0] * FACE_SZ
        oy := slot[1] * FACE_SZ
        fi := int(f)

        for ly in 0 ..< FACE_SZ {
        // Сверху вниз: v убывает от +L2_HALF-1 до -L2_HALF
            l2_r := (FACE_SZ - 1) - ly
            bz   := (i64(l2_r) - geo.L2_HALF) * geo.L2_STEP + geo.L2_STEP / 2
            l1_r := l2_r * 2
            l4_r := l2_r / 4
            for lx in 0 ..< FACE_SZ {
                bx := (i64(lx) - geo.L2_HALF) * geo.L2_STEP + geo.L2_STEP / 2
                i1 := fi * geo.L1_FACE_COUNT + l1_r * geo.L1_EDGE + lx * 2
                i2 := fi * geo.L2_FACE_COUNT + l2_r * geo.L2_EDGE + lx
                i4 := fi * geo.L4_FACE_COUNT + l4_r * geo.L4_EDGE + lx / 4

                h := geo.elev_decode(m.elev[i1])
                temp := geo.climate_sea_level_temperature(gp, f, bx, bz) + f32(m.temp_delta[i4]) * 0.25
                if h > 0 do temp -= h * geo.CLIMATE_LAPSE_RATE

                rr, rg_c, rb := eval_relief_pixel(h, temp)

                cr, cg, cb: u8
                switch {
                case temp < -10.0: cr, cg, cb = 225, 242, 255
                case temp < 2.0:   cr, cg, cb = lerp_rgb({175, 215, 235}, {105, 165, 148}, (temp + 10.0) / 12.0)
                case temp < 18.0:  cr, cg, cb = lerp_rgb({70, 152, 82}, {152, 188, 72}, (temp - 2.0) / 16.0)
                case:
                    if m.humidity[i4] < 90 { cr, cg, cb = 232, 182, 82 } else { cr, cg, cb = 28, 132, 46 }
                }
                if h < 0 {
                    cr = u8(f32(cr) * 0.42)
                    cg = u8(f32(cg) * 0.52)
                    cb = u8(min(255.0, f32(cb) * 0.78 + 48.0))
                }

                gr, gg, gb := m.magmatism[i2], m.sediment[i2], m.crust_age[i2]

                if lx == 0 || lx == FACE_SZ - 1 || ly == 0 || ly == FACE_SZ - 1 {
                    rr = u8((int(rr) + 255) / 2)
                    rg_c = u8((int(rg_c) + 225) / 2)
                    rb = u8((int(rb) + 45) / 2)
                }

                bmp_set_pixel(relief_buf,  NET_W, NET_H, ox + lx, oy + ly, rr, rg_c, rb)
                bmp_set_pixel(climate_buf, NET_W, NET_H, ox + lx, oy + ly, cr, cg, cb)
                bmp_set_pixel(geology_buf, NET_W, NET_H, ox + lx, oy + ly, gr, gg, gb)
            }
        }
    }

    for py in 0 ..< EQ_H {
        lat := (0.5 - (f64(py) + 0.5) / f64(EQ_H)) * math.PI
        cos_lat, sin_lat := math.cos(lat), math.sin(lat)
        for px in 0 ..< EQ_W {
            lon := ((f64(px) + 0.5) / f64(EQ_W) - 0.5) * 2.0 * math.PI
            v := Vec3d{cos_lat * math.cos(lon), cos_lat * math.sin(lon), sin_lat}
            f, opx, opz := cube_encode(v)
            bx := clamp(i64(math.floor(opx * f64(CUBE_FACE_HALF))), -CUBE_FACE_HALF, CUBE_FACE_HALF - 1)
            bz := clamp(i64(math.floor(opz * f64(CUBE_FACE_HALF))), -CUBE_FACE_HALF, CUBE_FACE_HALF - 1)

            gs := geo.geo_sample_all(m, f, bx, bz)
            temp := geo.climate_sea_level_temperature(gp, f, bx, bz) + gs.temp_delta_c
            if gs.elev > 0 do temp -= gs.elev * geo.CLIMATE_LAPSE_RATE

            rr, rg_c, rb := eval_relief_pixel(gs.elev, temp)
            if abs(lat) < 0.008 do rr, rg_c, rb = 255, 225, 45
            bmp_set_pixel(eq_buf, EQ_W, EQ_H, px, py, rr, rg_c, rb)
        }
    }

    if rivers != nil {
        for seg in rivers.segments {
            slot := CUBE_NET_SLOT[seg.face]
            rx := slot[0] * FACE_SZ + int((i64(math.round(seg.x0)) + CUBE_FACE_HALF) / geo.L2_STEP)
            ry := slot[1] * FACE_SZ + (FACE_SZ - 1 - int((i64(math.round(seg.z0)) + CUBE_FACE_HALF) / geo.L2_STEP))
            bmp_set_pixel(relief_buf, NET_W, NET_H, rx, ry, 75, 210, 255)

            u, w := geo.cube_norm(seg.x0, seg.z0)
            v := geo.cube_decode(seg.face, u, w)
            lon := math.atan2(v[1], v[0])
            lat := math.asin(clamp(v[2], -1.0, 1.0))
            ex := int((lon / (2.0 * math.PI) + 0.5) * f64(EQ_W))
            ey := int((0.5 - lat / math.PI) * f64(EQ_H))
            bmp_set_pixel(eq_buf, EQ_W, EQ_H, ex, ey, 75, 210, 255)
        }
    }

    for f, fi in m.features {
        if m.feat_states[fi] == 0 do continue
        if f.fkind != .Settlement && f.fkind != .Mine_Struct do continue
        fx := geo.geo_wq_to_block(f.wx_q)
        fz := geo.geo_wq_to_block(f.wz_q)
        slot := CUBE_NET_SLOT[f.face]
        px := slot[0] * FACE_SZ + int((fx + CUBE_FACE_HALF) / geo.L2_STEP)
        py := slot[1] * FACE_SZ + (FACE_SZ - 1 - int((fz + CUBE_FACE_HALF) / geo.L2_STEP))
        if f.fkind == .Settlement {
            bmp_set_pixel(geology_buf, NET_W, NET_H, px, py, 255, 255, 180)
        } else {
            bmp_set_pixel(geology_buf, NET_W, NET_H, px, py, 255, 140, 40)
        }
    }

    sp_slot := CUBE_NET_SLOT[spawn_face]
    spx := sp_slot[0] * FACE_SZ + int((spawn_bx + CUBE_FACE_HALF) / geo.L2_STEP)
    spy := sp_slot[1] * FACE_SZ + (FACE_SZ - 1 - int((spawn_bz + CUBE_FACE_HALF) / geo.L2_STEP))
    for buf in ([3][]u8{relief_buf, climate_buf, geology_buf}) {
        bmp_draw_cross(buf, NET_W, NET_H, spx, spy, 10, 255, 35, 35)
    }

    if write_bmp_24(fmt.tprintf("%s/map_relief.bmp", save_dir),   NET_W, NET_H, relief_buf)  do fmt.println("[world] сохранена карта рельефа (куб 4x3)")
    if write_bmp_24(fmt.tprintf("%s/map_climate.bmp", save_dir),  NET_W, NET_H, climate_buf) do fmt.println("[world] сохранена карта климата (куб 4x3)")
    if write_bmp_24(fmt.tprintf("%s/map_geology.bmp", save_dir),  NET_W, NET_H, geology_buf) do fmt.println("[world] сохранена карта геологии (куб 4x3)")
    if write_bmp_24(fmt.tprintf("%s/map_equirect.bmp", save_dir), EQ_W,  EQ_H,  eq_buf)      do fmt.println("[world] сохранена сферическая развёртка")
}

// --- 3. Выбор точек спавна и поиск суши по всем 6 граням кубосферы ---

@(private = "file")
Spawn_Candidate :: struct {
    face:  Cube_Face,
    sx, sz: i64,
    score: f32,
}

world_pick_spawn_segments :: proc{
    world_pick_spawn_segments_geo,
    world_pick_spawn_segments_planet,
    world_pick_spawn_segments_geo_2d,
    world_pick_spawn_segments_planet_2d,
}

world_pick_spawn_segments_planet_2d :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
out: [][2]i64,
planet: Planet_Data,
) -> int {
    gp := geo.Geo_Planet_Params{avg_temperature = planet.avg_temperature, water_world = planet.water_world}
    return world_pick_spawn_segments_geo_2d(m, sea_level, out, gp)
}

world_pick_spawn_segments_geo_2d :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
out: [][2]i64,
planet := gen.DEFAULT_GEO_PLANET,
) -> int {
    _ = sea_level
    if m == nil || len(out) == 0 do return 0

    best: [32]Spawn_Candidate
    best_count := 0
    max_keep := min(len(out), len(best))
    gp := planet
    f := Cube_Face.Pos_Z

    margin :: i64(16)
    for pass in 0 ..< 3 {
        min_elev: f32  = 30.0 if pass == 0 else (5.0 if pass == 1 else 1.0)
        max_elev: f32  = 220.0 if pass == 0 else 4000.0
        max_rough: f32 = 0.28 if pass == 0 else 1.0
        stride: i64    = 1 if pass == 2 else 4

        for sz := -HALF_SEGMENTS + margin; sz < HALF_SEGMENTS - margin; sz += stride {
            for sx := -HALF_SEGMENTS + margin; sx < HALF_SEGMENTS - margin; sx += stride {
                bx := sx * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
                bz := sz * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
                gs := geo.geo_sample_all(m, f, bx, bz)

                if gs.elev < min_elev || gs.elev > max_elev do continue
                if gs.roughness > max_rough do continue
                if pass == 0 && gs.tectonic > 0.25 do continue

                temp := geo.climate_sea_level_temperature(gp, f, bx, bz) + gs.temp_delta_c
                if pass == 0 && (temp < 6.0 || temp > 27.0) do continue

                dist_bias := f32(abs(sx) + abs(sz)) * 0.012
                score := abs(temp - 18.0) +
                abs(gs.elev - 90.0) * 0.15 +
                gs.roughness * 30.0 +
                gs.tectonic * 25.0 -
                gs.soil_fertility * 12.0 +
                dist_bias

                too_close := false
                for i in 0 ..< best_count {
                    if abs(best[i].sx - sx) < 32 && abs(best[i].sz - sz) < 32 {
                        too_close = true
                        if score < best[i].score do best[i] = Spawn_Candidate{f, sx, sz, score}
                        break
                    }
                }
                if too_close do continue

                if best_count < max_keep {
                    best[best_count] = Spawn_Candidate{f, sx, sz, score}
                    best_count += 1
                } else {
                    worst_idx := 0
                    for i in 1 ..< best_count {
                        if best[i].score > best[worst_idx].score do worst_idx = i
                    }
                    if score < best[worst_idx].score do best[worst_idx] = Spawn_Candidate{f, sx, sz, score}
                }
            }
        }
        if best_count > 0 do break
    }

    for i in 1 ..< best_count {
        cur := best[i]
        j := i - 1
        for j >= 0 && best[j].score > cur.score {
            best[j + 1] = best[j]
            j -= 1
        }
        best[j + 1] = cur
    }

    for i in 0 ..< best_count do out[i] = {best[i].sx, best[i].sz}
    return best_count
}

world_pick_spawn_segments_planet :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
out: []Spawn_Target,
planet: Planet_Data,
) -> int {
    gp := geo.Geo_Planet_Params{avg_temperature = planet.avg_temperature, water_world = planet.water_world}
    return world_pick_spawn_segments_geo(m, sea_level, out, gp)
}

world_pick_spawn_segments_geo :: proc(
m: ^geo.Planet_Geo_Map,
sea_level: i32,
out: []Spawn_Target,
planet := gen.DEFAULT_GEO_PLANET,
) -> int {
    _ = sea_level
    if m == nil || len(out) == 0 do return 0

    best: [32]Spawn_Candidate
    best_count := 0
    max_keep := min(len(out), len(best))
    gp := planet

    margin :: i64(16)
    for pass in 0 ..< 3 {
        min_elev: f32  = 30.0 if pass == 0 else (5.0 if pass == 1 else 1.0)
        max_elev: f32  = 220.0 if pass == 0 else 4000.0
        max_rough: f32 = 0.28 if pass == 0 else 1.0
        stride: i64    = 1 if pass == 2 else 4

        for f in Cube_Face {
            for sz := -HALF_SEGMENTS + margin; sz < HALF_SEGMENTS - margin; sz += stride {
                for sx := -HALF_SEGMENTS + margin; sx < HALF_SEGMENTS - margin; sx += stride {
                    bx := sx * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
                    bz := sz * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
                    gs := geo.geo_sample_all(m, f, bx, bz)

                    if gs.elev < min_elev || gs.elev > max_elev do continue
                    if gs.roughness > max_rough do continue
                    if pass == 0 && gs.tectonic > 0.25 do continue

                    temp := geo.climate_sea_level_temperature(gp, f, bx, bz) + gs.temp_delta_c
                    if pass == 0 && (temp < 6.0 || temp > 27.0) do continue

                    dist_bias := f32(abs(sx) + abs(sz)) * 0.012
                    score := abs(temp - 18.0) +
                    abs(gs.elev - 90.0) * 0.15 +
                    gs.roughness * 30.0 +
                    gs.tectonic * 25.0 -
                    gs.soil_fertility * 12.0 +
                    dist_bias

                    too_close := false
                    for i in 0 ..< best_count {
                        if best[i].face == f && abs(best[i].sx - sx) < 32 && abs(best[i].sz - sz) < 32 {
                            too_close = true
                            if score < best[i].score do best[i] = Spawn_Candidate{f, sx, sz, score}
                            break
                        }
                    }
                    if too_close do continue

                    if best_count < max_keep {
                        best[best_count] = Spawn_Candidate{f, sx, sz, score}
                        best_count += 1
                    } else {
                        worst_idx := 0
                        for i in 1 ..< best_count {
                            if best[i].score > best[worst_idx].score do worst_idx = i
                        }
                        if score < best[worst_idx].score do best[worst_idx] = Spawn_Candidate{f, sx, sz, score}
                    }
                }
            }
        }
        if best_count > 0 do break
    }

    for i in 1 ..< best_count {
        cur := best[i]
        j := i - 1
        for j >= 0 && best[j].score > cur.score {
            best[j + 1] = best[j]
            j -= 1
        }
        best[j + 1] = cur
    }

    for i in 0 ..< best_count {
        out[i] = Spawn_Target{
            face = best[i].face,
            x    = best[i].sx,
            z    = best[i].sz,
            bw   = cube_pack_bw(best[i].face, 0),
        }
    }
    return best_count
}

world_find_nearest_land_segments :: proc{
    world_find_nearest_land_segments_face,
    world_find_nearest_land_segments_2d,
}

world_find_nearest_land_segments_face :: proc(
m: ^geo.Planet_Geo_Map,
origin_face: Cube_Face, origin_bx, origin_bz: i64,
out: []Spawn_Target,
) -> int {
    if m == nil || len(out) == 0 do return 0

    osx, osz := octa_block_to_segment(origin_bx, origin_bz)
    found := 0
    max_ring := i64(HALF_SEGMENTS - 2)

    check_seg :: proc(m: ^geo.Planet_Geo_Map, f: Cube_Face, sx, sz: i64, out: []Spawn_Target, found: ^int) -> bool {
        w := cube_wrap_segment(f, sx, sz)
        if !w.ok do return false
        bx := w.x * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
        bz := w.z * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2
        if geo.geo_sample_elev_l1(m, w.face, bx, bz) >= 2.0 {
            out[found^] = Spawn_Target{w.face, w.x, w.z, cube_pack_bw(w.face, 0)}
            found^ += 1
            return found^ >= len(out)
        }
        return false
    }

    if check_seg(m, origin_face, osx, osz, out, &found) do return found

    for ring: i64 = 1; ring <= max_ring; ring += 1 {
        for d := -ring; d <= ring; d += 1 {
            if check_seg(m, origin_face, osx + d, osz - ring, out, &found) do return found
            if check_seg(m, origin_face, osx + d, osz + ring, out, &found) do return found
        }
        for d := -ring + 1; d <= ring - 1; d += 1 {
            if check_seg(m, origin_face, osx - ring, osz + d, out, &found) do return found
            if check_seg(m, origin_face, osx + ring, osz + d, out, &found) do return found
        }
    }
    return found
}

world_find_nearest_land_segments_2d :: proc(m: ^geo.Planet_Geo_Map, origin_bx, origin_bz: i64, out: [][2]i64) -> int {
    tmp := make([]Spawn_Target, len(out), context.temp_allocator)
    n := world_find_nearest_land_segments_face(m, .Pos_Z, origin_bx, origin_bz, tmp)
    for i in 0 ..< n do out[i] = {tmp[i].x, tmp[i].z}
    return n
}

world_find_spawn_from_map :: proc{
    world_find_spawn_from_map_face,
    world_find_spawn_from_map_2d,
}

world_find_spawn_from_map_face :: proc(
m: ^geo.Planet_Geo_Map,
origin_face: Cube_Face, origin_bx, origin_bz: i64,
out: []Spawn_Target,
) -> int {
    if m == nil || len(m.elev) < geo.L1_COUNT || len(out) == 0 do return 0

    oc   := int(geo.octa_floor_div(origin_bx, geo.L1_STEP) + geo.L1_HALF)
    orow := int(geo.octa_floor_div(origin_bz, geo.L1_STEP) + geo.L1_HALF)

    found := 0
    check_cell :: proc(m: ^geo.Planet_Geo_Map, face: Cube_Face, col, row: int, out: []Spawn_Target, found: ^int) -> bool {
        wc := geo.cube_wrap_cell(face, i64(col - geo.L1_HALF), i64(row - geo.L1_HALF), geo.L1_HALF)
        if !wc.ok do return false
        h := geo.elev_decode(m.elev[geo.l1_idx(wc.face, wc.x, wc.z)])
        if h < 6.0 do return false

        for d in ([4][2]i64{{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) {
            wn := geo.cube_wrap_cell(wc.face, wc.x + d[0], wc.z + d[1], geo.L1_HALF)
            if !wn.ok || geo.elev_decode(m.elev[geo.l1_idx(wn.face, wn.x, wn.z)]) < 2.0 do return false
        }

        bx := wc.x * geo.L1_STEP + geo.L1_STEP / 2
        bz := wc.z * geo.L1_STEP + geo.L1_STEP / 2
        out[found^] = Spawn_Target{wc.face, bx, bz, cube_pack_bw(wc.face, 0)}
        found^ += 1
        return found^ >= len(out)
    }

    if check_cell(m, origin_face, oc, orow, out, &found) do return found

    max_ring := geo.L1_HALF - 1
    for ring := 1; ring <= max_ring; ring += 1 {
        for d := -ring; d <= ring; d += 1 {
            if check_cell(m, origin_face, oc + d, orow - ring, out, &found) do return found
            if check_cell(m, origin_face, oc + d, orow + ring, out, &found) do return found
        }
        for d := -ring + 1; d <= ring - 1; d += 1 {
            if check_cell(m, origin_face, oc - ring, orow + d, out, &found) do return found
            if check_cell(m, origin_face, oc + ring, orow + d, out, &found) do return found
        }
    }
    return found
}

world_find_spawn_from_map_2d :: proc(m: ^geo.Planet_Geo_Map, origin_bx, origin_bz: i64, out: [][2]i64) -> int {
    tmp := make([]Spawn_Target, len(out), context.temp_allocator)
    n := world_find_spawn_from_map_face(m, .Pos_Z, origin_bx, origin_bz, tmp)
    for i in 0 ..< n do out[i] = {tmp[i].x, tmp[i].z}
    return n
}

Spawn_Fit_Proc :: #type proc(ctx: rawptr, pos: Quant_Pos) -> bool

@(private = "file")
is_air_at :: proc(store: ^ck.Chunk_Store, bx, by, bz, bw: i64, cache: ^Chunk_Cache) -> bool {
    _ = bw
    coord := ck.Chunk_Coord{
        i32(bx >> CHUNK_SHIFT),
        i32(by >> CHUNK_SHIFT),
        i32(bz >> CHUNK_SHIFT),
        0,
    }
    if coord.y < WORLD_MIN_CHUNK_Y do return false
    if coord.y > WORLD_MAX_CHUNK_Y do return true

    hdr: ^ck.Chunk_Header
    if cache.valid && cache.coord == coord {
        hdr = cache.hdr
    } else {
        hdr = ck.chunk_find(store, coord)
        cache.coord, cache.hdr, cache.valid = coord, hdr, true
    }
    if hdr == nil do return false
    return ck.chunk_get_block(
    hdr,
    int(bx & CHUNK_MASK),
    int(by & CHUNK_MASK),
    int(bz & CHUNK_MASK),
    ) == 0
}

@(private = "file")
try_spawn_at_xz :: proc(
store: ^ck.Chunk_Store,
gen: ^WorldGenParams,
view: ct.Blocks_Read_View,
bx, bz, bw: i64,
can_fit: Spawn_Fit_Proc,
fit_ctx: rawptr,
) -> (Quant_Pos, bool) {
    cx := bx >> CHUNK_SHIFT
    cz := bz >> CHUNK_SHIFT
    cw := bw >> CHUNK_SHIFT

    heights: [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32
    cascade_chunk_heights(gen.cascade, cx, cz, &heights)
    est_h := heights[int(bx & CHUNK_MASK) + int(bz & CHUNK_MASK) * ck.CHUNK_EDGE]
    if est_h < 1.0 do return {}, false

    est_surface_y := i64(gen.sea_level) + i64(math.round(est_h))
    center_cy := i32(est_surface_y >> CHUNK_SHIFT)

    for cy := center_cy + 1; cy >= center_cy - 1; cy -= 1 {
        coord := ck.Chunk_Coord{i32(cx), cy, i32(cz), i32(cw)}
        if ck.chunk_find(store, coord) == nil {
            chunk_load_or_generate(store, coord, gen, WORLD_SAVE_DIR)
        }
    }

    cache: Chunk_Cache
    top_y := min(est_surface_y + 16, i64(center_cy + 1) * CHUNK_EDGE_BLOCKS + CHUNK_MASK)
    bot_y := max(i64(gen.sea_level), max(est_surface_y - 16, i64(center_cy - 1) * CHUNK_EDGE_BLOCKS))

    for by := top_y; by >= bot_y; by -= 1 {
        if solid_at(store, view, bx, by, bz, bw, &cache) {
            feet_y := by + 1
            if feet_y > i64(gen.sea_level) &&
            is_air_at(store, bx, feet_y, bz, bw, &cache) &&
            is_air_at(store, bx, feet_y + 1, bz, bw, &cache) {
                spawn_q := Quant_Pos{
                    bx * QUANTS_PER_BLOCK + QUANTS_PER_BLOCK / 2,
                    feet_y * QUANTS_PER_BLOCK,
                    bz * QUANTS_PER_BLOCK + QUANTS_PER_BLOCK / 2,
                    0,
                }
                if can_fit == nil || can_fit(fit_ctx, spawn_q) {
                    return spawn_q, true
                }
            }
        }
    }
    return {}, false
}

@(private = "file")
try_spawn_in_segment :: proc(
store: ^ck.Chunk_Store,
gen: ^WorldGenParams,
view: ct.Blocks_Read_View,
seg_x, seg_z, bw: i64,
can_fit: Spawn_Fit_Proc,
fit_ctx: rawptr,
) -> (Quant_Pos, bool) {
    offsets := [?][2]i64{{0, 0}, {32, 0}, {0, 32}, {-32, 0}, {0, -32}, {64, 64}, {-64, -64}}
    base_bx := seg_x * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2 + 16
    base_bz := seg_z * WORLD_SEGMENT_EDGE + WORLD_SEGMENT_EDGE / 2 + 16

    for off in offsets {
        if q, ok := try_spawn_at_xz(store, gen, view, base_bx + off[0], base_bz + off[1], bw, can_fit, fit_ctx); ok do return q, true
    }

    seg_x0 := seg_x * WORLD_SEGMENT_EDGE + 16
    seg_z0 := seg_z * WORLD_SEGMENT_EDGE + 16
    for dz: i64 = 128; dz < WORLD_SEGMENT_EDGE; dz += 256 {
        for dx: i64 = 128; dx < WORLD_SEGMENT_EDGE; dx += 256 {
            if q, ok := try_spawn_at_xz(store, gen, view, seg_x0 + dx, seg_z0 + dz, bw, can_fit, fit_ctx); ok do return q, true
        }
    }
    return {}, false
}

world_find_safe_spawn_point :: proc(
store: ^ck.Chunk_Store,
gen: ^WorldGenParams,
view: ct.Blocks_Read_View,
can_fit: Spawn_Fit_Proc = nil,
fit_ctx: rawptr = nil,
) -> (Quant_Pos, bool) {
    if gen.cascade == nil {
        return Quant_Pos{16 * QUANTS_PER_BLOCK, 1 * QUANTS_PER_BLOCK, 16 * QUANTS_PER_BLOCK, 0}, false
    }

    bw: i64 = 0
    candidates: [16][2]i64
    cand_count := world_pick_spawn_segments(gen.cascade.geo_map, gen.sea_level, candidates[:], gen.planet)
    for ci in 0 ..< cand_count {
        if q, ok := try_spawn_in_segment(store, gen, view, candidates[ci][0], candidates[ci][1], bw, can_fit, fit_ctx); ok do return q, true
    }

    map_pts: [16][2]i64
    map_count := world_find_spawn_from_map(gen.cascade.geo_map, 0, 0, map_pts[:])
    for i in 0 ..< map_count {
        bx, bz := map_pts[i][0], map_pts[i][1]
        if q, ok := try_spawn_at_xz(store, gen, view, bx, bz, bw, can_fit, fit_ctx); ok do return q, true
        seg_x, seg_z := octa_block_to_segment(bx, bz)
        if q, ok := try_spawn_in_segment(store, gen, view, seg_x, seg_z, bw, can_fit, fit_ctx); ok do return q, true
    }

    nearest: [16][2]i64
    near_count := world_find_nearest_land_segments(gen.cascade.geo_map, 0, 0, nearest[:])
    for ci in 0 ..< near_count {
        if q, ok := try_spawn_in_segment(store, gen, view, nearest[ci][0], nearest[ci][1], bw, can_fit, fit_ctx); ok do return q, true
    }

    return Quant_Pos{16 * QUANTS_PER_BLOCK, 80 * QUANTS_PER_BLOCK, 16 * QUANTS_PER_BLOCK, 0}, false
}

world_pregen_spawn_area :: proc(store: ^ck.Chunk_Store, gen: ^WorldGenParams, spawn_q: Quant_Pos, radius_xz, radius_y: i32) {
    scx := i32((spawn_q[0] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    scy := i32((spawn_q[1] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    scz := i32((spawn_q[2] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    for cx in scx - radius_xz ..= scx + radius_xz {
        for cz in scz - radius_xz ..= scz + radius_xz {
            for cy in scy - radius_y ..= scy + radius_y {
                chunk_load_or_generate(store, ck.Chunk_Coord{cx, cy, cz, 0}, gen, WORLD_SAVE_DIR)
            }
        }
    }
}

world_ensure_column_loaded :: proc(store: ^ck.Chunk_Store, gen: ^WorldGenParams, pos_q: Quant_Pos, y_radius: i32) {
    pcx := i32((pos_q[0] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    pcy := i32((pos_q[1] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    pcz := i32((pos_q[2] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    pcw := i32((pos_q[3] >> QUANT_SHIFT) >> CHUNK_SHIFT)
    for cy in pcy - y_radius ..= pcy + y_radius {
        coord := ck.Chunk_Coord{pcx, cy, pcz, pcw}
        if ck.chunk_find(store, coord) == nil {
            chunk_load_or_generate(store, coord, gen, WORLD_SAVE_DIR)
        }
    }
}