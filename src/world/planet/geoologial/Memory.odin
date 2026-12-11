package geologial

import "core:fmt"
import "core:mem"
import "core:os"
import "vendor:zlib"

// =============================================================================
// MEMORY: Владеющий контейнер Planet_Geo_Map (6 граней кубосферы),
//         заголовки и сжатая сериализация на диск (2D MED по граням + zlib).
// =============================================================================

Geo_Section_Desc :: struct #packed {
    raw_size:  u32,
    comp_size: u32,
}
#assert(size_of(Geo_Section_Desc) == 8)

Geo_File_Header :: struct #packed {
    magic:         u32,
    version:       u32,
    seed:          i32,
    water_world:   u16,
    avg_temp_x100: i16,
    feature_count: u32,
    item_count:    u32,
    section_count: u32,
    sections:      [GEO_MAX_SECTIONS]Geo_Section_Desc,
}

Geo_State_Header :: struct #packed {
    magic:             u32,
    version:           u32,
    seed:              i32,
    feature_count:     u32,
    uncompressed_size: u32,
    compressed_size:   u32,
}

Planet_Geo_Map :: struct {
    planet:         Geo_Planet_Params,

    // L1 (6 x 1024x1024)
    elev:           []i16,
    tectonic:       []u8,

    // L2 (6 x 512x512)
    roughness:      []u8,
    magmatism:      []u8,
    sediment:       []u8,
    metamorph:      []u8,
    crust_age:      []u8,

    // L3 (6 x 256x256)
    ocean_fetch:    []u8,
    soil_fertility: []u8,
    ore_packed:     []Ore_Packed,

    // L4 (6 x 128x128)
    temp_delta:     []i8,
    humidity:       []u8,
    karst:          []u8,

    // L5 (Разреженные мутабельные объекты + CSR 6 x 256x256)
    features:       [dynamic]Geo_Feature,
    feat_attrs:     [dynamic]Geo_Feature_Attr,
    feat_states:    [dynamic]u8,
    bucket_start:   []i32,
    bucket_count:   []u16,
    bucket_items:   [dynamic]i32,

    allocator:      mem.Allocator,
}

geo_map_make :: proc(allocator := context.allocator) -> Planet_Geo_Map {
    m: Planet_Geo_Map
    m.allocator = allocator

    m.elev           = make([]i16, L1_COUNT, allocator)
    m.tectonic       = make([]u8,  L1_COUNT, allocator)

    m.roughness      = make([]u8,  L2_COUNT, allocator)
    m.magmatism      = make([]u8,  L2_COUNT, allocator)
    m.sediment       = make([]u8,  L2_COUNT, allocator)
    m.metamorph      = make([]u8,  L2_COUNT, allocator)
    m.crust_age      = make([]u8,  L2_COUNT, allocator)

    m.ocean_fetch    = make([]u8,         L3_COUNT, allocator)
    m.soil_fertility = make([]u8,         L3_COUNT, allocator)
    m.ore_packed     = make([]Ore_Packed, L3_COUNT, allocator)

    m.temp_delta     = make([]i8,  L4_COUNT, allocator)
    m.humidity       = make([]u8,  L4_COUNT, allocator)
    m.karst          = make([]u8,  L4_COUNT, allocator)

    m.features       = make([dynamic]Geo_Feature,      0, 4096, allocator)
    m.feat_attrs     = make([dynamic]Geo_Feature_Attr, 0, 4096, allocator)
    m.feat_states    = make([dynamic]u8,               0, 4096, allocator)
    m.bucket_start   = make([]i32, L3_COUNT, allocator)
    m.bucket_count   = make([]u16, L3_COUNT, allocator)
    m.bucket_items   = make([dynamic]i32,              0, 4096, allocator)
    return m
}

geo_map_clear_features :: proc(m: ^Planet_Geo_Map) {
    if m == nil do return
    clear(&m.features)
    clear(&m.feat_attrs)
    clear(&m.feat_states)
    clear(&m.bucket_items)
    if len(m.bucket_start) == L3_COUNT do mem.zero_slice(m.bucket_start)
    if len(m.bucket_count) == L3_COUNT do mem.zero_slice(m.bucket_count)
}

geo_map_destroy :: proc(m: ^Planet_Geo_Map) {
    if m == nil do return
    a := m.allocator

    delete(m.elev, a)
    delete(m.tectonic, a)
    delete(m.roughness, a)
    delete(m.magmatism, a)
    delete(m.sediment, a)
    delete(m.metamorph, a)
    delete(m.crust_age, a)
    delete(m.ocean_fetch, a)
    delete(m.soil_fertility, a)
    delete(m.ore_packed, a)
    delete(m.temp_delta, a)
    delete(m.humidity, a)
    delete(m.karst, a)

    delete(m.features)
    delete(m.feat_attrs)
    delete(m.feat_states)
    delete(m.bucket_start, a)
    delete(m.bucket_count, a)
    delete(m.bucket_items)
    m^ = {}
}

geo_file_path :: proc(save_dir: string) -> string {
    return fmt.tprintf("%s/planet_geo.bin", save_dir)
}

geo_state_file_path :: proc(save_dir: string) -> string {
    return fmt.tprintf("%s/planet_geo_state.bin", save_dir)
}

@(private = "file")
pack_zlib_append :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, raw: []u8) -> bool {
    idx := int(hdr.section_count)
    if idx >= GEO_MAX_SECTIONS do return false

    if len(raw) == 0 {
        hdr.sections[idx] = Geo_Section_Desc{raw_size = 0, comp_size = 0}
        hdr.section_count += 1
        return true
    }

    bound := zlib.compressBound(zlib.uLong(len(raw)))
    comp  := make([]u8, bound, context.temp_allocator)
    clen  := bound
    if zlib.compress(raw_data(comp), &clen, raw_data(raw), zlib.uLong(len(raw))) != 0 {
        return false
    }

    hdr.sections[idx] = Geo_Section_Desc{
        raw_size  = u32(len(raw)),
        comp_size = u32(clen),
    }
    hdr.section_count += 1
    append(dst, ..comp[:int(clen)])
    return true
}

@(private = "file")
unpack_zlib_section :: proc(src: []u8, desc: Geo_Section_Desc, out_raw: []u8) -> bool {
    if desc.raw_size == 0 do return len(out_raw) == 0
    if int(desc.raw_size) != len(out_raw) || int(desc.comp_size) > len(src) do return false

    ulen := zlib.uLong(desc.raw_size)
    res := zlib.uncompress(raw_data(out_raw), &ulen, raw_data(src), zlib.uLong(desc.comp_size))
    return res == 0 && u32(ulen) == desc.raw_size
}

@(private = "file")
med_pred_i32 :: #force_inline proc "contextless" (a, b, c: i32) -> i32 {
    mn := min(a, b)
    mx := max(a, b)
    if c >= mx do return mn
    if c <= mn do return mx
    return a + b - c
}

@(private = "file")
zigzag_i8 :: #force_inline proc "contextless" (v: i8) -> u8 {
    return u8((v << 1) ~ (v >> 7))
}

@(private = "file")
unzigzag_u8 :: #force_inline proc "contextless" (z: u8) -> i8 {
    return i8((z >> 1) ~ u8(-i8(z & 1)))
}

@(private = "file")
zigzag_i16 :: #force_inline proc "contextless" (v: i16) -> u16 {
    return u16((v << 1) ~ (v >> 15))
}

@(private = "file")
unzigzag_u16 :: #force_inline proc "contextless" (z: u16) -> i16 {
    return i16((z >> 1) ~ u16(-i16(z & 1)))
}

@(private = "file")
zigzag_i32 :: #force_inline proc "contextless" (v: i32) -> u32 {
    return u32((v << 1) ~ (v >> 31))
}

@(private = "file")
unzigzag_u32 :: #force_inline proc "contextless" (z: u32) -> i32 {
    return i32((z >> 1) ~ u32(-i32(z & 1)))
}

@(private = "file")
save_u8_quant_delta :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, plane: []u8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: u8 = 0
            diag: u8 = 0
            for col in 0 ..< edge {
                i := off + col
                qv := u8((u16(plane[i]) + u16(q / 2)) / u16(q)) if q > 1 else plane[i]
                up := prev_row[col]
                pred := u8(med_pred_i32(i32(left), i32(up), i32(diag)))
                tmp[i] = zigzag_i8(i8(qv - pred))
                diag = up
                left = qv
                prev_row[col] = qv
            }
        }
    }
    return pack_zlib_append(dst, hdr, tmp)
}

@(private = "file")
load_u8_quant_delta :: proc(src: []u8, desc: Geo_Section_Desc, plane: []u8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    if !unpack_zlib_section(src, desc, tmp) do return false
    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: u8 = 0
            diag: u8 = 0
            for col in 0 ..< edge {
                i := off + col
                up := prev_row[col]
                pred := u8(med_pred_i32(i32(left), i32(up), i32(diag)))
                qv := pred + u8(unzigzag_u8(tmp[i]))
                plane[i] = u8(min(u16(qv) * u16(q), 255))
                diag = up
                left = qv
                prev_row[col] = qv
            }
        }
    }
    return true
}

@(private = "file")
save_i8_quant_delta :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, plane: []i8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: u8 = 0
            diag: u8 = 0
            for col in 0 ..< edge {
                i := off + col
                shifted := u16(i16(plane[i]) + 128)
                qv := u8((shifted + u16(q / 2)) / u16(q)) if q > 1 else u8(shifted)
                up := prev_row[col]
                pred := u8(med_pred_i32(i32(left), i32(up), i32(diag)))
                tmp[i] = zigzag_i8(i8(qv - pred))
                diag = up
                left = qv
                prev_row[col] = qv
            }
        }
    }
    return pack_zlib_append(dst, hdr, tmp)
}

@(private = "file")
load_i8_quant_delta :: proc(src: []u8, desc: Geo_Section_Desc, plane: []i8, edge: int, q: u8) -> bool {
    tmp := make([]u8, len(plane), context.temp_allocator)
    if !unpack_zlib_section(src, desc, tmp) do return false
    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: u8 = 0
            diag: u8 = 0
            for col in 0 ..< edge {
                i := off + col
                up := prev_row[col]
                pred := u8(med_pred_i32(i32(left), i32(up), i32(diag)))
                qv := pred + u8(unzigzag_u8(tmp[i]))
                val := i16(qv) * i16(q) - 128
                plane[i] = i8(clamp(val, -128, 127))
                diag = up
                left = qv
                prev_row[col] = qv
            }
        }
    }
    return true
}

@(private = "file")
save_ore_packed_delta :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, plane: []Ore_Packed, edge: int) -> bool {
    n := len(plane)
    soa := make([]u8, n * 6, context.temp_allocator)
    p0, p1, p2 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n]
    p3, p4, p5 := soa[3*n:4*n], soa[4*n:5*n], soa[5*n:6*n]

    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        pr0, pr1, pr2, pr3, pr4, pr5: [L3_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            l0, l1, l2, l3, l4, l5: u8
            d0, d1, d2, d3, d4, d5: u8
            for col in 0 ..< edge {
                i := off + col
                op := plane[i]
                u0, u1, u2, u3, u4, u5 := pr0[col], pr1[col], pr2[col], pr3[col], pr4[col], pr5[col]
                p0[i] = zigzag_i8(i8(op.u_hyd  - u8(med_pred_i32(i32(l0), i32(u0), i32(d0)))))
                p1[i] = zigzag_i8(i8(op.redox  - u8(med_pred_i32(i32(l1), i32(u1), i32(d1)))))
                p2[i] = zigzag_i8(i8(op.ph_alk - u8(med_pred_i32(i32(l2), i32(u2), i32(d2)))))
                p3[i] = zigzag_i8(i8(op.silica - u8(med_pred_i32(i32(l3), i32(u3), i32(d3)))))
                p4[i] = zigzag_i8(i8(op.u_sal  - u8(med_pred_i32(i32(l4), i32(u4), i32(d4)))))
                p5[i] = zigzag_i8(i8(op.plume  - u8(med_pred_i32(i32(l5), i32(u5), i32(d5)))))
                d0, d1, d2, d3, d4, d5 = u0, u1, u2, u3, u4, u5
                l0, l1, l2, l3, l4, l5 = op.u_hyd, op.redox, op.ph_alk, op.silica, op.u_sal, op.plume
                pr0[col], pr1[col], pr2[col], pr3[col], pr4[col], pr5[col] = l0, l1, l2, l3, l4, l5
            }
        }
    }
    return pack_zlib_append(dst, hdr, soa)
}

@(private = "file")
load_ore_packed_delta :: proc(src: []u8, desc: Geo_Section_Desc, plane: []Ore_Packed, edge: int) -> bool {
    n := len(plane)
    soa := make([]u8, n * 6, context.temp_allocator)
    if !unpack_zlib_section(src, desc, soa) do return false
    p0, p1, p2 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n]
    p3, p4, p5 := soa[3*n:4*n], soa[4*n:5*n], soa[5*n:6*n]

    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        pr0, pr1, pr2, pr3, pr4, pr5: [L3_EDGE]u8
        for row in 0 ..< edge {
            off := f_off + row * edge
            l0, l1, l2, l3, l4, l5: u8
            d0, d1, d2, d3, d4, d5: u8
            for col in 0 ..< edge {
                i := off + col
                u0, u1, u2, u3, u4, u5 := pr0[col], pr1[col], pr2[col], pr3[col], pr4[col], pr5[col]
                v0 := u8(med_pred_i32(i32(l0), i32(u0), i32(d0))) + u8(unzigzag_u8(p0[i]))
                v1 := u8(med_pred_i32(i32(l1), i32(u1), i32(d1))) + u8(unzigzag_u8(p1[i]))
                v2 := u8(med_pred_i32(i32(l2), i32(u2), i32(d2))) + u8(unzigzag_u8(p2[i]))
                v3 := u8(med_pred_i32(i32(l3), i32(u3), i32(d3))) + u8(unzigzag_u8(p3[i]))
                v4 := u8(med_pred_i32(i32(l4), i32(u4), i32(d4))) + u8(unzigzag_u8(p4[i]))
                v5 := u8(med_pred_i32(i32(l5), i32(u5), i32(d5))) + u8(unzigzag_u8(p5[i]))
                plane[i] = Ore_Packed{
                    u_hyd  = v0 & 0x1F,
                    redox  = v1 & 0x3F,
                    ph_alk = v2 & 0x3F,
                    silica = v3 & 0x3F,
                    u_sal  = v4 & 0x07,
                    plume  = v5 & 0x3F,
                }
                d0, d1, d2, d3, d4, d5 = u0, u1, u2, u3, u4, u5
                l0, l1, l2, l3, l4, l5 = v0, v1, v2, v3, v4, v5
                pr0[col], pr1[col], pr2[col], pr3[col], pr4[col], pr5[col] = v0, v1, v2, v3, v4, v5
            }
        }
    }
    return true
}

@(private = "file")
save_i16_quant_delta_bytesplit :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, plane: []i16, edge: int, q: i16) -> bool {
    n := len(plane)
    soa := make([]u8, n * 2, context.temp_allocator)
    lo := soa[0:n]
    hi := soa[n : n*2]

    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]i16
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: i16 = 0
            diag: i16 = 0
            for col in 0 ..< edge {
                i := off + col
                v := f32(plane[i]) / f32(q)
                qi := i16(clamp(i32(v >= 0 ? v + 0.5 : v - 0.5), -32768 / i32(q), 32767 / i32(q)))
                up := prev_row[col]
                pred := i16(med_pred_i32(i32(left), i32(up), i32(diag)))
                zz := zigzag_i16(qi - pred)
                lo[i] = u8(zz & 0xFF)
                hi[i] = u8(zz >> 8)
                diag = up
                left = qi
                prev_row[col] = qi
            }
        }
    }
    return pack_zlib_append(dst, hdr, soa)
}

@(private = "file")
load_i16_quant_delta_bytesplit :: proc(src: []u8, desc: Geo_Section_Desc, plane: []i16, edge: int, q: i16) -> bool {
    n := len(plane)
    soa := make([]u8, n * 2, context.temp_allocator)
    if !unpack_zlib_section(src, desc, soa) do return false
    lo := soa[0:n]
    hi := soa[n : n*2]

    face_count := edge * edge
    for f in 0 ..< CUBE_FACE_COUNT {
        f_off := f * face_count
        prev_row: [L1_EDGE]i16
        for row in 0 ..< edge {
            off := f_off + row * edge
            left: i16 = 0
            diag: i16 = 0
            for col in 0 ..< edge {
                i := off + col
                up := prev_row[col]
                pred := i16(med_pred_i32(i32(left), i32(up), i32(diag)))
                zz := u16(lo[i]) | (u16(hi[i]) << 8)
                qi := pred + unzigzag_u16(zz)
                plane[i] = qi * q
                diag = up
                left = qi
                prev_row[col] = qi
            }
        }
    }
    return true
}

@(private = "file")
save_features_soa :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, features: []Geo_Feature) -> bool {
    n := len(features)
    if n == 0 do return pack_zlib_append(dst, hdr, nil)

    soa := make([]u8, n * 10, context.temp_allocator)
    m0, m1, m2, m3, m4, m5 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n], soa[3*n:4*n], soa[4*n:5*n], soa[5*n:6*n]
    p_slo := soa[6*n:7*n]
    p_shi := soa[7*n:8*n]
    p_wyr := soa[8*n:9*n]
    p_rad := soa[9*n:10*n]

    prev_m: u64 = 0
    for f, i in features {
        cur_m := morton_face_2d(f.face, f.wx_q, f.wz_q)
        diff := cur_m - prev_m
        prev_m = cur_m
        m0[i] = u8(diff)
        m1[i] = u8(diff >> 8)
        m2[i] = u8(diff >> 16)
        m3[i] = u8(diff >> 24)
        m4[i] = u8(diff >> 32)
        m5[i] = u8(diff >> 40)
        p_slo[i] = u8(f.sub_id & 0xFF)
        p_shi[i] = u8((f.sub_id >> 8) & 0x3) | (u8(f.fkind) << 2)
        p_wyr[i] = u8(f.wy_rel)
        p_rad[i] = f.radius_q
    }
    return pack_zlib_append(dst, hdr, soa)
}

@(private = "file")
load_features_soa :: proc(src: []u8, desc: Geo_Section_Desc, features: []Geo_Feature) -> bool {
    if desc.raw_size == 0 do return len(features) == 0
    n := len(features)
    soa := make([]u8, n * 10, context.temp_allocator)
    if !unpack_zlib_section(src, desc, soa) do return false

    compact1by1 :: #force_inline proc "contextless" (v_in: u64) -> u32 {
        v := v_in & 0x5555_5555_5555_5555
        v = (v | (v >> 1))  & 0x3333_3333_3333_3333
        v = (v | (v >> 2))  & 0x0F0F_0F0F_0F0F_0F0F
        v = (v | (v >> 4))  & 0x00FF_00FF_00FF_00FF
        v = (v | (v >> 8))  & 0x0000_FFFF_0000_FFFF
        v = (v | (v >> 16)) & 0x0000_0000_FFFF_FFFF
        return u32(v)
    }

    m0, m1, m2, m3, m4, m5 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n], soa[3*n:4*n], soa[4*n:5*n], soa[5*n:6*n]
    p_slo := soa[6*n:7*n]
    p_shi := soa[7*n:8*n]
    p_wyr := soa[8*n:9*n]
    p_rad := soa[9*n:10*n]

    cur_m: u64 = 0
    for i in 0 ..< n {
        diff := u64(m0[i]) | (u64(m1[i]) << 8) | (u64(m2[i]) << 16) |
        (u64(m3[i]) << 24) | (u64(m4[i]) << 32) | (u64(m5[i]) << 40)
        cur_m += diff
        m2d := cur_m & ((u64(1) << 38) - 1)
        features[i] = Geo_Feature{
            fkind    = Geo_Feature_Kind((p_shi[i] >> 2) & 0x3),
            sub_id   = u16(p_slo[i]) | (u16(p_shi[i] & 0x3) << 8),
            face     = Cube_Face((cur_m >> 38) & 0x7),
            wx_q     = compact1by1(m2d) & ((1 << 19) - 1),
            wz_q     = compact1by1(m2d >> 1) & ((1 << 19) - 1),
            wy_rel   = u16(p_wyr[i] & 0x3F),
            radius_q = p_rad[i],
        }
    }
    return true
}

@(private = "file")
save_i32_delta_bytesplit :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, vals: []i32) -> bool {
    n := len(vals)
    if n == 0 do return pack_zlib_append(dst, hdr, nil)
    soa := make([]u8, n * 4, context.temp_allocator)
    p0, p1, p2, p3 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n], soa[3*n:4*n]
    prev: i32 = 0
    for v, i in vals {
        zz := zigzag_i32(v - prev)
        prev = v
        p0[i] = u8(zz)
        p1[i] = u8(zz >> 8)
        p2[i] = u8(zz >> 16)
        p3[i] = u8(zz >> 24)
    }
    return pack_zlib_append(dst, hdr, soa)
}

@(private = "file")
load_i32_delta_bytesplit :: proc(src: []u8, desc: Geo_Section_Desc, out_vals: []i32) -> bool {
    if desc.raw_size == 0 do return len(out_vals) == 0
    n := len(out_vals)
    soa := make([]u8, n * 4, context.temp_allocator)
    if !unpack_zlib_section(src, desc, soa) do return false
    p0, p1, p2, p3 := soa[0*n:1*n], soa[1*n:2*n], soa[2*n:3*n], soa[3*n:4*n]
    prev: i32 = 0
    for i in 0 ..< n {
        zz := u32(p0[i]) | (u32(p1[i]) << 8) | (u32(p2[i]) << 16) | (u32(p3[i]) << 24)
        prev += unzigzag_u32(zz)
        out_vals[i] = prev
    }
    return true
}

@(private = "file")
save_bytesplit_raw :: proc(dst: ^[dynamic]u8, hdr: ^Geo_File_Header, raw_bytes: []u8, elem_size: int) -> bool {
    if len(raw_bytes) == 0 {
        return pack_zlib_append(dst, hdr, nil)
    }
    count := len(raw_bytes) / elem_size
    soa := make([]u8, len(raw_bytes), context.temp_allocator)
    for b in 0 ..< elem_size {
        plane := soa[b*count : (b+1)*count]
        for i in 0 ..< count {
            plane[i] = raw_bytes[i*elem_size + b]
        }
    }
    return pack_zlib_append(dst, hdr, soa)
}

@(private = "file")
load_bytesplit_raw :: proc(src: []u8, desc: Geo_Section_Desc, out_bytes: []u8, elem_size: int) -> bool {
    if desc.raw_size == 0 do return len(out_bytes) == 0
    soa := make([]u8, len(out_bytes), context.temp_allocator)
    if !unpack_zlib_section(src, desc, soa) do return false

    count := len(out_bytes) / elem_size
    for b in 0 ..< elem_size {
        plane := soa[b*count : (b+1)*count]
        for i in 0 ..< count {
            out_bytes[i*elem_size + b] = plane[i]
        }
    }
    return true
}

geo_map_save :: proc(m: ^Planet_Geo_Map, seed: i32, planet: Geo_Planet_Params, save_dir: string) -> bool {
    if m == nil do return false

    hdr := Geo_File_Header{
        magic         = GEO_FILE_MAGIC,
        version       = GEO_FILE_VERSION,
        seed          = seed,
        water_world   = planet.water_world,
        avg_temp_x100 = i16(planet.avg_temperature * 100.0),
        feature_count = u32(len(m.features)),
        item_count    = u32(len(m.bucket_items)),
    }

    payload := make([dynamic]u8, 0, 12 * 1024 * 1024, context.temp_allocator)

    if !save_i16_quant_delta_bytesplit(&payload, &hdr, m.elev,     L1_EDGE, Q_ELEV) do return false
    if !save_u8_quant_delta           (&payload, &hdr, m.tectonic, L1_EDGE, Q_TECT) do return false

    if !save_u8_quant_delta(&payload, &hdr, m.roughness, L2_EDGE, Q_L2) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.magmatism, L2_EDGE, Q_L2) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.sediment,  L2_EDGE, Q_L2) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.metamorph, L2_EDGE, Q_L2) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.crust_age, L2_EDGE, Q_L2) do return false

    if !save_u8_quant_delta  (&payload, &hdr, m.ocean_fetch,    L3_EDGE, Q_L3) do return false
    if !save_u8_quant_delta  (&payload, &hdr, m.soil_fertility, L3_EDGE, Q_L3) do return false
    if !save_ore_packed_delta(&payload, &hdr, m.ore_packed,     L3_EDGE)       do return false

    if !save_i8_quant_delta(&payload, &hdr, m.temp_delta, L4_EDGE, Q_L4) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.humidity,   L4_EDGE, Q_L4) do return false
    if !save_u8_quant_delta(&payload, &hdr, m.karst,      L4_EDGE, Q_L4) do return false

    attr_bytes := mem.slice_to_bytes(m.feat_attrs[:])
    bc_bytes   := mem.slice_to_bytes(m.bucket_count)

    if !save_features_soa       (&payload, &hdr, m.features[:])       do return false
    if !pack_zlib_append        (&payload, &hdr, attr_bytes)          do return false
    if !pack_zlib_append        (&payload, &hdr, m.feat_states[:])    do return false
    if !save_bytesplit_raw      (&payload, &hdr, bc_bytes, size_of(u16)) do return false
    if !save_i32_delta_bytesplit(&payload, &hdr, m.bucket_items[:])   do return false

    total := size_of(Geo_File_Header) + len(payload)
    file_bytes := make([]u8, total, context.temp_allocator)
    (^Geo_File_Header)(raw_data(file_bytes))^ = hdr
    copy(file_bytes[size_of(Geo_File_Header):], payload[:])

    path := geo_file_path(save_dir)
    if err := os.write_entire_file(path, file_bytes); err != nil {
        fmt.eprintln("[geologial] ошибка записи:", path, err)
        return false
    }
    fmt.printf("[geologial] planet_geo.bin сохранён: %.2f MiB (%d секций, %d объектов)\n",
    f64(total) / (1024.0 * 1024.0), int(hdr.section_count), len(m.features))
    return true
}

geo_map_load :: proc(m: ^Planet_Geo_Map, seed: i32, planet: Geo_Planet_Params, save_dir: string) -> bool {
    if m == nil do return false
    path := geo_file_path(save_dir)
    if !os.exists(path) do return false

    file_data, err := os.read_entire_file(path, context.allocator)
    if err != nil do return false
    defer delete(file_data)

    if len(file_data) < size_of(Geo_File_Header) do return false
    hdr := (^Geo_File_Header)(raw_data(file_data))^

    if hdr.magic != GEO_FILE_MAGIC || hdr.version != GEO_FILE_VERSION ||
    hdr.seed != seed || hdr.water_world != planet.water_world ||
    hdr.avg_temp_x100 != i16(planet.avg_temperature * 100.0) ||
    hdr.section_count > GEO_MAX_SECTIONS {
        return false
    }

    geo_map_clear_features(m)
    m.planet = planet
    resize(&m.features,     int(hdr.feature_count))
    resize(&m.feat_attrs,   int(hdr.feature_count))
    resize(&m.feat_states,  int(hdr.feature_count))
    resize(&m.bucket_items, int(hdr.item_count))

    cursor := size_of(Geo_File_Header)
    sec_idx := 0
    next_sec :: #force_inline proc(data: []u8, hdr: ^Geo_File_Header, cur, sidx: ^int) -> ([]u8, Geo_Section_Desc, bool) {
        if sidx^ >= int(hdr.section_count) do return nil, {}, false
        d := hdr.sections[sidx^]
        sidx^ += 1
        end := cur^ + int(d.comp_size)
        if end > len(data) do return nil, {}, false
        slice := data[cur^:end]
        cur^ = end
        return slice, d, true
    }

    fail :: #force_inline proc(m: ^Planet_Geo_Map) -> bool {
        geo_map_clear_features(m)
        return false
    }

    s: []u8; d: Geo_Section_Desc; ok: bool

    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_i16_quant_delta_bytesplit(s, d, m.elev,     L1_EDGE, Q_ELEV) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta           (s, d, m.tectonic, L1_EDGE, Q_TECT) do return fail(m)

    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.roughness, L2_EDGE, Q_L2) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.magmatism, L2_EDGE, Q_L2) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.sediment,  L2_EDGE, Q_L2) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.metamorph, L2_EDGE, Q_L2) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.crust_age, L2_EDGE, Q_L2) do return fail(m)

    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta  (s, d, m.ocean_fetch,    L3_EDGE, Q_L3) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta  (s, d, m.soil_fertility, L3_EDGE, Q_L3) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_ore_packed_delta(s, d, m.ore_packed,     L3_EDGE)       do return fail(m)

    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_i8_quant_delta(s, d, m.temp_delta, L4_EDGE, Q_L4) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.humidity,   L4_EDGE, Q_L4) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_u8_quant_delta(s, d, m.karst,      L4_EDGE, Q_L4) do return fail(m)

    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_features_soa       (s, d, m.features[:])                                 do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !unpack_zlib_section     (s, d, mem.slice_to_bytes(m.feat_attrs[:]))            do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !unpack_zlib_section     (s, d, m.feat_states[:])                              do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_bytesplit_raw      (s, d, mem.slice_to_bytes(m.bucket_count), size_of(u16)) do return fail(m)
    if s, d, ok = next_sec(file_data, &hdr, &cursor, &sec_idx); !ok || !load_i32_delta_bytesplit(s, d, m.bucket_items[:])                             do return fail(m)

    acc: i32 = 0
    for i in 0 ..< L3_COUNT {
        m.bucket_start[i] = acc
        acc += i32(m.bucket_count[i])
    }

    geo_state_load(m, seed, save_dir)
    return true
}

geo_state_save :: proc(m: ^Planet_Geo_Map, seed: i32, save_dir: string) -> bool {
    if m == nil || len(m.feat_states) == 0 do return true

    raw_len := len(m.feat_states)
    bound   := zlib.compressBound(zlib.uLong(raw_len))
    comp    := make([]u8, bound, context.temp_allocator)
    clen    := bound
    if zlib.compress(raw_data(comp), &clen, raw_data(m.feat_states[:]), zlib.uLong(raw_len)) != 0 {
        return false
    }

    hdr := Geo_State_Header{
        magic             = GEO_STATE_MAGIC,
        version           = GEO_STATE_VERSION,
        seed              = seed,
        feature_count     = u32(raw_len),
        uncompressed_size = u32(raw_len),
        compressed_size   = u32(clen),
    }

    file_bytes := make([]u8, size_of(Geo_State_Header) + int(clen), context.temp_allocator)
    (^Geo_State_Header)(raw_data(file_bytes))^ = hdr
    copy(file_bytes[size_of(Geo_State_Header):], comp[:int(clen)])
    return os.write_entire_file(geo_state_file_path(save_dir), file_bytes) == nil
}

geo_state_load :: proc(m: ^Planet_Geo_Map, seed: i32, save_dir: string) -> bool {
    if m == nil do return false
    path := geo_state_file_path(save_dir)
    if !os.exists(path) do return false

    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil || len(data) < size_of(Geo_State_Header) do return false

    hdr := (^Geo_State_Header)(raw_data(data))^
    if hdr.magic != GEO_STATE_MAGIC || hdr.version != GEO_STATE_VERSION ||
    hdr.seed != seed || int(hdr.feature_count) != len(m.feat_states) ||
    int(hdr.uncompressed_size) != len(m.feat_states) ||
    len(data) < size_of(Geo_State_Header) + int(hdr.compressed_size) {
        return false
    }

    ulen := zlib.uLong(hdr.uncompressed_size)
    res := zlib.uncompress(raw_data(m.feat_states[:]), &ulen, raw_data(data[size_of(Geo_State_Header):]), zlib.uLong(hdr.compressed_size))
    return res == 0 && u32(ulen) == hdr.uncompressed_size
}