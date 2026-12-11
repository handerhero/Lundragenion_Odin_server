package physics

import "core:math"
import ck "../chunk"
import ct "../contracts"
import "../ecs"

Chunk_Cache :: struct {
    valid: bool,
    coord: ct.Chunk_Coord,
    hdr:   ^ck.Chunk_Header,
}

@(private = "file")
tag_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

solid_at_view :: proc "contextless" (
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
bx, by, bz, bw: i64,
cache: ^Chunk_Cache = nil,
) -> bool {
    _ = bw
    cx := i32(bx >> ct.CHUNK_SHIFT)
    cy := i32(by >> ct.CHUNK_SHIFT)
    cz := i32(bz >> ct.CHUNK_SHIFT)

    if cy < ct.WORLD_MIN_CHUNK_Y do return true
    if cy > ct.WORLD_MAX_CHUNK_Y do return false

    coord := ck.Chunk_Coord{cx, cy, cz, 0}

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

    blk := ck.chunk_get_block(hdr, int(bx & ct.CHUNK_MASK), int(by & ct.CHUNK_MASK), int(bz & ct.CHUNK_MASK))
    if blk == 0 do return false
    if int(blk) < len(view.hot) {
        return tag_has(view.hot[blk].tags, view.core_tags.solid)
    }
    return true
}

quants_overlaps_solid :: proc "contextless" (
pos: ct.Quant_Pos,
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

    min_bx := min_qx >> ct.QUANT_SHIFT
    max_bx := max_qx >> ct.QUANT_SHIFT
    min_by := min_qy >> ct.QUANT_SHIFT
    max_by := max_qy >> ct.QUANT_SHIFT
    min_bz := min_qz >> ct.QUANT_SHIFT
    max_bz := max_qz >> ct.QUANT_SHIFT
    min_bw := min_qw >> ct.QUANT_SHIFT
    max_bw := max_qw >> ct.QUANT_SHIFT

    local_cache: Chunk_Cache
    c := cache if cache != nil else &local_cache

    for bw in min_bw ..= max_bw {
        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                for by in min_by ..= max_by {
                    if solid_at_view(store, view, bx, by, bz, bw, c) do return true
                }
            }
        }
    }
    return false
}

get_entity_position :: proc "contextless" (w: ^ecs.World, e: ct.Entity) -> (ct.Quant_Pos, bool) {
    blk, lane, ok := ecs.entity_lane(w, e)
    if !ok do return {}, false
    return {
        w.positions[blk].x[lane],
        w.positions[blk].y[lane],
        w.positions[blk].z[lane],
        w.positions[blk].w[lane],
    }, true
}

set_entity_position :: proc "contextless" (w: ^ecs.World, e: ct.Entity, q: ct.Quant_Pos) -> bool {
    blk, lane, ok := ecs.entity_lane(w, e)
    if !ok do return false
    w.positions[blk].x[lane] = q[0]
    w.positions[blk].y[lane] = q[1]
    w.positions[blk].z[lane] = q[2]
    w.positions[blk].w[lane] = q[3]
    return true
}

body_overlaps_solid :: #force_inline proc "contextless" (
b: ^Body,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
) -> bool {
    return quants_overlaps_solid(b.pos, {b.size.x, b.size.y, b.size.z, b.size.w}, store, view, cache, SKIN)
}

body_step :: proc "contextless" (
b: ^Body,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
dt: f64,
cache: ^Chunk_Cache = nil,
) {
    if (b.flags & FLAG_IS_STATIC) != 0 do return

    b.vel[1] = max(-TERMINAL_VELOCITY, b.vel[1] - GRAVITY * dt)
    if (b.flags & FLAG_ON_GROUND) == 0 {
        drag := math.exp(-AIR_HORIZ_DRAG * dt)
        b.vel[0] *= drag
        b.vel[2] *= drag
    }

    b.pos[3] += i64(math.round(b.vel[3] * dt * f64(ct.QUANTS_PER_BLOCK)))

    if body_overlaps_solid(b, store, view, cache) {
        b.flags |= FLAG_IN_SOLID
        return
    }
    b.flags &= ~u32(FLAG_IN_SOLID)

    move_axis :: proc "contextless" (
    b: ^Body,
    axis: int,
    delta_q: i64,
    store: ^ck.Chunk_Store,
    view: ct.Blocks_Read_View,
    cache: ^Chunk_Cache,
    ) -> bool {
        if delta_q == 0 do return false
        max_step := max(i64(1), i64(f64(ct.QUANTS_PER_BLOCK) * MAX_SUBSTEP))

        rem := delta_q
        for rem != 0 {
            d := clamp(rem, -max_step, max_step)
            rem -= d

            b.pos[axis] += d
            if body_overlaps_solid(b, store, view, cache) {
                b.pos[axis] -= d
                lo: i64 = 0
                hi: i64 = abs(d)
                dir: i64 = 1 if d > 0 else -1
                for lo < hi {
                    mid := (lo + hi + 1) / 2
                    b.pos[axis] += dir * mid
                    hit := body_overlaps_solid(b, store, view, cache)
                    b.pos[axis] -= dir * mid
                    if hit {
                        hi = mid - 1
                    } else {
                        lo = mid
                    }
                }
                b.pos[axis] += dir * lo
                b.vel[axis] = 0
                return true
            }
        }
        return false
    }

    dq := [3]i64{
        i64(math.round(b.vel[0] * dt * f64(ct.QUANTS_PER_BLOCK))),
        i64(math.round(b.vel[1] * dt * f64(ct.QUANTS_PER_BLOCK))),
        i64(math.round(b.vel[2] * dt * f64(ct.QUANTS_PER_BLOCK))),
    }

    _ = move_axis(b, 0, dq[0], store, view, cache)
    _ = move_axis(b, 2, dq[2], store, view, cache)

    hit_y := move_axis(b, 1, dq[1], store, view, cache)
    if hit_y && dq[1] <= 0 {
        b.flags |= FLAG_ON_GROUND
    } else {
        b.pos[1] -= 1
        on_ground := body_overlaps_solid(b, store, view, cache)
        b.pos[1] += 1
        if on_ground {
            b.flags |= FLAG_ON_GROUND
        } else {
            b.flags &= ~u32(FLAG_ON_GROUND)
        }
    }
}

system_step :: proc "contextless" (
w: ^ecs.World,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
dt: f64,
) {
    if w == nil || store == nil do return
    cache: Chunk_Cache
    for i in 0 ..< len(w.dense) {
        blk, lane := i / 4, i % 4
        pos, vel, bb, fl := &w.positions[blk], &w.velocities[blk], &w.aabbs[blk], &w.flags[blk]

        body := Body{
            pos   = {pos.x[lane], pos.y[lane], pos.z[lane], pos.w[lane]},
            vel   = {vel.x[lane], vel.y[lane], vel.z[lane], vel.w[lane]},
            size  = {x = bb.x[lane], y = bb.y[lane], z = bb.z[lane], w = bb.w[lane]},
            flags = fl.v[lane],
        }

        body_step(&body, store, view, dt, &cache)

        pos.x[lane], pos.y[lane], pos.z[lane], pos.w[lane] = body.pos[0], body.pos[1], body.pos[2], body.pos[3]
        vel.x[lane], vel.y[lane], vel.z[lane], vel.w[lane] = body.vel[0], body.vel[1], body.vel[2], body.vel[3]
        fl.v[lane] = body.flags
    }
}