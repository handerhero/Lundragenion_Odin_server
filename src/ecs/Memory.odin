package ecs

import ct "../contracts"

world_init :: proc(w: ^World) {
    if w == nil do return
    world_destroy(w)
    w.dense        = make([dynamic]Entity)
    w.sparse       = make(map[Entity]u32)
    w.positions    = make([dynamic]Position_component)
    w.velocities   = make([dynamic]Velocity_component)
    w.aabbs        = make([dynamic]AABB_component)
    w.flags        = make([dynamic]Flags_component)
    w.stats        = make([dynamic]Stats_component)
    w.materias     = make([dynamic]Materia_component)
    w.somas        = make([dynamic]Soma_component)
    w.morphologies = make([dynamic]Morphology_component)
    w.souls.dense  = make([dynamic]ct.Soul_Record)
    w.souls.sparse = make(map[ct.Soul_Id]u32)
}

world_destroy :: proc(w: ^World) {
    if w == nil do return
    delete(w.dense)
    delete(w.sparse)
    delete(w.positions)
    delete(w.velocities)
    delete(w.aabbs)
    delete(w.flags)
    delete(w.stats)
    delete(w.materias)
    delete(w.somas)
    delete(w.morphologies)
    delete(w.souls.dense)
    delete(w.souls.sparse)
    w^ = {}
}

world_clear :: proc(w: ^World) {
    if w == nil do return
    clear(&w.dense)
    clear(&w.sparse)
    clear(&w.positions)
    clear(&w.velocities)
    clear(&w.aabbs)
    clear(&w.flags)
    clear(&w.stats)
    clear(&w.materias)
    clear(&w.somas)
    clear(&w.morphologies)
    clear(&w.souls.dense)
    clear(&w.souls.sparse)
    w.next_entity_id     = 0
    w.souls.next_soul_id = 0
}

create_entity :: proc(w: ^World) -> Entity {
    e := Entity(w.next_entity_id)
    w.next_entity_id += 1

    dense_idx := u32(len(w.dense))
    append(&w.dense, e)
    w.sparse[e] = dense_idx

    if dense_idx % 4 == 0 {
        append(&w.positions, Position_component{})
        append(&w.velocities, Velocity_component{})
        append(&w.aabbs, AABB_component{})
        append(&w.flags, Flags_component{})
        append(&w.stats, Stats_component{})
        append(&w.materias, Materia_component{})
        append(&w.somas, Soma_component{})
        append(&w.morphologies, Morphology_component{})
    }
    return e
}

mem_world_pop_tail :: proc(w: ^World, e: Entity, deleted_idx: u32, last_entity: Entity, swap_tail: bool) {
    if swap_tail {
        w.dense[deleted_idx] = last_entity
        w.sparse[last_entity] = deleted_idx
    }
    delete_key(&w.sparse, e)
    pop(&w.dense)

    if len(w.dense) % 4 == 0 {
        pop(&w.positions)
        pop(&w.velocities)
        pop(&w.aabbs)
        pop(&w.flags)
        pop(&w.stats)
        pop(&w.materias)
        pop(&w.somas)
        pop(&w.morphologies)
    }
}