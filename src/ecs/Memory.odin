package ecs

import ct "../contracts"

world_init :: proc(w: ^World) {
    if w == nil do return
    world_destroy(w)
    w.dense        = make([dynamic]Entity)
    w.sparse       = make(map[Entity]u32)
    w.positions    = make([dynamic]ct.Position_component)
    w.velocities   = make([dynamic]ct.Velocity_component)
    w.aabbs        = make([dynamic]ct.AABB_component)
    w.phys_flags   = make([dynamic]ct.Phys_Flags_component)
    w.kind_masks   = make([dynamic]ct.Kind_Mask_component)
    w.stats        = make([dynamic]ct.Stats_component)
    w.materias     = make([dynamic]ct.Materia_component)
    w.somas        = make([dynamic]ct.Soma_component)
    w.morphologies = make([dynamic]ct.Morphology_component)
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
    delete(w.phys_flags)
    delete(w.kind_masks)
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
    clear(&w.phys_flags)
    clear(&w.kind_masks)
    clear(&w.stats)
    clear(&w.materias)
    clear(&w.somas)
    clear(&w.morphologies)
    clear(&w.souls.dense)
    clear(&w.souls.sparse)
    w.next_entity_id     = 0
    w.souls.next_soul_id = 0
}

@(private = "package")
mem_push_entity_slot :: proc(w: ^World) {
    append(&w.positions, ct.Position_component{})
    append(&w.velocities, ct.Velocity_component{})
    append(&w.aabbs, ct.AABB_component{})
    append(&w.phys_flags, ct.Phys_Flags_component{})
    append(&w.kind_masks, ct.Kind_Mask_component{})
    append(&w.stats, ct.Stats_component{})
    append(&w.materias, ct.Materia_component{})
    append(&w.somas, ct.Soma_component{soul_id = ct.INVALID_SOUL})
    append(&w.morphologies, ct.Morphology_component{})
}

@(private = "package")
mem_pop_entity_slot :: proc(w: ^World) {
    pop(&w.positions)
    pop(&w.velocities)
    pop(&w.aabbs)
    pop(&w.phys_flags)
    pop(&w.kind_masks)
    pop(&w.stats)
    pop(&w.materias)
    pop(&w.somas)
    pop(&w.morphologies)
}

@(private = "package")
copy_entity_slot :: proc "contextless" (w: ^World, src_idx, dst_idx: u32) {
    w.positions[dst_idx]    = w.positions[src_idx]
    w.velocities[dst_idx]   = w.velocities[src_idx]
    w.aabbs[dst_idx]        = w.aabbs[src_idx]
    w.phys_flags[dst_idx]   = w.phys_flags[src_idx]
    w.kind_masks[dst_idx]   = w.kind_masks[src_idx]
    w.stats[dst_idx]        = w.stats[src_idx]
    w.materias[dst_idx]     = w.materias[src_idx]
    w.somas[dst_idx]        = w.somas[src_idx]
    w.morphologies[dst_idx] = w.morphologies[src_idx]
}

set_entity_position :: proc "contextless" (w: ^World, e: Entity, pos: ct.Quant_Pos) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.positions[idx] = ct.Position_component{pos[0], pos[1], pos[2], pos[3]}
    return true
}

set_entity_velocity :: proc "contextless" (w: ^World, e: Entity, vel: [4]f64) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.velocities[idx] = ct.Velocity_component{vel[0], vel[1], vel[2], vel[3]}
    return true
}

set_entity_aabb :: proc "contextless" (w: ^World, e: Entity, size: [4]i64) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.aabbs[idx] = ct.AABB_component{size[0], size[1], size[2], size[3]}
    return true
}

set_entity_phys_flags :: proc "contextless" (w: ^World, e: Entity, flags: u32) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.phys_flags[idx].v = flags
    return true
}

set_entity_kind_mask :: proc "contextless" (w: ^World, e: Entity, mask: ct.Entity_Kind_Mask) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.kind_masks[idx].v = transmute(u32)mask
    return true
}

set_entity_stats :: proc "contextless" (w: ^World, e: Entity, s: Entity_Stats) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.stats[idx] = ct.Stats_component{
        hp          = s.hp,
        max_hp      = s.max_hp,
        stamina     = s.stamina,
        max_stamina = s.max_stamina,
        hunger      = s.hunger,
        max_hunger  = s.max_hunger,
        oxygen      = s.oxygen,
        max_oxygen  = s.max_oxygen,
        level       = s.level,
        xp          = s.xp,
    }
    return true
}

set_entity_materia :: proc "contextless" (w: ^World, e: Entity, m: ct.Materia_Vec) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.materias[idx] = ct.Materia_component{
        mass         = m.mass,
        density      = m.density,
        rigidity     = m.rigidity,
        elasticity   = m.elasticity,
        form_factor  = m.form_factor,
        mana_conduct = m.mana_conduct,
    }
    return true
}

set_entity_soma_summary :: proc "contextless" (w: ^World, e: Entity, s: ct.Soma_Summary) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    sc := &w.somas[idx]
    sc.avg_rigidity  = s.avg_rigidity
    sc.avg_mana_cond = s.avg_mana_cond
    sc.vital_sum     = s.vital_sum
    sc.manip_sum     = s.manip_sum
    sc.loco_sum      = s.loco_sum
    sc.perc_sum      = s.perc_sum
    sc.cost          = s.neural_cost
    sc.hands         = s.hands
    return true
}

set_entity_soul_id :: proc "contextless" (w: ^World, e: Entity, soul_id: ct.Soul_Id) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.somas[idx].soul_id = soul_id
    return true
}

set_entity_morphology :: proc "contextless" (w: ^World, e: Entity, m: ct.Morphology_component) -> bool {
    idx, ok := entity_index(w, e)
    if !ok || int(idx) >= len(w.morphologies) do return false
    w.morphologies[idx] = m
    return true
}

create_soul :: proc(w: ^World, anima: ct.Anima_Vec) -> ct.Soul_Id {
    if w == nil do return ct.INVALID_SOUL

    if ct.Soul_Id(w.souls.next_soul_id) == ct.INVALID_SOUL {
        w.souls.next_soul_id += 1
    }
    id := ct.Soul_Id(w.souls.next_soul_id)
    w.souls.next_soul_id += 1

    idx := u32(len(w.souls.dense))
    append(&w.souls.dense, ct.Soul_Record{
        id          = id,
        anima       = anima,
        host_entity = ct.INVALID_ENTITY,
    })
    w.souls.sparse[id] = idx
    return id
}

remove_soul :: proc(w: ^World, id: ct.Soul_Id) {
    if w == nil || id == ct.INVALID_SOUL || id not_in w.souls.sparse do return

    idx := w.souls.sparse[id]

    host := w.souls.dense[idx].host_entity
    if host != ct.INVALID_ENTITY {
        if h_idx, ok := entity_index(w, host); ok {
            if w.somas[h_idx].soul_id == id {
                w.somas[h_idx].soul_id = ct.INVALID_SOUL
            }
        }
    }

    last_idx := u32(len(w.souls.dense)) - 1
    if idx != last_idx {
        last := w.souls.dense[last_idx]
        w.souls.dense[idx]      = last
        w.souls.sparse[last.id] = idx
    }
    delete_key(&w.souls.sparse, id)
    pop(&w.souls.dense)
}