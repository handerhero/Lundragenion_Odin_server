package ecs

import ct "../contracts"

create_entity :: proc(w: ^World) -> Entity {
    if w == nil do return ct.INVALID_ENTITY

    if Entity(w.next_entity_id) == ct.INVALID_ENTITY {
        w.next_entity_id += 1
    }
    e := Entity(w.next_entity_id)
    w.next_entity_id += 1

    idx := u32(len(w.dense))
    append(&w.dense, e)
    w.sparse[e] = idx
    mem_push_entity_slot(w)

    return e
}

remove_entity :: proc(w: ^World, e: Entity) {
    if w == nil || e == ct.INVALID_ENTITY || e not_in w.sparse do return

    deleted_idx := w.sparse[e]

    // Отвязываем душу, если удаляемое тело было её носителем
    if sid := w.somas[deleted_idx].soul_id; sid != ct.INVALID_SOUL {
        if s_idx, ok := w.souls.sparse[sid]; ok {
            w.souls.dense[s_idx].host_entity    = ct.INVALID_ENTITY
            w.souls.dense[s_idx].is_native_host = false
        }
        w.somas[deleted_idx].soul_id = ct.INVALID_SOUL
    }

    last_idx    := u32(len(w.dense)) - 1
    last_entity := w.dense[last_idx]

    if deleted_idx != last_idx {
        copy_entity_slot(w, last_idx, deleted_idx)
        w.dense[deleted_idx]  = last_entity
        w.sparse[last_entity] = deleted_idx
    }

    delete_key(&w.sparse, e)
    pop(&w.dense)
    mem_pop_entity_slot(w)
}