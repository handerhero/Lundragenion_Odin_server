package geo

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:os"
import "vendor:zlib"

// Старый декодер (для совместимости со старым segments.bin, если используется как fallback)
elev_decode_default :: proc(raw: i16) -> f32 {
    FINE_LIMIT_TICKS :: 8192
    FINE_LIMIT_M     :: f32(512.0)

    r := i32(raw)
    if r >= -FINE_LIMIT_TICKS && r <= FINE_LIMIT_TICKS {
        return f32(r) * (1.0 / 16.0)
    } else if r > FINE_LIMIT_TICKS {
        t := f32(r - FINE_LIMIT_TICKS) / f32(32767 - FINE_LIMIT_TICKS)
        return FINE_LIMIT_M + t * (MAX_MOUNTAIN_UPLIFT - FINE_LIMIT_M)
    } else {
        t := f32(-FINE_LIMIT_TICKS - r) / f32(32768 - FINE_LIMIT_TICKS)
        return -FINE_LIMIT_M - t * (MAX_OCEAN_DEPTH - FINE_LIMIT_M)
    }
}

// Точный декодер нового формата planet_geo.bin (совпадает с world/geoologial/Data.odin)
geo_elev_decode :: proc(q: i16) -> f32 {
    if q > 8192  do return 512.0  + f32(q - 8192) * 0.5
    if q < -4096 do return -256.0 + f32(q + 4096) * 0.5
    return f32(q) * 0.0625
}

// --- Распаковка нового формата planet_geo.bin (GEO1 + GEOS) ---

@(private = "file")
geo_unpack_zlib_sec :: proc(src: []u8, desc: Geo_Section_Desc, out_raw: []u8) -> bool {
    if desc.raw_size == 0 do return len(out_raw) == 0
    if int(desc.raw_size) != len(out_raw) || int(desc.comp_size) > len(src) do return false
    ulen := zlib.uLong(desc.raw_size)
    res := zlib.uncompress(raw_data(out_raw), &ulen, raw_data(src), zlib.uLong(desc.comp_size))
    return res == 0 && u32(ulen) == desc.raw_size
}

@(private = "file")
geo_load_u8_qd :: proc(src: []u8, desc: Geo_Section_Desc, plane: []u8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    if !geo_unpack_zlib_sec(src, desc, tmp) do return false
    for row in 0 ..< edge {
        off := row * edge
        prev: u8 = 0
        for col in 0 ..< edge {
            i := off + col
            prev += tmp[i]
            plane[i] = u8(min(u16(prev) * u16(q), 255))
        }
    }
    return true
}

@(private = "file")
geo_load_i8_qd :: proc(src: []u8, desc: Geo_Section_Desc, plane: []i8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    if !geo_unpack_zlib_sec(src, desc, tmp) do return false
    for row in 0 ..< edge {
        off := row * edge
        prev: u8 = 0
        for col in 0 ..< edge {
            i := off + col
            prev += tmp[i]
            val := i16(prev) * i16(q) - 128
            plane[i] = i8(clamp(val, -128, 127))
        }
    }
    return true
}

@(private = "file")
geo_load_i16_qdb :: proc(src: []u8, desc: Geo_Section_Desc, plane: []i16, edge: int, q: i16) -> bool {
    n := len(plane)
    soa := make([]u8, n * 2, context.temp_allocator)
    if !geo_unpack_zlib_sec(src, desc, soa) do return false
    lo := soa[0:n]
    hi := soa[n : n*2]
    for row in 0 ..< edge {
        off := row * edge
        prev: u16 = 0
        for col in 0 ..< edge {
            i := off + col
            prev += u16(lo[i]) | (u16(hi[i]) << 8)
            plane[i] = i16(prev) * q
        }
    }
    return true
}

@(private = "file")
geo_load_bs_raw :: proc(src: []u8, desc: Geo_Section_Desc, out_bytes: []u8, elem_size: int) -> bool {
    if desc.raw_size == 0 do return len(out_bytes) == 0
    soa := make([]u8, len(out_bytes), context.temp_allocator)
    if !geo_unpack_zlib_sec(src, desc, soa) do return false
    count := len(out_bytes) / elem_size
    for b in 0 ..< elem_size {
        plane := soa[b*count : (b+1)*count]
        for i in 0 ..< count {
            out_bytes[i*elem_size + b] = plane[i]
        }
    }
    return true
}

world_geo_data_destroy :: proc(gd: ^World_Geo_Data) {
    if gd == nil do return
    delete(gd.elev)
    delete(gd.tectonic)
    delete(gd.roughness)
    delete(gd.magmatism)
    delete(gd.sediment)
    delete(gd.metamorph)
    delete(gd.crust_age)
    delete(gd.ocean_fetch)
    delete(gd.soil_fertility)
    for k in 0 ..< NUM_WORLD_PROVINCES {
        delete(gd.provinces[k])
    }
    delete(gd.temp_delta)
    delete(gd.humidity)
    delete(gd.karst)
    delete(gd.features)
    delete(gd.feat_attrs)
    delete(gd.feat_states)
    delete(gd.bucket_start)
    delete(gd.bucket_count)
    delete(gd.bucket_items)
    gd^ = {}
}

load_geo_state_from_dir :: proc(gd: ^World_Geo_Data, save_dir: string) -> bool {
    if gd == nil do return false
    path := fmt.tprintf("%s/planet_geo_state.bin", save_dir)
    if !os.exists(path) do return false

    data, err := os.read_entire_file(path, context.allocator)
    if err != nil do return false
    defer delete(data)

    if len(data) < size_of(Geo_State_Header) do return false
    hdr := (^Geo_State_Header)(raw_data(data))^
    if hdr.magic != GEO_STATE_MAGIC || hdr.version != GEO_STATE_VERSION ||
    hdr.seed != gd.seed || int(hdr.feature_count) != len(gd.feat_states) ||
    int(hdr.uncompressed_size) != len(gd.feat_states) ||
    len(data) < size_of(Geo_State_Header) + int(hdr.compressed_size) {
        return false
    }

    ulen := zlib.uLong(hdr.uncompressed_size)
    res := zlib.uncompress(raw_data(gd.feat_states[:]), &ulen, raw_data(data[size_of(Geo_State_Header):]), zlib.uLong(hdr.compressed_size))
    return res == 0 && u32(ulen) == hdr.uncompressed_size
}

save_geo_state_to_dir :: proc(gd: ^World_Geo_Data, save_dir: string) -> bool {
    if gd == nil || len(gd.feat_states) == 0 do return true

    raw_len := len(gd.feat_states)
    bound   := zlib.compressBound(zlib.uLong(raw_len))
    comp    := make([]u8, bound)
    defer delete(comp)

    clen := bound
    if zlib.compress(raw_data(comp), &clen, raw_data(gd.feat_states[:]), zlib.uLong(raw_len)) != 0 {
        return false
    }

    hdr := Geo_State_Header{
        magic             = GEO_STATE_MAGIC,
        version           = GEO_STATE_VERSION,
        seed              = gd.seed,
        feature_count     = u32(raw_len),
        uncompressed_size = u32(raw_len),
        compressed_size   = u32(clen),
    }

    file_bytes := make([]u8, size_of(Geo_State_Header) + int(clen))
    defer delete(file_bytes)
    (^Geo_State_Header)(raw_data(file_bytes))^ = hdr
    copy(file_bytes[size_of(Geo_State_Header):], comp[:int(clen)])
    return os.write_entire_file(fmt.tprintf("%s/planet_geo_state.bin", save_dir), file_bytes) == nil
}

load_world_geo_from_dir :: proc(save_dir: string) -> (gd: World_Geo_Data, planet: Planet_Data, seed: i32, ok: bool) {
    path := fmt.tprintf("%s/planet_geo.bin", save_dir)
    if !os.exists(path) do return {}, DEFAULT_PLANET, 0, false

    file_data, rerr := os.read_entire_file(path, context.allocator)
    if rerr != nil do return {}, DEFAULT_PLANET, 0, false
    defer delete(file_data)

    if len(file_data) < size_of(Geo_File_Header) do return {}, DEFAULT_PLANET, 0, false
    hdr := (^Geo_File_Header)(raw_data(file_data))^
    if hdr.magic != GEO_FILE_MAGIC || hdr.version != GEO_FILE_VERSION || hdr.section_count > GEO_MAX_SECTIONS {
        return {}, DEFAULT_PLANET, 0, false
    }

    gd.seed           = hdr.seed
    gd.elev           = make([]i16, GEO_L1_COUNT)
    gd.tectonic       = make([]u8,  GEO_L1_COUNT)
    gd.roughness      = make([]u8,  GEO_L2_COUNT)
    gd.magmatism      = make([]u8,  GEO_L2_COUNT)
    gd.sediment       = make([]u8,  GEO_L2_COUNT)
    gd.metamorph      = make([]u8,  GEO_L2_COUNT)
    gd.crust_age      = make([]u8,  GEO_L2_COUNT)
    gd.ocean_fetch    = make([]u8,  GEO_L3_COUNT)
    gd.soil_fertility = make([]u8,  GEO_L3_COUNT)
    for k in 0 ..< NUM_WORLD_PROVINCES {
        gd.provinces[k] = make([]u8, GEO_L3_COUNT)
    }
    gd.temp_delta   = make([]i8, GEO_L4_COUNT)
    gd.humidity     = make([]u8, GEO_L4_COUNT)
    gd.karst        = make([]u8, GEO_L4_COUNT)
    gd.bucket_start = make([]i32, GEO_L3_COUNT)
    gd.bucket_count = make([]u16, GEO_L3_COUNT)

    resize(&gd.features,     int(hdr.feature_count))
    resize(&gd.feat_attrs,   int(hdr.feature_count))
    resize(&gd.feat_states,  int(hdr.feature_count))
    resize(&gd.bucket_items, int(hdr.item_count))

    cursor := size_of(Geo_File_Header)
    sec_idx := 0
    next_sec :: #force_inline proc(data: []u8, hdr: ^Geo_File_Header, cur, sidx: ^int) -> ([]u8, Geo_Section_Desc, bool) {
        if sidx^ >= int(hdr.section_count) do return nil, {}, false
        d := hdr.sections[sidx^]
        sidx^ += 1
        end := cur^ + int(d.comp_size)
        if end > len(data) do return nil, {}, false
        sl := data[cur^:end]
        cur^ = end
        return sl, d, true
    }

    s: []u8; d: Geo_Section_Desc; s_ok: bool
    fail :: proc(gd: ^World_Geo_Data) -> (World_Geo_Data, Planet_Data, i32, bool) {
        world_geo_data_destroy(gd)
        return {}, DEFAULT_PLANET, 0, false
    }

    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_i16_qdb(s, d, gd.elev,     GEO_L1_EDGE, Q_ELEV) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd  (s, d, gd.tectonic, GEO_L1_EDGE, Q_TECT) do return fail(&gd)

    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.roughness, GEO_L2_EDGE, Q_L2) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.magmatism, GEO_L2_EDGE, Q_L2) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.sediment,  GEO_L2_EDGE, Q_L2) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.metamorph, GEO_L2_EDGE, Q_L2) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.crust_age, GEO_L2_EDGE, Q_L2) do return fail(&gd)

    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.ocean_fetch,    GEO_L3_EDGE, Q_L3) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.soil_fertility, GEO_L3_EDGE, Q_L3) do return fail(&gd)
    for k in 0 ..< NUM_WORLD_PROVINCES {
        if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.provinces[k], GEO_L3_EDGE, Q_PROVINCE) do return fail(&gd)
    }

    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_i8_qd(s, d, gd.temp_delta, GEO_L4_EDGE, Q_L4) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.humidity,   GEO_L4_EDGE, Q_L4) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_u8_qd(s, d, gd.karst,      GEO_L4_EDGE, Q_L4) do return fail(&gd)

    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_bs_raw    (s, d, mem.slice_to_bytes(gd.features[:]), size_of(World_Feature)) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_unpack_zlib_sec(s, d, mem.slice_to_bytes(gd.feat_attrs[:])) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_unpack_zlib_sec(s, d, gd.feat_states[:]) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_bs_raw    (s, d, mem.slice_to_bytes(gd.bucket_start), size_of(i32)) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_bs_raw    (s, d, mem.slice_to_bytes(gd.bucket_count), size_of(u16)) do return fail(&gd)
    if s, d, s_ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !s_ok || !geo_load_bs_raw    (s, d, mem.slice_to_bytes(gd.bucket_items[:]), size_of(i32)) do return fail(&gd)

    load_geo_state_from_dir(&gd, save_dir)

    planet = DEFAULT_PLANET
    planet.water_world     = hdr.water_world
    planet.avg_temperature = f32(hdr.avg_temp_x100) / 100.0
    return gd, planet, hdr.seed, true
}

// --- Старый загрузчик segments.bin (fallback) и рек ---

load_segments_from_dir :: proc(save_dir: string) -> (seg_map: Segment_Map, planet: Planet_Data, seed: i32, ok: bool) {
    path := fmt.tprintf("%s/segments.bin", save_dir)
    if !os.exists(path) do return {}, DEFAULT_PLANET, 0, false

    file_data, rerr := os.read_entire_file(path, context.allocator)
    if rerr != nil do return {}, DEFAULT_PLANET, 0, false
    defer delete(file_data)

    if len(file_data) < size_of(Segment_File_Header) do return {}, DEFAULT_PLANET, 0, false
    hdr := (^Segment_File_Header)(raw_data(file_data))^

    count   := SEGMENT_COUNT
    raw_len := count * size_of(Segment_Data)

    if hdr.magic != SEGMENTS_FILE_MAGIC ||
    hdr.version != SEGMENTS_FILE_VERSION ||
    hdr.segments_per_edge != SEGMENTS_PER_EDGE ||
    hdr.struct_size != size_of(Segment_Data) ||
    hdr.uncompressed_size != u32(raw_len) {
        return {}, DEFAULT_PLANET, 0, false
    }

    comp_start := size_of(Segment_File_Header)
    comp_end   := comp_start + int(hdr.compressed_size)
    if comp_end > len(file_data) do return {}, DEFAULT_PLANET, 0, false

    soa := make([]u8, raw_len)
    defer delete(soa)

    uncomp_len := zlib.uLong(raw_len)
    z_res := zlib.uncompress(raw_data(soa), &uncomp_len, raw_data(file_data[comp_start:comp_end]), zlib.uLong(hdr.compressed_size))
    if z_res != 0 || int(uncomp_len) != raw_len {
        fmt.eprintln("[geoologial] ошибка распаковки segments.bin:", z_res)
        return {}, DEFAULT_PLANET, 0, false
    }

    seg_map.data = make([]Segment_Data, count)

    elev_lo := soa[0 * count : 1 * count]
    elev_hi := soa[1 * count : 2 * count]
    c_rough := soa[2 * count : 3 * count]
    c_tect  := soa[3 * count : 4 * count]
    c_temp  := soa[4 * count : 5 * count]
    c_humid := soa[5 * count : 6 * count]
    c_fetch := soa[6 * count : 7 * count]
    c_karst := soa[7 * count : 8 * count]

    for row in 0 ..< SEGMENTS_PER_EDGE {
        row_off := row * SEGMENTS_PER_EDGE
        prev_e: u16 = 0
        prev_r, prev_t, prev_td, prev_h, prev_f, prev_k: u8
        for col in 0 ..< SEGMENTS_PER_EDGE {
            i := row_off + col
            prev_e  += u16(elev_lo[i]) | (u16(elev_hi[i]) << 8)
            prev_r  += c_rough[i]
            prev_t  += c_tect[i]
            prev_td += c_temp[i]
            prev_h  += c_humid[i]
            prev_f  += c_fetch[i]
            prev_k  += c_karst[i]

            seg_map.data[i] = Segment_Data{
                elevation         = i16(prev_e),
                roughness         = prev_r,
                tectonic_stress   = prev_t,
                temperature_delta = i8(prev_td),
                humidity          = prev_h,
                ocean_fetch       = prev_f,
                karst_activity    = prev_k,
            }
        }
    }

    planet = DEFAULT_PLANET
    planet.water_world     = hdr.water_world
    planet.avg_temperature = f32(hdr.avg_temp_x100) / 100.0
    return seg_map, planet, hdr.seed, true
}

load_rivers_from_dir :: proc(save_dir: string) -> (net: River_Network, ok: bool) {
    path := fmt.tprintf("%s/rivers.bin", save_dir)
    if !os.exists(path) do return {}, false

    data, err := os.read_entire_file(path, context.allocator)
    if err != nil do return {}, false
    defer delete(data)

    if len(data) < size_of(River_File_Header) do return {}, false
    hdr := (^River_File_Header)(raw_data(data))^

    if hdr.magic != RIVER_FILE_MAGIC || hdr.version != RIVER_FILE_VERSION || hdr.world_edge != WORLD_EDGE {
        return {}, false
    }

    seg_bytes   := int(hdr.seg_count) * size_of(River_Segment)
    start_bytes := RIVER_BUCKET_COUNT * size_of(i32)
    count_bytes := RIVER_BUCKET_COUNT * size_of(u16)
    item_bytes  := int(hdr.item_count) * size_of(i32)
    expected    := seg_bytes + start_bytes + count_bytes + item_bytes

    if int(hdr.uncompressed_size) != expected do return {}, false
    comp_start := size_of(River_File_Header)
    comp_end   := comp_start + int(hdr.compressed_size)
    if comp_end > len(data) do return {}, false

    raw := make([]u8, expected)
    defer delete(raw)

    uncomp_len := zlib.uLong(expected)
    if z_res := zlib.uncompress(raw_data(raw), &uncomp_len, raw_data(data[comp_start:comp_end]), zlib.uLong(hdr.compressed_size)); z_res != 0 || int(uncomp_len) != expected {
        return {}, false
    }

    net = River_Network{
        world_edge    = hdr.world_edge,
        half_edge     = hdr.world_edge / 2,
        cell_blocks   = f64(hdr.world_edge) / f64(HYDRO_EDGE),
        bucket_blocks = hdr.world_edge / RIVER_BUCKET_EDGE,
        bucket_start  = make([]i32, RIVER_BUCKET_COUNT),
        bucket_count  = make([]u16, RIVER_BUCKET_COUNT),
    }
    resize(&net.segments, int(hdr.seg_count))
    resize(&net.bucket_items, int(hdr.item_count))

    off := 0
    if seg_bytes > 0 {
        mem.copy(raw_data(net.segments[:]), &raw[off], seg_bytes)
        off += seg_bytes
    }
    mem.copy(raw_data(net.bucket_start), &raw[off], start_bytes)
    off += start_bytes
    mem.copy(raw_data(net.bucket_count), &raw[off], count_bytes)
    off += count_bytes
    if item_bytes > 0 {
        mem.copy(raw_data(net.bucket_items[:]), &raw[off], item_bytes)
    }
    return net, true
}

world_desc_load_from_dir :: proc(save_dir: string) -> (desc: World_Desc, seg_ok, riv_ok: bool) {
    desc.planet      = DEFAULT_PLANET
    desc.elev_decode = elev_decode_default
    desc.owns_memory = true

    // 1. Приоритет — новый формат planet_geo.bin (GEO1 + GEOS)
    gd, g_planet, _, g_ok := load_world_geo_from_dir(save_dir)
    if g_ok {
        desc.geo_data    = new(World_Geo_Data)
        desc.geo_data^   = gd
        desc.planet      = g_planet
        desc.elev_decode = geo_elev_decode
        seg_ok           = true
        fmt.println("[geoologial] загружен новый иерархический формат planet_geo.bin (", len(gd.features), "L5 объектов)")
    } else {
    // 2. Fallback на старый segments.bin
        seg_map, planet, _, s_ok := load_segments_from_dir(save_dir)
        if s_ok {
            desc.segments  = new(Segment_Map)
            desc.segments^ = seg_map
            desc.planet    = planet
            seg_ok         = true
        }
    }

    riv_net, r_ok := load_rivers_from_dir(save_dir)
    if r_ok {
        desc.rivers  = new(River_Network)
        desc.rivers^ = riv_net
        riv_ok = true
    }
    return
}

world_desc_destroy :: proc(desc: ^World_Desc) {
    if desc == nil || !desc.owns_memory do return
    if desc.geo_data != nil {
        world_geo_data_destroy(desc.geo_data)
        free(desc.geo_data)
        desc.geo_data = nil
    }
    if desc.segments != nil {
        delete(desc.segments.data)
        free(desc.segments)
        desc.segments = nil
    }
    if desc.rivers != nil {
        delete(desc.rivers.segments)
        delete(desc.rivers.bucket_start)
        delete(desc.rivers.bucket_count)
        delete(desc.rivers.bucket_items)
        free(desc.rivers)
        desc.rivers = nil
    }
}

// --- Инициализация уровня 1: Planet_Grid (512x512 AVX2) ---

planet_grid_init :: proc(pg: ^Planet_Grid, desc: ^World_Desc) {
    has_geo := desc != nil && desc.geo_data != nil && len(desc.geo_data.elev) == GEO_L1_COUNT
    has_seg := !has_geo && desc != nil && desc.segments != nil && len(desc.segments.data) == SEGMENT_COUNT
    dec := elev_decode_default
    if desc != nil && desc.elev_decode != nil do dec = desc.elev_decode

    avg_t := f64(DEFAULT_PLANET.avg_temperature)
    if desc != nil do avg_t = f64(desc.planet.avg_temperature)
    temp_shift := avg_t - 13.0

    for gy in 0 ..< PG_EDGE {
        py_1024 := (f64(gy) + 0.5) * (1024.0 / f64(PG_EDGE))
        sz_base := clamp(gy * (SEGMENTS_PER_EDGE / PG_EDGE), 0, SEGMENTS_PER_EDGE - 1)
        row := gy * PG_EDGE

        for gx in 0 ..< PG_EDGE {
            idx := row + gx
            px_1024 := (f64(gx) + 0.5) * (1024.0 / f64(PG_EDGE))
            lat, lon := oct_px_to_lat_lon(px_1024, py_1024)
            pg.lat_deg[idx] = f32(lat)

            if has_geo {
                gd := desc.geo_data
                // L1 (2048x2048): усредняем 2x2 центр внутри 4x4 блока
                l1_r0 := gy * 4 + 1; l1_c0 := gx * 4 + 1
                sum_el, sum_tc: f32
                for dy in 0 ..< 2 {
                    r1 := (l1_r0 + dy) * GEO_L1_EDGE
                    for dx in 0 ..< 2 {
                        c1 := l1_c0 + dx
                        sum_el += geo_elev_decode(gd.elev[r1 + c1])
                        sum_tc += f32(gd.tectonic[r1 + c1]) / 255.0
                    }
                }
                el := sum_el * 0.25
                pg.elev_m[idx]    = el
                pg.tectonic[idx]  = sum_tc * 0.25
                pg.land_mask[idx] = 1.0 if el >= 0.0 else 0.0

                // L2 (1024x1024): усредняем 2x2
                l2_r0 := gy * 2; l2_c0 := gx * 2
                sr, smg, ssed, smt, sag: f32
                for dy in 0 ..< 2 {
                    r2 := (l2_r0 + dy) * GEO_L2_EDGE
                    for dx in 0 ..< 2 {
                        c2 := l2_c0 + dx
                        sr   += f32(gd.roughness[r2 + c2]) / 255.0
                        smg  += f32(gd.magmatism[r2 + c2]) / 255.0
                        ssed += f32(gd.sediment[r2 + c2])  / 255.0
                        smt  += f32(gd.metamorph[r2 + c2]) / 255.0
                        sag  += f32(gd.crust_age[r2 + c2]) / 255.0
                    }
                }
                pg.roughness[idx] = sr   * 0.25
                pg.magmatism[idx] = smg  * 0.25
                pg.sediment[idx]  = ssed * 0.25
                pg.metamorph[idx] = smt  * 0.25
                pg.crust_age[idx] = sag  * 0.25

                // L3 (512x512): 1-в-1 совпадение с PG_EDGE!
                pg.base_soil_fert[idx] = f32(gd.soil_fertility[idx]) / 255.0
                pg.base_mana_ley[idx]  = f32(gd.provinces[int(World_Layer_Kind.Mana_Ley)][idx]) / 255.0
                iron := f32(gd.provinces[int(World_Layer_Kind.Iron_Province)][idx]) / 255.0
                cop  := f32(gd.provinces[int(World_Layer_Kind.Copper_Belt)][idx])   / 255.0
                gold := f32(gd.provinces[int(World_Layer_Kind.Gold_Belt)][idx])     / 255.0
                pg.metal_rich[idx] = clamp(iron * 0.45 + cop * 0.30 + gold * 0.35, 0.0, 1.2)

                // L4 (256x256)
                i4 := (gy / 2) * GEO_L4_EDGE + (gx / 2)
                pg.base_humid[idx] = f32(gd.humidity[i4])   / 255.0
                pg.karst[idx]      = f32(gd.karst[i4])      / 255.0
                td                 := f32(gd.temp_delta[i4]) * 0.25

                bt := f32((28.0 + temp_shift) - (CLIMATE_POLE_EQUATOR_SPREAD / 90.0) * abs(lat))
                bt -= f32(CLIMATE_LAPSE_RATE) * max(f32(0.0), el)
                pg.base_temp[idx] = bt + td
            } else if has_seg {
                sum_el, sum_r, sum_tc, sum_h, sum_k, sum_td: f32
                sx_base := clamp(gx * (SEGMENTS_PER_EDGE / PG_EDGE), 0, SEGMENTS_PER_EDGE - 1)
                cnt := 0
                for dz := 0; dz < 8; dz += 2 {
                    sz := clamp(sz_base + dz, 0, SEGMENTS_PER_EDGE - 1)
                    srow := sz * SEGMENTS_PER_EDGE
                    for dx := 0; dx < 8; dx += 2 {
                        sx := clamp(sx_base + dx, 0, SEGMENTS_PER_EDGE - 1)
                        sd := desc.segments.data[srow + sx]
                        sum_el += dec(sd.elevation)
                        sum_r  += f32(sd.roughness) / 255.0
                        sum_tc += f32(sd.tectonic_stress) / 255.0
                        sum_h  += f32(sd.humidity) / 255.0
                        sum_k  += f32(sd.karst_activity) / 255.0
                        sum_td += f32(sd.temperature_delta) * 0.25
                        cnt += 1
                    }
                }
                inv := 1.0 / f32(cnt)
                el := sum_el * inv
                pg.elev_m[idx]         = el
                pg.roughness[idx]      = sum_r * inv
                pg.tectonic[idx]       = sum_tc * inv
                pg.base_humid[idx]     = sum_h * inv
                pg.karst[idx]          = sum_k * inv
                pg.land_mask[idx]      = 1.0 if el >= 0.0 else 0.0
                pg.magmatism[idx]      = pg.tectonic[idx] * 0.5
                pg.sediment[idx]       = clamp(1.0 - pg.roughness[idx], 0.0, 1.0) * 0.5
                pg.base_soil_fert[idx] = clamp(0.4 + 0.5 * pg.base_humid[idx], 0.1, 1.0)
                pg.base_mana_ley[idx]  = pg.tectonic[idx]
                pg.metal_rich[idx]     = pg.tectonic[idx]

                bt := f32((28.0 + temp_shift) - (CLIMATE_POLE_EQUATOR_SPREAD / 90.0) * abs(lat))
                bt -= f32(CLIMATE_LAPSE_RATE) * max(f32(0.0), el)
                pg.base_temp[idx] = bt + sum_td * inv
            } else {
                ts := sample_terrain_at_lat_lon(nil, lat, lon)
                pg.elev_m[idx]         = ts.elev_m
                pg.roughness[idx]      = ts.roughness
                pg.tectonic[idx]       = ts.tectonic
                pg.base_humid[idx]     = ts.humidity
                pg.karst[idx]          = ts.karst
                pg.land_mask[idx]      = 1.0 if ts.elev_m >= 0.0 else 0.0
                pg.magmatism[idx]      = ts.magmatism
                pg.sediment[idx]       = ts.sediment
                pg.base_soil_fert[idx] = ts.soil_fertility
                pg.base_mana_ley[idx]  = ts.mana_ley
                pg.metal_rich[idx]     = ts.tectonic
                pg.base_temp[idx]      = f32((28.0 + temp_shift) - (CLIMATE_POLE_EQUATOR_SPREAD / 90.0) * abs(lat))
            }

            pg.state_id[idx] = NEUTRAL_STATE_ID
            pg.temp_a[idx]   = pg.base_temp[idx]
            pg.rain_a[idx]   = clamp(0.65 + 0.60 * pg.base_humid[idx], 0.50, 1.35)
            pg.fert_a[idx]   = clamp(0.55 + 0.70 * pg.base_soil_fert[idx], 0.45, 1.35)
            pg.bandit_a[idx] = 0.03 + 0.06 * pg.karst[idx] + 0.03 * pg.roughness[idx]
            pg.mana_a[idx]   = clamp(0.10 + 0.85 * pg.base_mana_ley[idx] + 0.25 * pg.magmatism[idx], 0.05, 1.50)
        }
    }

    if desc != nil && desc.rivers != nil && len(desc.rivers.segments) > 0 {
        net := desc.rivers
        he := f64(net.half_edge)
        inv_edge := f64(PG_EDGE) / f64(net.world_edge)
        for rs in net.segments {
            mx := 0.5 * (rs.x0 + rs.x1)
            mz := 0.5 * (rs.z0 + rs.z1)
            gx := clamp(int((mx + he) * inv_edge), 0, PG_EDGE - 1)
            gy := clamp(int((mz + he) * inv_edge), 0, PG_EDGE - 1)
            w  := clamp(0.5 * (rs.w0 + rs.w1) * 0.012, 0.02, 0.30)
            idx := gy * PG_EDGE + gx
            pg.river_irrig[idx] = min(f32(0.35), pg.river_irrig[idx] + w)
        }
    }

    pg.temp_b   = pg.temp_a
    pg.rain_b   = pg.rain_a
    pg.fert_b   = pg.fert_a
    pg.bandit_b = pg.bandit_a
    pg.mana_b   = pg.mana_a
    pg.front_is_a = true
}

// --- Инициализация уровня 2: Player_Region (128x128 + реальные L5 объекты!) ---

player_region_init :: proc(pr: ^Player_Region, desc: ^World_Desc, meta: ^State_Meta, seed: u64) {
    pr.active     = true
    pr.name       = meta.name
    pr.host_state = meta.id
    pr.center_px  = meta.px
    pr.center_py  = meta.py
    pr.seg_x0     = clamp(meta.px * 4 - PR_EDGE / 2, 0, SEGMENTS_PER_EDGE - PR_EDGE)
    pr.seg_z0     = clamp(meta.py * 4 - PR_EDGE / 2, 0, SEGMENTS_PER_EDGE - PR_EDGE)

    pr.rng = runtime.default_random_generator(&pr.rng_state)
    rand.reset(seed, pr.rng)

    has_geo := desc != nil && desc.geo_data != nil && len(desc.geo_data.elev) == GEO_L1_COUNT
    has_seg := !has_geo && desc != nil && desc.segments != nil && len(desc.segments.data) == SEGMENT_COUNT
    dec := elev_decode_default
    if desc != nil && desc.elev_decode != nil do dec = desc.elev_decode

    for y in 0 ..< PR_EDGE {
        sz := pr.seg_z0 + y
        srow := sz * SEGMENTS_PER_EDGE
        for x in 0 ..< PR_EDGE {
            sx := pr.seg_x0 + x
            idx := y * PR_EDGE + x

            if has_geo {
                gd := desc.geo_data
                i1 := clamp(sz / 2, 0, GEO_L1_EDGE - 1) * GEO_L1_EDGE + clamp(sx / 2, 0, GEO_L1_EDGE - 1)
                i2 := clamp(sz / 4, 0, GEO_L2_EDGE - 1) * GEO_L2_EDGE + clamp(sx / 4, 0, GEO_L2_EDGE - 1)
                i3 := clamp(sz / 8, 0, GEO_L3_EDGE - 1) * GEO_L3_EDGE + clamp(sx / 8, 0, GEO_L3_EDGE - 1)
                i4 := clamp(sz / 16, 0, GEO_L4_EDGE - 1) * GEO_L4_EDGE + clamp(sx / 16, 0, GEO_L4_EDGE - 1)

                el := geo_elev_decode(gd.elev[i1])
                r  := f32(gd.roughness[i2]) / 255.0
                tc := f32(gd.tectonic[i1])  / 255.0
                mg := f32(gd.magmatism[i2]) / 255.0
                sd := f32(gd.sediment[i2])  / 255.0
                sf := f32(gd.soil_fertility[i3]) / 255.0
                k  := f32(gd.karst[i4])     / 255.0

                ir := f32(gd.provinces[int(World_Layer_Kind.Iron_Province)][i3]) / 255.0
                gl := f32(gd.provinces[int(World_Layer_Kind.Gold_Belt)][i3])     / 255.0
                cl := f32(gd.provinces[int(World_Layer_Kind.Coal_Basin)][i3])    / 255.0
                ml := f32(gd.provinces[int(World_Layer_Kind.Mana_Ley)][i3])      / 255.0

                pr.elev_m[idx]    = el
                pr.roughness[idx] = r
                pr.tectonic[idx]  = tc
                pr.karst[idx]     = k
                pr.magma[idx]     = mg
                pr.sediment[idx]  = sd
                pr.iron_rich[idx] = ir
                pr.gold_rich[idx] = gl
                pr.coal_rich[idx] = cl
                pr.mana_ley[idx]  = ml

                pr.fert[idx]      = clamp(0.55 + 0.72 * sf - 0.12 * r, 0.45, 1.35)
                pr.bandit[idx]    = 0.03 + 0.08 * k
                pr.mana[idx]      = clamp(0.10 + 0.85 * ml + 0.25 * mg, 0.05, 1.50)
                pr.speed_fac[idx] = clamp(1.15 - 0.55 * r, 0.45, 1.25)
            } else if has_seg {
                sd := desc.segments.data[srow + sx]
                el := dec(sd.elevation)
                r  := f32(sd.roughness) / 255.0
                tc := f32(sd.tectonic_stress) / 255.0
                h  := f32(sd.humidity) / 255.0
                k  := f32(sd.karst_activity) / 255.0

                pr.elev_m[idx]    = el
                pr.roughness[idx] = r
                pr.tectonic[idx]  = tc
                pr.karst[idx]     = k
                pr.magma[idx]     = tc * 0.5
                pr.iron_rich[idx] = tc
                pr.mana_ley[idx]  = tc
                pr.fert[idx]      = clamp(0.72 + 0.42 * h - 0.15 * r, 0.45, 1.30)
                pr.bandit[idx]    = 0.03 + 0.08 * k
                pr.mana[idx]      = 0.20 + 0.70 * tc
                pr.speed_fac[idx] = clamp(1.15 - 0.55 * r, 0.45, 1.25)
            } else {
                n1 := math.sin(f64(x) * 0.12 + f64(meta.id)) * math.cos(f64(y) * 0.11)
                n2 := math.sin(f64(x - y) * 0.07)
                r  := clamp(f32(0.18 + 0.28 * abs(n1)), 0.05, 0.85)
                tc := clamp(f32(0.15 + 0.45 * max(0.0, n2)), 0.05, 0.90)
                k  := clamp(f32(0.10 + 0.35 * max(0.0, -n1)), 0.02, 0.80)

                pr.elev_m[idx]    = f32(80.0 + 320.0 * n1 + 140.0 * n2)
                pr.roughness[idx] = r
                pr.tectonic[idx]  = tc
                pr.karst[idx]     = k
                pr.iron_rich[idx] = tc
                pr.mana_ley[idx]  = tc
                pr.fert[idx]      = clamp(f32(0.85 + 0.22 * math.cos(f64(x + y) * 0.05)), 0.55, 1.25)
                pr.bandit[idx]    = 0.03 + 0.07 * k
                pr.mana[idx]      = 0.20 + 0.60 * tc
                pr.speed_fac[idx] = clamp(1.15 - 0.55 * r, 0.45, 1.25)
            }
            pr.prosp[idx] = 0.70
        }
    }

    // Вливаем конкретные L5 месторождения/аномалии в сетку региона и собираем реальные L5 рудники/поселения
    Real_L5_Point :: struct { fid: i32, gx, gy: int, kind: World_Feature_Kind, sub: u16, intens: f32 }
    real_mines:  [dynamic]Real_L5_Point
    real_settls: [dynamic]Real_L5_Point
    defer { delete(real_mines); delete(real_settls) }

    if has_geo {
        gd := desc.geo_data
        b_x0 := clamp(pr.seg_x0 / 8, 0, GEO_L3_EDGE - 1)
        b_x1 := clamp((pr.seg_x0 + PR_EDGE - 1) / 8, 0, GEO_L3_EDGE - 1)
        b_z0 := clamp(pr.seg_z0 / 8, 0, GEO_L3_EDGE - 1)
        b_z1 := clamp((pr.seg_z0 + PR_EDGE - 1) / 8, 0, GEO_L3_EDGE - 1)

        for bz in b_z0 ..= b_z1 {
            for bx in b_x0 ..= b_x1 {
                bi := bz * GEO_L3_EDGE + bx
                start := int(gd.bucket_start[bi])
                cnt   := int(gd.bucket_count[bi])
                for k in 0 ..< cnt {
                    fid := gd.bucket_items[start + k]
                    st  := gd.feat_states[fid]
                    if st == 0 do continue // истощено/разрушено

                    f := gd.features[fid]
                    wx := (i64(f.wx_q) << 4) - OCTA_HALF_EDGE + 8
                    wz := (i64(f.wz_q) << 4) - OCTA_HALF_EDGE + 8
                    gx := int((wx + OCTA_HALF_EDGE) / WORLD_SEGMENT_EDGE) - pr.seg_x0
                    gy := int((wz + OCTA_HALF_EDGE) / WORLD_SEGMENT_EDGE) - pr.seg_z0
                    if gx < 2 || gx >= PR_EDGE - 2 || gy < 2 || gy >= PR_EDGE - 2 do continue

                    intens := (f32(gd.feat_attrs[fid].intensity) / 31.0) * (f32(st) / 255.0)
                    cidx := gy * PR_EDGE + gx
                    switch f.fkind {
                    case .Ore_Deposit:
                        lk := World_Layer_Kind(f.sub_id)
                        if lk == .Iron_Province || lk == .Copper_Belt do pr.iron_rich[cidx] = min(1.5, pr.iron_rich[cidx] + intens * 0.6)
                        if lk == .Gold_Belt                           do pr.gold_rich[cidx] = min(1.5, pr.gold_rich[cidx] + intens * 0.6)
                        if lk == .Coal_Basin                          do pr.coal_rich[cidx] = min(1.5, pr.coal_rich[cidx] + intens * 0.6)
                    case .Phenomenon:
                        pr.mana[cidx] = min(1.5, pr.mana[cidx] + intens * 0.5)
                    case .Mine_Struct:
                        append(&real_mines, Real_L5_Point{fid, gx, gy, .Mine_Struct, f.sub_id, intens})
                    case .Settlement:
                        append(&real_settls, Real_L5_Point{fid, gx, gy, .Settlement, f.sub_id, intens})
                    }
                }
            }
        }
    }

    if desc != nil && desc.rivers != nil && len(desc.rivers.segments) > 0 {
        net := desc.rivers
        he := f64(net.half_edge)
        for rs in net.segments {
            mx := 0.5 * (rs.x0 + rs.x1)
            mz := 0.5 * (rs.z0 + rs.z1)
            gx := int(math.floor((mx + he) / f64(WORLD_SEGMENT_EDGE))) - pr.seg_x0
            gy := int(math.floor((mz + he) / f64(WORLD_SEGMENT_EDGE))) - pr.seg_z0
            if gx >= 0 && gx < PR_EDGE && gy >= 0 && gy < PR_EDGE {
                idx := gy * PR_EDGE + gx
                w := 0.5 * (rs.w0 + rs.w1)
                if w > pr.river_w[idx] do pr.river_w[idx] = w
                pr.fert[idx]      = min(f32(1.35), pr.fert[idx] + 0.18)
                pr.speed_fac[idx] = min(f32(1.25), pr.speed_fac[idx] + 0.15)
            }
        }
    } else {
        for i in 0 ..< PR_EDGE {
            ry := clamp(PR_EDGE / 2 + int(12.0 * math.sin(f64(i) * 0.08)), 0, PR_EDGE - 1)
            idx := ry * PR_EDGE + i
            pr.river_w[idx]   = 18.0
            pr.fert[idx]      = min(f32(1.30), pr.fert[idx] + 0.18)
            pr.speed_fac[idx] = min(f32(1.25), pr.speed_fac[idx] + 0.15)
        }
    }

    pr.settlements[0] = Local_Settlement{
        kind = .Capital, gx = PR_EDGE / 2, gy = PR_EDGE / 2,
        pop = f32(meta.pop_k * 0.30), food_stock = 220.0, metal_stock = 40.0,
        prosperity = 0.88, garrison = f32(meta.pop_k * 0.06), feature_id = -1,
    }

    pick_best_cell :: proc(pr: ^Player_Region, kind: Settl_Kind, used: ^[PR_COUNT]bool, min_dist: int) -> (bx, by: int) {
        best_score := f32(-1e9)
        bx, by = PR_EDGE / 2, PR_EDGE / 2
        for y in 4 ..< PR_EDGE - 4 {
            for x in 4 ..< PR_EDGE - 4 {
                idx := y * PR_EDGE + x
                if used[idx] do continue
                too_close := false
                for sy := max(0, y - min_dist); sy <= min(PR_EDGE - 1, y + min_dist); sy += 1 {
                    for sx := max(0, x - min_dist); sx <= min(PR_EDGE - 1, x + min_dist); sx += 1 {
                        if used[sy * PR_EDGE + sx] { too_close = true; break }
                    }
                    if too_close do break
                }
                if too_close do continue
                score: f32
                switch kind {
                case .Capital:     score = 0
                case .Farmstead:   score = pr.fert[idx]*2.2 + pr.sediment[idx]*0.6 + (0.5 if pr.river_w[idx] > 1.0 else 0.0) - pr.roughness[idx]
                case .Mine:        score = pr.iron_rich[idx]*1.8 + pr.gold_rich[idx]*2.0 + pr.magma[idx]*0.9 + pr.tectonic[idx]*0.8 + max(f32(0.0), pr.elev_m[idx]/1200.0)
                case .Port:        score = pr.river_w[idx]*0.15 + pr.fert[idx]*0.5
                case .Watchtower:  score = pr.roughness[idx] + (1.0 - abs(f32(x - PR_EDGE/2))/64.0)
                case .Bandit_Lair: score = pr.karst[idx]*2.5 + pr.roughness[idx]*1.2
                }
                if score > best_score { best_score = score; bx, by = x, y }
            }
        }
        used[by * PR_EDGE + bx] = true
        return
    }

    used: [PR_COUNT]bool
    used[(PR_EDGE / 2) * PR_EDGE + (PR_EDGE / 2)] = true

    layout := [LOCAL_SETTL - 1]Settl_Kind{
        .Farmstead, .Farmstead, .Farmstead, .Farmstead, .Farmstead, .Farmstead, .Farmstead,
        .Mine, .Mine, .Mine, .Mine,
        .Port, .Port, .Port,
        .Watchtower, .Watchtower, .Watchtower, .Watchtower,
        .Bandit_Lair, .Bandit_Lair, .Bandit_Lair, .Bandit_Lair, .Bandit_Lair,
    }
    mine_cursor  := 0
    settl_cursor := 0

    for i in 0 ..< len(layout) {
        kd := layout[i]
        gx, gy: int
        fid: i32 = -1

        // Приоритетно привязываем слоты к реальным L5-структурам из planet_geo.bin
        if kd == .Mine && mine_cursor < len(real_mines) {
            rm := real_mines[mine_cursor]; mine_cursor += 1
            if !used[rm.gy * PR_EDGE + rm.gx] {
                gx, gy, fid = rm.gx, rm.gy, rm.fid
                used[gy * PR_EDGE + gx] = true
            } else {
                gx, gy = pick_best_cell(pr, kd, &used, 9)
            }
        } else if (kd == .Farmstead || kd == .Port) && settl_cursor < len(real_settls) {
            rs := real_settls[settl_cursor]; settl_cursor += 1
            if !used[rs.gy * PR_EDGE + rs.gx] {
                gx, gy, fid = rs.gx, rs.gy, rs.fid
                used[gy * PR_EDGE + gx] = true
            } else {
                gx, gy = pick_best_cell(pr, kd, &used, 9)
            }
        } else {
            gx, gy = pick_best_cell(pr, kd, &used, 9)
        }

        sidx := i + 1
        pop_v, gar_v := f32(6.0), f32(0.8)
        if kd == .Farmstead       { pop_v = 11.0; gar_v = 0.9 }
        else if kd == .Port       { pop_v = 13.0; gar_v = 1.6 }
        else if kd == .Watchtower { pop_v = 3.5;  gar_v = 3.2 }
        else if kd == .Bandit_Lair{ pop_v = 2.5;  gar_v = 0.0 }

        pr.settlements[sidx] = Local_Settlement{
            kind = kd, gx = gx, gy = gy,
            pop = pop_v, food_stock = pop_v * 6.0, metal_stock = pop_v * 0.9,
            prosperity = 0.72, garrison = gar_v,
            has_river = pr.river_w[gy * PR_EDGE + gx] > 1.0,
            feature_id = fid,
        }
    }

    for i in 0 ..< LOCAL_AGENTS {
        pr.aalive[i] = 1
        if i < 1280 {
            h := i % 15; d := (h + 1 + (i / 15) % 14) % 15
            sh, sd := pr.settlements[h], pr.settlements[d]
            pr.akind[i] = .Caravan; pr.ahome[i] = i16(h); pr.adest[i] = i16(d)
            pr.ax[i] = f32(sh.gx) + f32(rand.float64(pr.rng) - 0.5) * 2.0
            pr.ay[i] = f32(sh.gy) + f32(rand.float64(pr.rng) - 0.5) * 2.0
            pr.atx[i] = f32(sd.gx); pr.aty[i] = f32(sd.gy)
            pr.aspeed[i] = 6.5 + f32(rand.float64(pr.rng)) * 3.0
            pr.acargo[i] = 8.0 + f32(rand.float64(pr.rng)) * 8.0
            pr.acargo_g[i] = 1 if sh.kind == .Mine else 0
            pr.ahp[i] = 12.0
        } else if i < 1728 {
            h := (i - 1280) % 19; d := (h + 3) % 19
            sh, sd := pr.settlements[h], pr.settlements[d]
            pr.akind[i] = .Patrol; pr.ahome[i] = i16(h); pr.adest[i] = i16(d)
            pr.ax[i] = f32(sh.gx); pr.ay[i] = f32(sh.gy)
            pr.atx[i] = f32(sd.gx); pr.aty[i] = f32(sd.gy)
            pr.aspeed[i] = 8.5; pr.ahp[i] = 24.0
        } else {
            h := 19 + (i - 1728) % 5; d := i % 15
            sh, sd := pr.settlements[h], pr.settlements[d]
            pr.akind[i] = .Bandit; pr.ahome[i] = i16(h); pr.adest[i] = i16(d)
            pr.ax[i] = f32(sh.gx) + f32(rand.float64(pr.rng) - 0.5) * 4.0
            pr.ay[i] = f32(sh.gy) + f32(rand.float64(pr.rng) - 0.5) * 4.0
            pr.atx[i] = f32(sd.gx); pr.aty[i] = f32(sd.gy)
            pr.aspeed[i] = 7.5; pr.ahp[i] = 14.0
        }
    }

    pr.feedback = Region_Feedback{
        food_yield_mult = 1.0, metal_yield_mult = 1.0,
        local_crime = 0.05, local_unrest = 0.05,
        mean_prosperity = 0.75, mean_mana = 0.35,
    }
}

// --- Генерация государств и политической карты Geo_Map ---

generate_distinct_color :: proc(rng: runtime.Random_Generator, s: int) -> [3]u8 {
    hue := math.mod(f64(s) * 0.61803398875, 1.0)
    sat := 0.55 + rand.float64(rng) * 0.35
    val := 0.60 + rand.float64(rng) * 0.30
    h6  := hue * 6.0
    i   := int(math.floor(h6))
    f   := h6 - f64(i)
    p   := val * (1.0 - sat)
    q   := val * (1.0 - f * sat)
    t   := val * (1.0 - (1.0 - f) * sat)
    r, g, b: f64
    switch i % 6 {
    case 0: r, g, b = val, t, p
    case 1: r, g, b = q, val, p
    case 2: r, g, b = p, val, t
    case 3: r, g, b = p, q, val
    case 4: r, g, b = t, p, val
    case:   r, g, b = val, p, q
    }
    return {u8(r * 255.0), u8(g * 255.0), u8(b * 255.0)}
}

generate_procedural_state_meta :: proc(rng: runtime.Random_Generator, s: int, cap: ^Province_Node) -> State_Meta {
    lat_d := abs(math.to_degrees(f64(cap.lat_rad)))
    biome := Biome.Plains
    if lat_d > 58.0 do biome = .Tundra
    else if cap.elev_m > 1100.0 || cap.roughness > 0.60 do biome = .Mountain
    else if .Coastal in cap.flags do biome = .Coast
    else if cap.humidity < 0.34 do biome = .Desert
    else if cap.humidity > 0.66 do biome = .Forest

    arch := 0.0
    if cap.mana_index > 0.45 && rand.float64(rng) < 0.50 do arch = 1.0
    if cap.mana_index > 0.68 && rand.float64(rng) < 0.40 do arch = 2.0

    gov := Government_Type.Feudal_Monarchy
    mon, era, tf := 0.45, 0.96, 0.60
    ag := 0.35 + rand.float64(rng) * 0.50

    if arch >= 2.0 {
        gov = .Magocracy; mon = 0.64; era = 1.05
    } else if biome == .Coast && rand.float64(rng) < 0.55 {
        gov = .Merchant_Republic; mon = 0.85; era = 1.10; tf = 0.90; ag = 0.28
    } else if biome == .Desert && rand.float64(rng) < 0.40 {
        gov = .Theocracy; mon = 0.62; era = 1.02
    } else if biome == .Plains && rand.float64(rng) < 0.35 {
        gov = .Military_Junta; mon = 0.26; era = 0.88; ag = 0.85
    } else if rand.float64(rng) < 0.30 {
        gov = .Noble_Oligarchy; mon = 0.38; era = 0.94
    } else if rand.float64(rng) < 0.25 {
        gov = .Absolute_Monarchy; mon = 0.78; era = 1.06
    }

    return State_Meta{
        id              = s,
        code            = fmt.aprintf("S%d", s + 1),
        name            = fmt.aprintf("Держава #%d (%v)", s + 1, biome),
        biome           = biome,
        pop_k           = 120.0 + rand.float64(rng) * 140.0,
        food_mult       = clamp(f64(0.78 + 0.55 * cap.soil_fertility + 0.15 * cap.humidity), 0.70, 1.45),
        metal_mult      = clamp(f64(0.68 + 0.85 * cap.metal_index + 0.20 * cap.magmatism), 0.65, 1.75),
        drug_mult       = clamp(f64(0.75 + 0.40 * cap.karst + 0.20 * cap.soil_fertility), 0.70, 1.45),
        archmages       = arch,
        aggression_bias = ag,
        trade_focus     = tf,
        init_gov        = gov,
        monetization    = mon,
        tech_era        = era,
        owns_strings    = true,
    }
}

geo_map_init :: proc(
gm: ^Geo_Map,
desc: ^World_Desc,
rng: runtime.Random_Generator,
target_cells: int,
num_init_states: int,
state_metas: []State_Meta,
state_alive: []bool,
state_colors: [][3]u8,
) {
    clear(&gm.provinces)
    clear(&gm.loot_events)
    clear(&gm.conquests)
    clear(&gm.sep_plan.rebel_cells)

    W :: 1280
    H :: 640
    probe_n :: 4096
    golden := math.PI * (3.0 - math.sqrt(5.0))
    land_hits := 0
    for i in 0 ..< probe_n {
        y := 1.0 - (f64(i) / f64(probe_n - 1)) * 2.0
        r := math.sqrt(max(0.0, 1.0 - y * y))
        th := golden * f64(i)
        lat_d := math.to_degrees(math.asin(clamp(y, -1.0, 1.0)))
        lon_d := math.to_degrees(math.atan2(math.sin(th) * r, math.cos(th) * r))
        if sample_elevation_at_lat_lon(desc, lat_d, lon_d) >= 0.0 do land_hits += 1
    }
    land_frac := max(0.08, f64(land_hits) / f64(probe_n))
    n_total   := clamp(int(f64(target_cells) / land_frac), target_cells, target_cells * 12)
    cell_area := f32((4.0 * math.PI * PLANET_RADIUS_KM * PLANET_RADIUS_KM) / f64(n_total))

    avg_t := f64(DEFAULT_PLANET.avg_temperature)
    if desc != nil do avg_t = f64(desc.planet.avg_temperature)
    temp_shift := avg_t - 13.0

    for i in 0 ..< n_total {
        y := 1.0 - (f64(i) / f64(n_total - 1)) * 2.0
        r := math.sqrt(max(0.0, 1.0 - y * y))
        th := golden * f64(i)
        sx := math.cos(th) * r
        sz := math.sin(th) * r
        lat_r := math.asin(clamp(y, -1.0, 1.0))
        lon_r := math.atan2(sz, sx)
        lat_d := math.to_degrees(lat_r)
        lon_d := math.to_degrees(lon_r)

        ts := sample_terrain_at_lat_lon(desc, lat_d, lon_d)
        if ts.elev_m < 0.0 do continue

        px := u16(clamp(int((lon_d + 180.0) / 360.0 * f64(W)), 0, W - 1))
        py := u16(clamp(int((90.0 - lat_d) / 180.0 * f64(H)), 0, H - 1))

        est_temp   := (28.0 + temp_shift) - (CLIMATE_POLE_EQUATOR_SPREAD / 90.0) * abs(lat_d) - CLIMATE_LAPSE_RATE * max(0.0, f64(ts.elev_m))
        temp_suit  := math.exp(-math.pow((est_temp - 15.5) / 16.5, 2.0))
        eff_moist  := clamp(f64(ts.humidity) * 0.65 + f64(ts.soil_fertility) * 0.45 + (0.12 if ts.coastal else 0.0), 0.05, 1.30)
        moist_suit := math.pow(clamp((eff_moist - 0.06) / 0.75, 0.06, 1.35), 1.15)
        terr_suit  := clamp(1.0 - 0.72 * f64(ts.roughness), 0.18, 1.0) * math.exp(-max(0.0, f64(ts.elev_m) - 800.0) / 1800.0)
        coast_bon  := 1.18 if ts.coastal else 1.0
        raw_suit   := temp_suit * moist_suit * terr_suit * coast_bon

        land_cap_loc := clamp(f32(raw_suit * 24.0), 1.2, 34.0)
        pop_loc      := clamp(land_cap_loc * 0.65, 0.8, 24.0)
        fert_loc     := clamp(land_cap_loc / 16.0, 0.15, 1.80)

        metal_idx := clamp(ts.iron*0.45 + ts.copper*0.30 + ts.gold*0.35, 0.0, 1.5)
        fuel_idx  := clamp(ts.coal*0.55 + ts.oil*0.45, 0.0, 1.5)
        mana_idx  := clamp(ts.mana_ley*0.75 + ts.magmatism*0.25, 0.0, 1.5)

        p := Province_Node{
            id = u32(len(gm.provinces)), occupier = -1,
            lat_rad = f32(lat_r), lon_rad = f32(lon_r),
            sx = f32(sx), sy = f32(y), sz = f32(sz),
            map_x = px, map_y = py,
            elev_m = ts.elev_m, roughness = ts.roughness, tectonic = ts.tectonic,
            humidity = ts.humidity, karst = ts.karst,
            magmatism = ts.magmatism, sediment = ts.sediment, metamorph = ts.metamorph,
            crust_age = ts.crust_age, soil_fertility = ts.soil_fertility,
            metal_index = metal_idx, fuel_index = fuel_idx, mana_index = mana_idx,
            area_km2 = cell_area, land_cap = land_cap_loc,
            population = pop_loc,
            tax_capacity = pop_loc * 0.08 * (0.65 + 0.25 * fert_loc + 0.15 * metal_idx),
            control = 1.0, garrison = pop_loc * 0.06,
            fort_level = 1.0 if (ts.roughness > 0.62 || rand.float32(rng) < 0.14) else 0.0,
            supply_ratio = 1.0,
        }
        if ts.coastal do p.flags += {.Coastal}
        if ts.roughness > 0.68 && ts.elev_m > 900.0 do p.flags += {.Mountain_Pass}
        if p.fort_level > 0.5 do p.flags += {.Fortified}
        append(&gm.provinces, p)
    }

    n_cells := len(gm.provinces)
    if n_cells == 0 do return

    avg_chord := f32(math.sqrt(4.0 * math.PI / f64(n_total)) * 1.52)
    avg_ch2   := avg_chord * avg_chord
    H_DIM :: 40
    H_CNT :: H_DIM * H_DIM * H_DIM

    head := make([]int, H_CNT)
    next := make([]int, n_cells)
    defer delete(head); defer delete(next)
    for &h in head do h = -1

    hash_coord :: #force_inline proc(x, y, z: f32) -> (gx, gy, gz: int) {
        gx = clamp(int((x + 1.0) * 0.5 * f32(H_DIM)), 0, H_DIM - 1)
        gy = clamp(int((y + 1.0) * 0.5 * f32(H_DIM)), 0, H_DIM - 1)
        gz = clamp(int((z + 1.0) * 0.5 * f32(H_DIM)), 0, H_DIM - 1)
        return
    }

    for i in 0 ..< n_cells {
        p := &gm.provinces[i]
        gx, gy, gz := hash_coord(p.sx, p.sy, p.sz)
        b := (gz * H_DIM + gy) * H_DIM + gx
        next[i] = head[b]; head[b] = i
    }

    Cand :: struct { idx: u32, d2: f32 }
    cands: [32]Cand
    for i in 0 ..< n_cells {
        pi := &gm.provinces[i]
        gx, gy, gz := hash_coord(pi.sx, pi.sy, pi.sz)
        cn := 0
        for dz in max(0, gz - 1) ..= min(H_DIM - 1, gz + 1) {
            for dy in max(0, gy - 1) ..= min(H_DIM - 1, gy + 1) {
                for dx in max(0, gx - 1) ..= min(H_DIM - 1, gx + 1) {
                    j := head[(dz * H_DIM + dy) * H_DIM + dx]
                    for j != -1 {
                        if j != i {
                            pj := &gm.provinces[j]
                            ddx, ddy, ddz := pi.sx - pj.sx, pi.sy - pj.sy, pi.sz - pj.sz
                            d2 := ddx*ddx + ddy*ddy + ddz*ddz
                            if d2 < avg_ch2 && cn < len(cands) {
                                cands[cn] = Cand{idx = u32(j), d2 = d2}; cn += 1
                            }
                        }
                        j = next[j]
                    }
                }
            }
        }
        for a in 1 ..< cn {
            key := cands[a]; b := a - 1
            for b >= 0 && cands[b].d2 > key.d2 { cands[b + 1] = cands[b]; b -= 1 }
            cands[b + 1] = key
        }
        take := min(cn, MAX_NEIGHBORS)
        pi.num_neighbors = u8(take)
        for k in 0 ..< take {
            pj := &gm.provinces[cands[k].idx]
            d_km := great_circle_distance_km(pi.lat_rad, pi.lon_rad, pj.lat_rad, pj.lon_rad)
            pi.neighbors[k] = cands[k].idx
            pi.border_km[k] = max(f32(40.0), 260.0 - d_km * 0.4)
        }
    }

    n_states := clamp(num_init_states, 2, MAX_STATES)
    cap_cells := make([]u32, n_states); defer delete(cap_cells)
    used_cap  := make([]bool, n_cells); defer delete(used_cap)

    for s in 0 ..< n_states {
        state_alive[s] = true
        best_cell := u32(0)

        if s < len(STATES_META) {
            meta := STATES_META[s]
            lat_d, lon_d := oct_px_to_lat_lon(f64(meta.px), f64(meta.py))
            t_lat, t_lon := f32(math.to_radians(lat_d)), f32(math.to_radians(lon_d))
            best_d := f32(1e9)
            for i in 0 ..< n_cells {
                if used_cap[i] do continue
                d := great_circle_distance_km(t_lat, t_lon, gm.provinces[i].lat_rad, gm.provinces[i].lon_rad)
                if d < best_d { best_d = d; best_cell = u32(i) }
            }
            state_metas[s]  = meta
            state_colors[s] = STATE_BASE_PALETTE[s]
        } else {
            best_score := f32(-1e9)
            for i in 0 ..< n_cells {
                if used_cap[i] do continue
                pi := &gm.provinces[i]
                min_d := f32(1e9)
                for prev in 0 ..< s {
                    pc := &gm.provinces[cap_cells[prev]]
                    d := great_circle_distance_km(pi.lat_rad, pi.lon_rad, pc.lat_rad, pc.lon_rad)
                    if d < min_d do min_d = d
                }
                sc := min_d * (0.65 + 0.25*(pi.land_cap/10.0) + 0.10*pi.metal_index)
                if sc > best_score { best_score = sc; best_cell = u32(i) }
            }
            pc := &gm.provinces[best_cell]
            state_metas[s]  = generate_procedural_state_meta(rng, s, pc)
            state_colors[s] = generate_distinct_color(rng, s)
        }
        used_cap[best_cell] = true
        cap_cells[s] = best_cell

        px, py := lat_lon_to_oct_px(math.to_degrees(f64(gm.provinces[best_cell].lat_rad)), math.to_degrees(f64(gm.provinces[best_cell].lon_rad)))
        state_metas[s].px = clamp(int(px), 0, 1023)
        state_metas[s].py = clamp(int(py), 0, 1023)
    }

    dist_cost := make([]f32, n_cells); defer delete(dist_cost)
    owner_tmp := make([]int, n_cells); defer delete(owner_tmp)
    for i in 0 ..< n_cells { dist_cost[i] = 1e9; owner_tmp[i] = -1 }

    queue := make([dynamic]u32, 0, n_cells * 4); defer delete(queue)
    in_q  := make([]bool, n_cells); defer delete(in_q)

    for s in 0 ..< n_states {
        cid := cap_cells[s]
        dist_cost[cid] = 0.0; owner_tmp[cid] = s
        append(&queue, cid); in_q[cid] = true
        gm.provinces[cid].flags += {.Capital, .Fortified}
        gm.provinces[cid].fort_level = 3.0
    }

    qh := 0
    for qh < len(queue) {
        u := queue[qh]; qh += 1; in_q[u] = false
        pu := &gm.provinces[u]; du := dist_cost[u]
        for k in 0 ..< int(pu.num_neighbors) {
            v := pu.neighbors[k]; pv := &gm.provinces[v]
            step_km := great_circle_distance_km(pu.lat_rad, pu.lon_rad, pv.lat_rad, pv.lon_rad)
            pen := 1.0 + 1.6 * pv.roughness + max(f32(0.0), pv.elev_m - 700.0) / 1400.0
            nd := du + step_km * pen
            if nd < dist_cost[v] {
                dist_cost[v] = nd; owner_tmp[v] = owner_tmp[u]
                if !in_q[v] { append(&queue, v); in_q[v] = true }
            }
        }
    }

    for i in 0 ..< n_cells {
        s := u8(clamp(owner_tmp[i], 0, n_states - 1))
        p := &gm.provinces[i]
        p.state_id = s; p.owner = s; p.culture_id = s; p.occupier = -1
    }
}

geo_map_destroy :: proc(gm: ^Geo_Map) {
    delete(gm.provinces)
    delete(gm.loot_events)
    delete(gm.conquests)
    delete(gm.sep_plan.rebel_cells)
}