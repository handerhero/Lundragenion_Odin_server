package physics

import "core:math"
import ct "../contracts"
import "../ecs"

spawn_body :: proc(w: ^ecs.World, pos: ct.Quant_Pos, size: [4]f64) -> ct.Entity {
    e := ecs.create_entity(w)
    blk, lane, ok := ecs.entity_lane(w, e)
    if !ok do return ct.Entity(e)

    w.positions[blk].x[lane] = pos[0]
    w.positions[blk].y[lane] = pos[1]
    w.positions[blk].z[lane] = pos[2]
    w.positions[blk].w[lane] = pos[3]

    w.aabbs[blk].x[lane] = i64(math.round(size[0] * f64(ct.QUANTS_PER_BLOCK)))
    w.aabbs[blk].y[lane] = i64(math.round(size[1] * f64(ct.QUANTS_PER_BLOCK)))
    w.aabbs[blk].z[lane] = i64(math.round(size[2] * f64(ct.QUANTS_PER_BLOCK)))
    w.aabbs[blk].w[lane] = i64(math.round(size[3] * f64(ct.QUANTS_PER_BLOCK)))
    return ct.Entity(e)
}

spawn_human :: proc(w: ^ecs.World, pos: ct.Quant_Pos) -> ct.Entity {
    e := ecs.create_entity(w)
    blk, lane, ok := ecs.entity_lane(w, e)
    if !ok do return ct.Entity(e)

    w.positions[blk].x[lane] = pos[0]
    w.positions[blk].y[lane] = pos[1]
    w.positions[blk].z[lane] = pos[2]
    w.positions[blk].w[lane] = pos[3]

    w.aabbs[blk].x[lane] = Human_aabb.x
    w.aabbs[blk].y[lane] = Human_aabb.y
    w.aabbs[blk].z[lane] = Human_aabb.z
    w.aabbs[blk].w[lane] = Human_aabb.w
    return ct.Entity(e)
}

despawn_body :: proc(w: ^ecs.World, e: ct.Entity) {
    if w == nil do return
    ecs.remove_entity(w, ecs.Entity(e))
}