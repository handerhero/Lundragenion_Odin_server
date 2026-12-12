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

@(private = "file")
pos_axis :: #force_inline proc "contextless" (p: ^ct.Position_component, axis: int) -> ^i64 {
    switch axis {
    case 0: return &p.x
    case 1: return &p.y
    case 2: return &p.z
    case 3: return &p.w
    }
    return &p.x
}

@(private = "file")
vel_axis :: #force_inline proc "contextless" (v: ^ct.Velocity_component, axis: int) -> ^f64 {
    switch axis {
    case 0: return &v.x
    case 1: return &v.y
    case 2: return &v.z
    case 3: return &v.w
    }
    return &v.x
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
skin: i64 = SKIN,
) -> bool {
    if store == nil do return false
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

components_overlaps_solid :: #force_inline proc "contextless" (
pos: ct.Position_component,
size: ct.AABB_component,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
) -> bool {
    return quants_overlaps_solid({pos.x, pos.y, pos.z, pos.w}, {size.x, size.y, size.z, size.w}, store, view, cache, SKIN)
}

entity_overlaps_solid :: proc "contextless" (
w: ^ecs.World,
e: ct.Entity,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
) -> (overlaps: bool, ok: bool) {
    idx, found := ecs.entity_index(w, e)
    if !found do return false, false
    return components_overlaps_solid(w.positions[idx], w.aabbs[idx], store, view, cache), true
}

step_components :: proc "contextless" (
pos: ^ct.Position_component,
vel: ^ct.Velocity_component,
size: ct.AABB_component,
flags: ^ct.Phys_Flags_component,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
dt: f64,
cache: ^Chunk_Cache = nil,
) {
    if pos == nil || vel == nil || flags == nil || store == nil || dt <= 0 do return
    if (flags.v & FLAG_IS_STATIC) != 0 do return
    if size.x <= 0 || size.y <= 0 || size.z <= 0 || size.w <= 0 do return

    if components_overlaps_solid(pos^, size, store, view, cache) {
        flags.v |= FLAG_IN_SOLID
        flags.v &= ~u32(FLAG_ON_GROUND)
        return
    }
    flags.v &= ~u32(FLAG_IN_SOLID)

    vel.y = max(-TERMINAL_VELOCITY, vel.y - GRAVITY * dt)
    if (flags.v & FLAG_ON_GROUND) == 0 {
        drag := math.exp(-AIR_HORIZ_DRAG * dt)
        vel.x *= drag
        vel.z *= drag
    }

    move_axis :: proc "contextless" (
    pos: ^ct.Position_component,
    vel: ^ct.Velocity_component,
    size: ct.AABB_component,
    axis: int,
    delta_q: i64,
    store: ^ck.Chunk_Store,
    view: ct.Blocks_Read_View,
    cache: ^Chunk_Cache,
    ) -> bool {
        if delta_q == 0 do return false
        max_step := max(i64(1), i64(f64(ct.QUANTS_PER_BLOCK) * MAX_SUBSTEP))
        p_ax := pos_axis(pos, axis)
        v_ax := vel_axis(vel, axis)

        rem := delta_q
        for rem != 0 {
            d := clamp(rem, -max_step, max_step)
            rem -= d

            p_ax^ += d
            if components_overlaps_solid(pos^, size, store, view, cache) {
                p_ax^ -= d
                lo: i64 = 0
                hi: i64 = abs(d)
                dir: i64 = 1 if d > 0 else -1
                for lo < hi {
                    mid := (lo + hi + 1) / 2
                    p_ax^ += dir * mid
                    hit := components_overlaps_solid(pos^, size, store, view, cache)
                    p_ax^ -= dir * mid
                    if hit {
                        hi = mid - 1
                    } else {
                        lo = mid
                    }
                }
                p_ax^ += dir * lo
                v_ax^ = 0
                return true
            }
        }
        return false
    }

    dq := [4]i64{
        i64(math.round(vel.x * dt * f64(ct.QUANTS_PER_BLOCK))),
        i64(math.round(vel.y * dt * f64(ct.QUANTS_PER_BLOCK))),
        i64(math.round(vel.z * dt * f64(ct.QUANTS_PER_BLOCK))),
        i64(math.round(vel.w * dt * f64(ct.QUANTS_PER_BLOCK))),
    }

    _ = move_axis(pos, vel, size, 0, dq[0], store, view, cache)
    _ = move_axis(pos, vel, size, 2, dq[2], store, view, cache)
    _ = move_axis(pos, vel, size, 3, dq[3], store, view, cache)

    hit_y := move_axis(pos, vel, size, 1, dq[1], store, view, cache)
    if hit_y && dq[1] <= 0 {
        flags.v |= FLAG_ON_GROUND
    } else if vel.y > 0 {
        flags.v &= ~u32(FLAG_ON_GROUND)
    } else {
        probe_dist := i64(SKIN + 1)
        pos.y -= probe_dist
        on_ground := components_overlaps_solid(pos^, size, store, view, cache)
        pos.y += probe_dist
        if on_ground {
            flags.v |= FLAG_ON_GROUND
        } else {
            flags.v &= ~u32(FLAG_ON_GROUND)
        }
    }
}

step_entity :: proc "contextless" (
w: ^ecs.World,
e: ct.Entity,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
dt: f64,
cache: ^Chunk_Cache = nil,
) -> bool {
    idx, ok := ecs.entity_index(w, e)
    if !ok do return false
    step_components(
    &w.positions[idx],
    &w.velocities[idx],
    w.aabbs[idx],
    &w.phys_flags[idx],
    store,
    view,
    dt,
    cache,
    )
    return true
}

system_step :: proc "contextless" (
w: ^ecs.World,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
dt: f64,
) {
    if w == nil || store == nil || dt <= 0 do return
    cache: Chunk_Cache
    for i in 0 ..< len(w.dense) {
        step_components(
        &w.positions[i],
        &w.velocities[i],
        w.aabbs[i],
        &w.phys_flags[i],
        store,
        view,
        dt,
        &cache,
        )
    }
}

is_components_grounded :: proc "contextless" (
pos: ct.Position_component,
size: ct.AABB_component,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
) -> bool {
    probe := pos
    probe.y -= max(i64(SKIN + 1), ct.QUANTS_PER_BLOCK / 12)
    return components_overlaps_solid(probe, size, store, view, cache)
}

is_entity_grounded :: proc "contextless" (
w: ^ecs.World,
e: ct.Entity,
store: ^ck.Chunk_Store,
view: ct.Blocks_Read_View,
cache: ^Chunk_Cache = nil,
) -> (grounded: bool, ok: bool) {
    idx, found := ecs.entity_index(w, e)
    if !found do return false, false
    return is_components_grounded(w.positions[idx], w.aabbs[idx], store, view, cache), true
}

get_entity_position :: proc "contextless" (w: ^ecs.World, e: ct.Entity) -> (ct.Quant_Pos, bool) {
    return ecs.get_entity_position(w, e)
}

set_entity_position :: proc "contextless" (w: ^ecs.World, e: ct.Entity, q: ct.Quant_Pos) -> bool {
    return ecs.set_entity_position(w, e, q)
}

aabb_to_4d :: #force_inline proc "contextless" (s: ct.AABB_component) -> [4]i64 {
    return {s.x, s.y, s.z, s.w}
}