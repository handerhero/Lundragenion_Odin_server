package world

import ct "../contracts"
import gen "chunk_generation"
import cr "../core"
import geo "planet/geoologial"

cascade_chunk_heights :: proc{
    cascade_chunk_heights_face,
    cascade_chunk_heights_default,
}

cascade_chunk_heights_face :: #force_inline proc(c: ^Height_Cascade, face: Cube_Face, cx, cz: i64, out: ^[ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32) {
    gen.cascade_chunk_heights(c, face, cx, cz, out)
}

cascade_chunk_heights_default :: #force_inline proc(c: ^Height_Cascade, cx, cz: i64, out: ^[ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32) {
    gen.cascade_chunk_heights(c, .Pos_Z, cx, cz, out)
}

world_gen_chunk :: #force_inline proc(hdr: ^ct.Chunk_Header, params: ^WorldGenParams) {
    gen.world_gen_chunk(hdr, params)
}

// 4D-проверка твёрдости блока с прозрачным переходом через рёбра граней и 4D-листы углов кубосферы
solid_at :: proc "contextless" (
store: ^ct.Chunk_Store,
view: ct.Blocks_Read_View,
bx, by, bz, bw: i64,
cache: ^Chunk_Cache = nil,
) -> bool {
    cy := i32(by >> CHUNK_SHIFT)
    if cy < WORLD_MIN_CHUNK_Y do return true
    if cy > WORLD_MAX_CHUNK_Y do return false

    w := cube_wrap_block_4d(bx, bz, bw)
    if !w.ok do return true

    cx := i32(w.x >> CHUNK_SHIFT)
    cz := i32(w.z >> CHUNK_SHIFT)
    cw := i32(w.bw >> CHUNK_SHIFT)

    coord := ct.Chunk_Coord{cx, cy, cz, cw}

    hdr: ^ct.Chunk_Header
    if cache != nil {
        if cache.valid && cache.coord == coord {
            hdr = cache.hdr
        } else {
            hdr = cr.chunk_find(store, coord)
            cache.coord = coord
            cache.hdr   = hdr
            cache.valid = true
        }
    } else {
        hdr = cr.chunk_find(store, coord)
    }

    if hdr == nil do return true

    blk := cr.chunk_get_block(hdr, int(w.x & CHUNK_MASK), int(by & CHUNK_MASK), int(w.z & CHUNK_MASK))
    if blk == 0 do return false
    if int(blk) < len(view.hot) {
        return cr.tag_has(view.hot[blk].tags, view.core_tags.solid)
    }
    return true
}

// Клиентская выборка твёрдости в плоской декартовой системе (lx, by, lz) относительно якоря Client_Frame_4D
client_solid_at :: proc "contextless" (
store: ^ct.Chunk_Store,
view: ct.Blocks_Read_View,
frame: Client_Frame_4D,
lx, by, lz: i64,
cache: ^Chunk_Cache = nil,
) -> bool {
    w := client_local_to_world_4d(frame, lx, lz)
    if !w.ok do return true
    return solid_at(store, view, w.x, by, w.z, w.bw, cache)
}

quants_overlaps_solid :: proc "contextless" (
pos: Quant_Pos,
size: [4]i64,
store: ^ct.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
skin: i64 = 1,
) -> bool {
    if size[0] <= 0 || size[1] <= 0 || size[2] <= 0 || size[3] <= 0 do return false

    half_x := size[0] / 2
    half_z := size[2] / 2
    half_w := size[3] / 2

    min_qx := pos[0] - half_x + skin
    max_qx := pos[0] + (size[0] - half_x) - 1 - skin
    min_qy := pos[1] + skin
    max_qy := pos[1] + size[1] - 1 - skin
    min_qz := pos[2] - half_z + skin
    max_qz := pos[2] + (size[2] - half_z) - 1 - skin
    min_qw := pos[3] - half_w + skin
    max_qw := pos[3] + (size[3] - half_w) - 1 - skin

    if min_qx > max_qx || min_qy > max_qy || min_qz > max_qz || min_qw > max_qw do return false

    min_bx := min_qx >> QUANT_SHIFT
    max_bx := max_qx >> QUANT_SHIFT
    min_by := min_qy >> QUANT_SHIFT
    max_by := max_qy >> QUANT_SHIFT
    min_bz := min_qz >> QUANT_SHIFT
    max_bz := max_qz >> QUANT_SHIFT
    min_bw := min_qw >> QUANT_SHIFT
    max_bw := max_qw >> QUANT_SHIFT

    local_cache: Chunk_Cache
    c := cache if cache != nil else &local_cache

    for bw in min_bw ..= max_bw {
        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                for by in min_by ..= max_by {
                    if solid_at(store, view, bx, by, bz, bw, c) do return true
                }
            }
        }
    }
    return false
}

// ============================================================================
// Исполняемый код, ранее лежавший в Data.odin (слой Data не содержит процедур, п. 2.1)
// ============================================================================

cube_pack_bw :: #force_inline proc "contextless" (face: Cube_Face, w_local: i64 = 0) -> i64 {
    return i64(face) * W_FACE_STRIDE_BLOCKS + w_local
}

cube_unpack_bw :: #force_inline proc "contextless" (bw: i64) -> (face: Cube_Face, w_local: i64) {
    raw_f := geo.octa_floor_div(bw, W_FACE_STRIDE_BLOCKS)
    w_local = bw - raw_f * W_FACE_STRIDE_BLOCKS
    f_idx := ((raw_f % CUBE_FACE_COUNT) + CUBE_FACE_COUNT) % CUBE_FACE_COUNT
    face = Cube_Face(f_idx)
    return
}

cube_pack_cw :: #force_inline proc "contextless" (face: Cube_Face, w_sheet: i32 = 0) -> i32 {
    return i32(face) * W_FACE_STRIDE_CHUNKS + w_sheet
}

cube_unpack_cw :: #force_inline proc "contextless" (cw: i32) -> (face: Cube_Face, w_sheet: i32) {
    raw_f := geo.octa_floor_div(i64(cw), W_FACE_STRIDE_CHUNKS)
    w_sheet = cw - i32(raw_f) * W_FACE_STRIDE_CHUNKS
    f_idx := ((raw_f % CUBE_FACE_COUNT) + CUBE_FACE_COUNT) % CUBE_FACE_COUNT
    face = Cube_Face(f_idx)
    return
}

cube_wrap_block_4d :: proc "contextless" (bx, bz, bw: i64) -> Cube_Wrap_4D {
    face, w_local := cube_unpack_bw(bw)
    w_chunk := i32(geo.octa_floor_div(w_local, ct.CHUNK_EDGE))
    w_in_chunk := w_local - i64(w_chunk) * ct.CHUNK_EDGE
    sh := w_chunk & W_CORNER_SHEETS_MASK

    if bx >= -CUBE_FACE_HALF && bx < CUBE_FACE_HALF && bz >= -CUBE_FACE_HALF && bz < CUBE_FACE_HALF {
        return Cube_Wrap_4D{
            face    = face,
            x       = bx,
            z       = bz,
            bw      = cube_pack_bw(face, w_local),
            w_sheet = sh,
            rot90   = 0,
            ok      = true,
        }
    }

    w := geo.cube_wrap_cell_4d(face, bx, bz, sh, CUBE_FACE_HALF)
    upper_w := w_chunk & ~i32(W_CORNER_SHEETS_MASK)
    new_w_local := i64(upper_w | w.w_sheet) * ct.CHUNK_EDGE + w_in_chunk
    return Cube_Wrap_4D{
        face    = w.face,
        x       = w.x,
        z       = w.z,
        bw      = cube_pack_bw(w.face, new_w_local),
        w_sheet = w.w_sheet,
        rot90   = w.rot90,
        ok      = w.ok,
    }
}

cube_wrap_chunk_4d :: proc "contextless" (cx, cz, cw: i32) -> Cube_Wrap_4D {
    face, w_local_c := cube_unpack_cw(cw)
    sh := w_local_c & W_CORNER_SHEETS_MASK
    w := geo.cube_wrap_cell_4d(face, i64(cx), i64(cz), sh, HALF_CHUNKS)
    upper_w := w_local_c & ~i32(W_CORNER_SHEETS_MASK)
    new_cw := cube_pack_cw(w.face, upper_w | w.w_sheet)
    return Cube_Wrap_4D{
        face    = w.face,
        x       = w.x,
        z       = w.z,
        bw      = i64(new_cw) * ct.CHUNK_EDGE,
        w_sheet = w.w_sheet,
        rot90   = w.rot90,
        ok      = w.ok,
    }
}

cube_wrap_segment :: #force_inline proc "contextless" (face: Cube_Face, sx, sz: i64, w_sheet: i32 = 0) -> Cube_Wrap {
    return geo.cube_wrap_cell_4d(face, sx, sz, w_sheet, HALF_SEGMENTS)
}

// Бесшовный перенос 4D-позиции сущности через рёбра и 4D-листы углов кубосферы
cube_wrap_quant_pos_4d :: proc "contextless" (pos: ^Quant_Pos) -> (face: Cube_Face, rot90: u8, wrapped: bool) {
    bx := pos[0] >> QUANT_SHIFT
    bz := pos[2] >> QUANT_SHIFT
    bw := pos[3] >> QUANT_SHIFT
    face, _ = cube_unpack_bw(bw)

    if bx >= -CUBE_FACE_HALF && bx < CUBE_FACE_HALF && bz >= -CUBE_FACE_HALF && bz < CUBE_FACE_HALF {
        return face, 0, false
    }

    sub_x := pos[0] - (bx << QUANT_SHIFT)
    sub_z := pos[2] - (bz << QUANT_SHIFT)
    sub_w := pos[3] - (bw << QUANT_SHIFT)

    w := cube_wrap_block_4d(bx, bz, bw)
    if !w.ok do return face, 0, false

    // При повороте на rot90*90° нужно повернуть и суб-квантовое смещение внутри блока
    rsx, rsz: i64
    switch w.rot90 & 3 {
    case 0: rsx, rsz = sub_x, sub_z
    case 1: rsx, rsz = (QUANTS_PER_BLOCK - 1) - sub_z, sub_x
    case 2: rsx, rsz = (QUANTS_PER_BLOCK - 1) - sub_x, (QUANTS_PER_BLOCK - 1) - sub_z
    case:   rsx, rsz = sub_z, (QUANTS_PER_BLOCK - 1) - sub_x
    }

    pos[0] = (w.x << QUANT_SHIFT) + rsx
    pos[2] = (w.z << QUANT_SHIFT) + rsz
    pos[3] = (w.bw << QUANT_SHIFT) + sub_w
    return w.face, w.rot90, true
}

// Переводит локальное декартово смещение (dx, dz) относительно якоря клиента в глобальный 4D-блок
client_local_to_world_4d :: #force_inline proc "contextless" (frame: Client_Frame_4D, dx, dz: i64) -> Cube_Wrap_4D {
    rx, rz := geo.cube_rot_vec(dx, dz, frame.rot90)
    bw := cube_pack_bw(frame.face, i64(frame.w_sheet) * ct.CHUNK_EDGE)
    res := cube_wrap_block_4d(frame.origin_x + rx, frame.origin_z + rz, bw)
    res.rot90 = (frame.rot90 + res.rot90) & 3
    return res
}

// Сдвигает якорь клиента при движении на (step_dx, step_dz) по его декартовой плоскости.
// Если шаг переносит через ребро куба — грань и rot90 обновляются незаметно для клиента.
client_advance_frame_4d :: proc "contextless" (frame: ^Client_Frame_4D, step_dx, step_dz: i64) -> (crossed_edge: bool, rot_delta: u8) {
    if step_dx == 0 && step_dz == 0 do return false, 0

    // Последовательный перенос по X, затем по Z сохраняет общий 3D-лист (w_sheet=0) при обходе углов,
    // оставляя 4D-листы для перекрывающегося углового квадранта Q4 и прямого движения по W.
    rx, rz := geo.cube_rot_vec(step_dx, 0, frame.rot90)
    bw := cube_pack_bw(frame.face, i64(frame.w_sheet) * ct.CHUNK_EDGE)
    w1 := cube_wrap_block_4d(frame.origin_x + rx, frame.origin_z + rz, bw)
    if w1.ok {
        if w1.face != frame.face || w1.rot90 != 0 do crossed_edge = true
        frame.face     = w1.face
        frame.origin_x = w1.x
        frame.origin_z = w1.z
        frame.w_sheet  = w1.w_sheet
        frame.rot90    = (frame.rot90 + w1.rot90) & 3
        rot_delta      = (rot_delta + w1.rot90) & 3
    }

    rx2, rz2 := geo.cube_rot_vec(0, step_dz, frame.rot90)
    bw2 := cube_pack_bw(frame.face, i64(frame.w_sheet) * ct.CHUNK_EDGE)
    w2 := cube_wrap_block_4d(frame.origin_x + rx2, frame.origin_z + rz2, bw2)
    if w2.ok {
        if w2.face != frame.face || w2.rot90 != 0 do crossed_edge = true
        frame.face     = w2.face
        frame.origin_x = w2.x
        frame.origin_z = w2.z
        frame.w_sheet  = w2.w_sheet
        frame.rot90    = (frame.rot90 + w2.rot90) & 3
        rot_delta      = (rot_delta + w2.rot90) & 3
    }
    return
}

octa_block_to_chunk   :: #force_inline proc "contextless" (x, z: i64) -> (cx, cz: i64) { return geo.octa_floor_div(x, ct.CHUNK_EDGE), geo.octa_floor_div(z, ct.CHUNK_EDGE) }

octa_block_to_segment :: #force_inline proc "contextless" (x, z: i64) -> (sx, sz: i64) { return geo.octa_floor_div(x, WORLD_SEGMENT_EDGE), geo.octa_floor_div(z, WORLD_SEGMENT_EDGE) }

cube_encode :: #force_inline proc "contextless" (v: Vec3d) -> (face: Cube_Face, px, pz: f64) { return geo.cube_encode(v) }

cube_decode :: #force_inline proc "contextless" (face: Cube_Face, px, pz: f64) -> Vec3d { return geo.cube_decode(face, px, pz) }

climate_temperature :: proc{
    climate_temperature_face,
    climate_temperature_4d,
}

climate_temperature_face :: proc "contextless" (planet: Planet_Data, face: Cube_Face, x, y, z: i64, sea_level: i32 = WORLD_SEA_LEVEL) -> f32 {
    altitude_m := f64(y - i64(sea_level)) * geo.BLOCK_SIZE_METERS
    gp := geo.Geo_Planet_Params{avg_temperature = planet.avg_temperature, water_world = planet.water_world}
    t := geo.climate_sea_level_temperature(gp, face, x, z)
    if altitude_m > 0 do t -= f32(altitude_m * geo.CLIMATE_LAPSE_RATE)
    return max(t, ABSOLUTE_COLD)
}

climate_temperature_4d :: proc "contextless" (planet: Planet_Data, x, y, z, bw: i64, sea_level: i32 = WORLD_SEA_LEVEL) -> f32 {
    w := cube_wrap_block_4d(x, z, bw)
    return climate_temperature_face(planet, w.face, w.x, y, w.z, sea_level)
}

chunk_to_region_coord :: #force_inline proc "contextless" (coord: ct.Chunk_Coord) -> ct.Chunk_Coord {
    return {coord.x >> REGION_SHIFT, coord.y >> REGION_SHIFT, coord.z >> REGION_SHIFT, coord.w >> REGION_SHIFT}
}
