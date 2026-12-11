package world

import ck "../chunk"
import ct "../contracts"
import gen "chunk_generation"

cascade_chunk_heights :: proc{
    cascade_chunk_heights_face,
    cascade_chunk_heights_default,
}

cascade_chunk_heights_face :: #force_inline proc(c: ^Height_Cascade, face: Cube_Face, cx, cz: i64, out: ^[ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32) {
    gen.cascade_chunk_heights(c, face, cx, cz, out)
}

cascade_chunk_heights_default :: #force_inline proc(c: ^Height_Cascade, cx, cz: i64, out: ^[ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32) {
    gen.cascade_chunk_heights(c, .Pos_Z, cx, cz, out)
}

world_gen_chunk :: #force_inline proc(hdr: ^ck.Chunk_Header, params: ^WorldGenParams) {
    gen.world_gen_chunk(hdr, params)
}

@(private = "file")
tag_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

// 4D-проверка твёрдости блока с прозрачным переходом через рёбра граней и 4D-листы углов кубосферы
solid_at :: proc "contextless" (
store: ^ck.Chunk_Store,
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

    coord := ck.Chunk_Coord{cx, cy, cz, cw}

    hdr: ^ck.Chunk_Header
    if cache != nil {
        if cache.valid && cache.coord == coord {
            hdr = cache.hdr
        } else {
            hdr = ck.chunk_find(store, coord)
            cache.coord = coord
            cache.hdr   = hdr
            cache.valid = true
        }
    } else {
        hdr = ck.chunk_find(store, coord)
    }

    if hdr == nil do return true

    blk := ck.chunk_get_block(hdr, int(w.x & CHUNK_MASK), int(by & CHUNK_MASK), int(w.z & CHUNK_MASK))
    if blk == 0 do return false
    if int(blk) < len(view.hot) {
        return tag_has(view.hot[blk].tags, view.core_tags.solid)
    }
    return true
}

// Клиентская выборка твёрдости в плоской декартовой системе (lx, by, lz) относительно якоря Client_Frame_4D
client_solid_at :: proc "contextless" (
store: ^ck.Chunk_Store,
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
store: ^ck.Chunk_Store,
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