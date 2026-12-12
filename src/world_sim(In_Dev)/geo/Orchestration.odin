package geo

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"

// Сбор и усреднение результатов многопоточного шага 512x512
geo_reduce_planet_accums :: proc(
pg: ^Planet_Grid,
accums: []State_Grid_Accum,
out_fert, out_bandit, out_mana: []f64,
) {
    pg.front_is_a = !pg.front_is_a
    tot_f, tot_b, tot_m: [MAX_STATES]f64
    tot_c: [MAX_STATES]int

    for &a in accums {
        for s in 0 ..< MAX_STATES {
            tot_f[s] += a.sum_fert[s]
            tot_b[s] += a.sum_bandit[s]
            tot_m[s] += a.sum_mana[s]
            tot_c[s] += a.count[s]
        }
    }
    for s in 0 ..< MAX_STATES {
        if tot_c[s] > 0 {
            inv := 1.0 / f64(tot_c[s])
            out_fert[s]   = tot_f[s] * inv
            out_bandit[s] = tot_b[s] * inv
            out_mana[s]   = tot_m[s] * inv
        }
    }
}

// Оркестрация шага детального региона игрока (128x128 + 2048 агентов)
geo_step_player_region :: proc(
pr: ^Player_Region,
w_rain, w_temp, macro_crime, macro_tax, macro_trust, archmages, enforcement: f32,
) {
    player_region_step_avx2(pr, w_rain, w_temp, macro_crime, macro_tax, macro_trust, archmages, enforcement)
}

// Синхронизация истощённых/разрушенных L5-объектов обратно на диск (planet_geo_state.bin)
world_desc_save_geo_state :: proc(desc: ^World_Desc, save_dir: string) -> bool {
    if desc == nil || desc.geo_data == nil do return false
    return save_geo_state_to_dir(desc.geo_data, save_dir)
}

// Агрегация населения, земли, руд/энергии/маны и береговых выходов по государствам
geo_compute_state_totals :: proc(gm: ^Geo_Map, state_alive: []bool) -> State_Geo_Totals {
    out: State_Geo_Totals
    for &p in gm.provinces {
        s := int(p.owner)
        if s >= 0 && s < MAX_STATES && state_alive[s] {
            out.population[s]      += f64(p.population)
            out.land_cap[s]        += f64(p.land_cap)
            out.owned_count[s]     += 1
            out.metal_potential[s] += f64(p.metal_index * p.area_km2) * 0.001
            out.fuel_potential[s]  += f64(p.fuel_index  * p.area_km2) * 0.001
            out.mana_potential[s]  += f64(p.mana_index  * p.area_km2) * 0.001
            if .Coastal in p.flags do out.has_coast[s] = true
        }
    }
    return out
}

// Быстрый пространственно-корзиночный экспорт политической карты (2048+ ячеек) в 24-bit BMP
geo_export_bmp :: proc(gm: ^Geo_Map, desc: ^World_Desc, state_colors: [][3]u8, filename: string) -> bool {
    W :: 1280
    H :: 640

    row_stride := (W * 3 + 3) & ~int(3)
    image_size := row_stride * H
    file_size  := 54 + image_size
    buf := make([]u8, file_size)
    defer delete(buf)

    hdr := BMP_Header{
        magic = {'B', 'M'}, file_size = u32(file_size), data_offset = 54,
        header_size = 40, width = i32(W), height = -i32(H),
        planes = 1, bpp = 24, image_size = u32(image_size),
    }
    mem.copy(raw_data(buf), &hdr, size_of(BMP_Header))

    BW :: 64
    BH :: 32
    n_cells := len(gm.provinces)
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

    for y in 0 ..< H {
        row := 54 + y * row_stride
        lat_deg := 90.0 - (f64(y) / f64(H)) * 180.0
        p_lat := f32(math.to_radians(lat_deg))
        by := clamp(y * BH / H, 0, BH - 1)

        for x in 0 ..< W {
            lon_deg := (f64(x) / f64(W)) * 360.0 - 180.0
            p_lon := f32(math.to_radians(lon_deg))
            px := row + x * 3

            elev := sample_elevation_at_lat_lon(desc, lat_deg, lon_deg)
            if elev < 0.0 {
                dr := clamp(-elev / 1800.0, 0.0, 1.0)
                b := u8(60.0 + (1.0 - dr) * 60.0)
                g := u8(30.0 + (1.0 - dr) * 50.0)
                r := u8(15.0 + (1.0 - dr) * 20.0)
                if abs(lat_deg) < 0.5 { b = 40; g = 220; r = 240 }
                buf[px + 0] = b; buf[px + 1] = g; buf[px + 2] = r
                continue
            }

            bx := clamp(x * BW / W, 0, BW - 1)
            min_d := f32(1e9)
            nearest := -1
            for dy in max(0, by - 2) ..= min(BH - 1, by + 2) {
                for dx in -2 ..= 2 {
                    wx := (bx + dx + BW) % BW
                    idx := b_head[dy * BW + wx]
                    for idx != -1 {
                        node := &gm.provinces[idx]
                        d := great_circle_distance_km(p_lat, p_lon, node.lat_rad, node.lon_rad)
                        if d < min_d { min_d = d; nearest = idx }
                        idx = b_next[idx]
                    }
                }
            }

            r, g, b: u8 = 80, 130, 70
            if nearest >= 0 {
                node := &gm.provinces[nearest]
                col := state_colors[node.owner] if int(node.owner) < len(state_colors) else [3]u8{80, 130, 70}
                if node.occupier >= 0 && int(node.occupier) < len(state_colors) && ((x + y) % 12 < 5) {
                    col = state_colors[node.occupier]
                }
                if elev > 2200.0 {
                    r, g, b = 230, 235, 240
                } else {
                    hm := 0.85 + 0.15 * clamp(elev / 2000.0, 0.0, 1.0)
                    r = u8(clamp(f32(col[0]) * hm, 0.0, 255.0))
                    g = u8(clamp(f32(col[1]) * hm, 0.0, 255.0))
                    b = u8(clamp(f32(col[2]) * hm, 0.0, 255.0))
                }
            }
            buf[px + 0] = b; buf[px + 1] = g; buf[px + 2] = r
        }
    }

    // Отмечаем на карте реальные рудники и поселения из L5 (если загружен planet_geo.bin)
    if desc != nil && desc.geo_data != nil {
        gd := desc.geo_data
        for f, fi in gd.features {
            if f.fkind != .Settlement && f.fkind != .Mine_Struct do continue
            wx := f64((i64(f.wx_q) << 4) - OCTA_HALF_EDGE + 8)
            wz := f64((i64(f.wz_q) << 4) - OCTA_HALF_EDGE + 8)
            px_oct := (wx / f64(OCTA_HALF_EDGE) + 1.0) * 512.0 - 0.5
            py_oct := (wz / f64(OCTA_HALF_EDGE) + 1.0) * 512.0 - 0.5
            lat_d, lon_d := oct_px_to_lat_lon(px_oct, py_oct)
            mx := clamp(int((lon_d + 180.0) / 360.0 * f64(W)), 0, W - 1)
            my := clamp(int((90.0 - lat_d) / 180.0 * f64(H)), 0, H - 1)
            off := 54 + my * row_stride + mx * 3
            st := gd.feat_states[fi]
            if st == 0 {
                buf[off+0] = 60; buf[off+1] = 60; buf[off+2] = 60 // разрушено/истощено
            } else if f.fkind == .Mine_Struct {
                buf[off+0] = 40; buf[off+1] = 160; buf[off+2] = 255 // рудник
            } else {
                buf[off+0] = 220; buf[off+1] = 255; buf[off+2] = 255 // поселение
            }
        }
    }

    if err := os.write_entire_file(filename, buf); err != nil {
        fmt.eprintln("[geoologial] Ошибка сохранения карты:", filename, err)
        return false
    }
    fmt.println("[geoologial] Политическая карта сохранена:", filename)
    return true
}