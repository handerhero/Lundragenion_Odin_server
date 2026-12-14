package core

import ct "../contracts"

// =============================================================================
// [Core :: Operations] — чистые операции над типами из Contracts (0 аллокаций).
// Правило размещения: логика с |S(f)| = 0 веток, нужная >= 2 веткам (п. 5.4/5.5).
// Здесь нет состояния и нет импортов веток; ветки импортируют только Contracts и Core.
// =============================================================================

// --- Теги ---
tag_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

// --- Чанки: чтение и адресация блоков (хранилище и мутации аллокаций — в ветке chunk) ---
@(private)
morton_split_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x3ff
    x = (x | (x << 16)) & 0x030000ff
    x = (x | (x <<  8)) & 0x0300f00f
    x = (x | (x <<  4)) & 0x030c30c3
    x = (x | (x <<  2)) & 0x09249249
    return x
}

@(private)
morton_compact_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x09249249
    x = (x | (x >>  2)) & 0x030c30c3
    x = (x | (x >>  4)) & 0x0300f00f
    x = (x | (x >>  8)) & 0x030000ff
    x = (x | (x >> 16)) & 0x000003ff
    return x
}

morton_encode_3d :: #force_inline proc "contextless" (x, y, z: u32) -> u32 {
    return (morton_split_3d(z) << 2) |
    (morton_split_3d(y) << 1) |
    morton_split_3d(x)
}

morton_decode_3d :: #force_inline proc "contextless" (code: u32) -> (x, y, z: u32) {
    x = morton_compact_3d(code)
    y = morton_compact_3d(code >> 1)
    z = morton_compact_3d(code >> 2)
    return
}

@(private)
tile_slot_of :: #force_inline proc "contextless" (lx, ly, lz: int) -> (slot: u32, block_local: int) {
    slot = morton_encode_3d(u32(lx >> 2), u32(ly >> 2), u32(lz >> 2))
    block_local = (lx & 3) + (ly & 3) * ct.TILE_EDGE + (lz & 3) * ct.TILE_EDGE * ct.TILE_EDGE
    return
}

chunk_store_count :: #force_inline proc "contextless" (store: ^ct.Chunk_Store) -> int {
    return len(store.lookup)
}

chunk_find :: #force_inline proc "contextless" (store: ^ct.Chunk_Store, coord: ct.Chunk_Coord) -> ^ct.Chunk_Header {
    hdr, ok := store.lookup[coord]
    return hdr if ok else nil
}

chunk_get_block :: #force_inline proc "contextless" (hdr: ^ct.Chunk_Header, lx, ly, lz: int) -> ct.Block {
    slot, block_local := tile_slot_of(lx, ly, lz)
    return hdr.tiles[slot].blocks[block_local]
}

chunk_set_block :: #force_inline proc "contextless" (hdr: ^ct.Chunk_Header, lx, ly, lz: int, value: ct.Block) {
    slot, block_local := tile_slot_of(lx, ly, lz)
    hdr.tiles[slot].blocks[block_local] = value
    hdr.version += 1
    hdr.flags   |= ct.CHUNK_FLAG_DIRTY
}

@(private = "file")
chunk_floor_div :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    q := a / b
    if a % b != 0 && ((a < 0) != (b < 0)) do q -= 1
    return q
}

@(private = "file")
chunk_floor_mod :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    r := a % b
    if r != 0 && ((a < 0) != (b < 0)) do r += b
    return r
}

world_get_block :: proc "contextless" (store: ^ct.Chunk_Store, wx, wy, wz: i64) -> ct.Block {
    cx := i32(chunk_floor_div(wx, ct.CHUNK_EDGE))
    cy := i32(chunk_floor_div(wy, ct.CHUNK_EDGE))
    cz := i32(chunk_floor_div(wz, ct.CHUNK_EDGE))

    lx := int(chunk_floor_mod(wx, ct.CHUNK_EDGE))
    ly := int(chunk_floor_mod(wy, ct.CHUNK_EDGE))
    lz := int(chunk_floor_mod(wz, ct.CHUNK_EDGE))

    hdr := chunk_find(store, {cx, cy, cz, 0})
    if hdr == nil do return 0
    return chunk_get_block(hdr, lx, ly, lz)
}

// --- ECS: индексы и доступ к компонентам по Entity (создание/удаление — в ветке ecs) ---
entity_index :: #force_inline proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (idx: u32, ok: bool) {
    if w == nil || e == ct.INVALID_ENTITY do return 0, false
    found_idx, found := w.sparse[e]
    return found_idx, found
}

entity_count :: #force_inline proc "contextless" (w: ^ct.Ecs_World) -> int {
    if w == nil do return 0
    return len(w.dense)
}

soul_count :: #force_inline proc "contextless" (w: ^ct.Ecs_World) -> int {
    if w == nil do return 0
    return len(w.souls.dense)
}

get_entity_position :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (ct.Quant_Pos, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    p := w.positions[idx]
    return {p.x, p.y, p.z, p.w}, true
}

get_entity_velocity :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> ([4]f64, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    v := w.velocities[idx]
    return {v.x, v.y, v.z, v.w}, true
}

get_entity_aabb :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> ([4]i64, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    bb := w.aabbs[idx]
    return {bb.x, bb.y, bb.z, bb.w}, true
}

get_entity_phys_flags :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (u32, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return 0, false
    return w.phys_flags[idx].v, true
}

get_entity_kind_mask :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (ct.Entity_Kind_Mask, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    return transmute(ct.Entity_Kind_Mask)w.kind_masks[idx].v, true
}

get_entity_stats :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (ct.Entity_Stats, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return {}, false
    st := w.stats[idx]
    return ct.Entity_Stats{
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

get_entity_materia :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (ct.Materia_Vec, bool) {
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

get_entity_soma :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (s: ct.Soma_Summary, soul_id: ct.Soul_Id, ok: bool) {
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

get_entity_soul_id :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (ct.Soul_Id, bool) {
    idx, ok := entity_index(w, e)
    if !ok do return ct.INVALID_SOUL, false
    return w.somas[idx].soul_id, true
}

get_entity_morphology :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity) -> (^ct.Morphology_component, bool) {
    idx, ok := entity_index(w, e)
    if !ok || int(idx) >= len(w.morphologies) do return nil, false
    return &w.morphologies[idx], true
}

get_soul :: proc "contextless" (w: ^ct.Ecs_World, id: ct.Soul_Id) -> (^ct.Soul_Record, bool) {
    if w == nil || id == ct.INVALID_SOUL do return nil, false
    idx, ok := w.souls.sparse[id]
    if !ok do return nil, false
    return &w.souls.dense[idx], true
}

get_soul_anima :: proc "contextless" (w: ^ct.Ecs_World, id: ct.Soul_Id) -> (^ct.Anima_Vec, bool) {
    sr, ok := get_soul(w, id)
    if !ok do return nil, false
    return &sr.anima, true
}

set_entity_position :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, pos: ct.Quant_Pos) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.positions[idx] = ct.Position_component{pos[0], pos[1], pos[2], pos[3]}
    return true
}

set_entity_velocity :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, vel: [4]f64) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.velocities[idx] = ct.Velocity_component{vel[0], vel[1], vel[2], vel[3]}
    return true
}

set_entity_aabb :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, size: [4]i64) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.aabbs[idx] = ct.AABB_component{size[0], size[1], size[2], size[3]}
    return true
}

set_entity_phys_flags :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, flags: u32) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.phys_flags[idx].v = flags
    return true
}

set_entity_kind_mask :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, mask: ct.Entity_Kind_Mask) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.kind_masks[idx].v = transmute(u32)mask
    return true
}

set_entity_stats :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, s: ct.Entity_Stats) -> bool {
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

set_entity_materia :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, m: ct.Materia_Vec) -> bool {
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

set_entity_soma_summary :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, s: ct.Soma_Summary) -> bool {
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

set_entity_soul_id :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, soul_id: ct.Soul_Id) -> bool {
    idx, ok := entity_index(w, e)
    if !ok do return false
    w.somas[idx].soul_id = soul_id
    return true
}

set_entity_morphology :: proc "contextless" (w: ^ct.Ecs_World, e: ct.Entity, m: ct.Morphology_component) -> bool {
    idx, ok := entity_index(w, e)
    if !ok || int(idx) >= len(w.morphologies) do return false
    w.morphologies[idx] = m
    return true
}

// --- Строки (ранее дублировались в registers и корне) ---
op_str_trim_ascii :: proc "contextless" (s: string) -> string {
    start := 0
    end := len(s)
    for start < end {
        c := s[start]
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
            start += 1
        } else {
            break
        }
    }
    for end > start {
        c := s[end - 1]
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
            end -= 1
        } else {
            break
        }
    }
    return s[start:end]
}

op_str_less :: proc "contextless" (a, b: string) -> bool {
    n := min(len(a), len(b))
    for i in 0..<n {
        if a[i] != b[i] do return a[i] < b[i]
    }
    return len(a) < len(b)
}

op_sort_strings :: proc "contextless" (items: []string) {
// Детерминированная сортировка вставками (0 аллокаций, быстрая на файлах и ключах)
    for i in 1..<len(items) {
        key := items[i]
        j := i - 1
        for j >= 0 && op_str_less(key, items[j]) {
            items[j + 1] = items[j]
            j -= 1
        }
        items[j + 1] = key
    }
}
