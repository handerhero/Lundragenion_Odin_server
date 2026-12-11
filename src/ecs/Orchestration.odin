package ecs

remove_entity :: proc(w: ^World, e: Entity) {
    if w == nil || e not_in w.sparse do return

    deleted_idx := w.sparse[e]
    last_idx    := u32(len(w.dense)) - 1
    last_entity := w.dense[last_idx]

    swap_tail := deleted_idx != last_idx
    if swap_tail {
        copy_entity_lane(w, last_idx, deleted_idx)
    }
    mem_world_pop_tail(w, e, deleted_idx, last_entity, swap_tail)
}