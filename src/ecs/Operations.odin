package ecs

import ct "../contracts"

entity_index :: #force_inline proc "contextless" (w: ^World, e: Entity) -> (idx: u32, ok: bool) {
    if w == nil || e == ct.INVALID_ENTITY do return 0, false
    found_idx, found := w.sparse[e]
    return found_idx, found
}

entity_count :: #force_inline proc "contextless" (w: ^World) -> int {
    if w == nil do return 0
    return len(w.dense)
}

soul_count :: #force_inline proc "contextless" (w: ^World) -> int {
    if w == nil do return 0
    return len(w.souls.dense)
}

get_entity_position :: proc "contextless" (w: ^World, e: Entity) -> (ct.Quant_Pos, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    p := w.positions[idx]
    return {p.x, p.y, p.z, p.w}, true
}

get_entity_velocity :: proc "contextless" (w: ^World, e: Entity) -> ([4]f64, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    v := w.velocities[idx]
    return {v.x, v.y, v.z, v.w}, true
}

get_entity_aabb :: proc "contextless" (w: ^World, e: Entity) -> ([4]i64, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    bb := w.aabbs[idx]
    return {bb.x, bb.y, bb.z, bb.w}, true
}

get_entity_phys_flags :: proc "contextless" (w: ^World, e: Entity) -> (u32, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return 0, false
    return w.phys_flags[idx].v, true
}

get_entity_kind_mask :: proc "contextless" (w: ^World, e: Entity) -> (ct.Entity_Kind_Mask, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    return transmute(ct.Entity_Kind_Mask)w.kind_masks[idx].v, true
}

get_entity_stats :: proc "contextless" (w: ^World, e: Entity) -> (Entity_Stats, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    st := w.stats[idx]
    return Entity_Stats{
        hp          = st.hp,
        max_hp      = st.max_hp,
        stamina     = st.stamina,
        max_stamina = st.max_stamina,
        hunger      = st.hunger,
        max_hunger  = st.max_hunger,
        oxygen      = st.oxygen,
        max_oxygen  = st.max_oxygen,
        level       = st.level,
        xp          = st.xp,
    }, true
}

get_entity_materia :: proc "contextless" (w: ^World, e: Entity) -> (ct.Materia_Vec, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    mc := w.materias[idx]
    return ct.Materia_Vec{
        mass         = mc.mass,
        density      = mc.density,
        rigidity     = mc.rigidity,
        elasticity   = mc.elasticity,
        form_factor  = mc.form_factor,
        mana_conduct = mc.mana_conduct,
    }, true
}

get_entity_soma :: proc "contextless" (w: ^World, e: Entity) -> (s: ct.Soma_Summary, soul_id: ct.Soul_Id, ok: bool) {
    idx, found := entity_index(w, e)
    if !found do return {}, ct.INVALID_SOUL, false
    sc   := w.somas[idx]
    mc   := w.materias[idx]
    mass := mc.mass
    s = ct.Soma_Summary{
        mass          = mass,
        volume        = mass / max(f32(0.01), mc.density),
        avg_rigidity  = sc.avg_rigidity,
        avg_mana_cond = sc.avg_mana_cond,
        vital_sum     = sc.vital_sum,
        manip_sum     = sc.manip_sum,
        loco_sum      = sc.loco_sum,
        perc_sum      = sc.perc_sum,
        neural_cost   = sc.cost,
        hands         = sc.hands,
    }
    return s, sc.soul_id, true
}

get_entity_soul_id :: proc "contextless" (w: ^World, e: Entity) -> (ct.Soul_Id, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return ct.INVALID_SOUL, false
    return w.somas[idx].soul_id, true
}

get_entity_morphology :: proc "contextless" (w: ^World, e: Entity) -> (^ct.Morphology_component, bool) {
    idx, ok := entity_index(w, e)
    if !ok || int(idx) >= len(w.morphologies) do return nil, false
    return &w.morphologies[idx], true
}

get_soul :: proc "contextless" (w: ^World, id: ct.Soul_Id) -> (^ct.Soul_Record, bool) {
    if w == nil || id == ct.INVALID_SOUL do return nil, false
    idx, ok := w.souls.sparse[id]
    if !ok do return nil, false
    return &w.souls.dense[idx], true
}

get_soul_anima :: proc "contextless" (w: ^World, id: ct.Soul_Id) -> (^ct.Anima_Vec, bool) {
    sr, ok := get_soul(w, id)
    if !ok do return nil, false
    return &sr.anima, true
}