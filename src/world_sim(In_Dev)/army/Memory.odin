package army

import "base:runtime"
import "core:math/rand"
import geo "../geo"

army_resolve :: #force_inline proc(aw: ^Army_World, ref: Army_Ref) -> ^Army_Unit {
    if ref.idx == 0xFFFF || int(ref.idx) >= len(aw.units) do return nil
    u := &aw.units[ref.idx]
    if u.alive == ARMY_DEAD || u.gen != ref.gen do return nil
    return u
}

army_total_manpower :: #force_inline proc(u: ^Army_Unit) -> f64 {
    return u.levies + u.regulars + u.knights + u.siege_train + u.mercenaries + u.battle_mages
}

army_world_init :: proc(aw: ^Army_World, num_provs: int, reserve_units := 256, seed := u64(42)) {
    aw.num_provs        = num_provs
    aw.units            = make([dynamic]Army_Unit, 0, reserve_units)
    aw.free_slots       = make([dynamic]u16, 0, 64)
    aw.prov_views       = make([]Army_Prov_View, num_provs)
    aw.prov_sieges      = make([]Siege_State, num_provs)
    aw.prov_impacts     = make([]Army_Prov_Impact, num_provs)

    aw.prov_adj_offset  = make([dynamic]int, num_provs)
    aw.prov_adj_count   = make([dynamic]int, num_provs)
    aw.prov_adj_list    = make([dynamic]u16, 0, num_provs * 6)
    aw.prov_adj_cost    = make([dynamic]f32, 0, num_provs * 6)

    aw.prov_army_buf    = make([dynamic]u16, 0, reserve_units)
    aw.prov_army_offset = make([]int, num_provs)
    aw.prov_army_count  = make([]int, num_provs)

    aw.scratch_supply   = make([]f32, num_provs)
    aw.scratch_parent   = make([]u16, num_provs)
    aw.scratch_queue    = make([dynamic]u16, 0, num_provs)
    aw.events           = make([dynamic]Army_Event, 0, 128)

    for s in 0 ..< geo.MAX_STATES {
        aw.state_rng[s] = runtime.default_random_generator(&aw.state_rng_state[s])
        rand.reset(seed + u64(s + 1) * 104729, aw.state_rng[s])
        aw.inputs[s] = Army_State_Input{pay_ratio = 1.0, magic_mult = 1.0, tech_era = 1.0}
    }
}

army_world_destroy :: proc(aw: ^Army_World) {
    delete(aw.units)
    delete(aw.free_slots)
    delete(aw.prov_views)
    delete(aw.prov_sieges)
    delete(aw.prov_impacts)
    delete(aw.prov_adj_offset)
    delete(aw.prov_adj_count)
    delete(aw.prov_adj_list)
    delete(aw.prov_adj_cost)
    delete(aw.prov_army_buf)
    delete(aw.prov_army_offset)
    delete(aw.prov_army_count)
    delete(aw.scratch_supply)
    delete(aw.scratch_parent)
    delete(aw.scratch_queue)
    delete(aw.events)
}

// Загрузка CSR-графа соседства провинций из геометрии/движка
army_set_prov_graph :: proc(aw: ^Army_World, offsets, counts: []int, neighbors: []u16, edge_costs: []f32 = nil) {
    n := min(aw.num_provs, min(len(offsets), len(counts)))
    for i in 0 ..< n {
        aw.prov_adj_offset[i] = offsets[i]
        aw.prov_adj_count[i]  = counts[i]
    }
    resize(&aw.prov_adj_list, len(neighbors))
    copy(aw.prov_adj_list[:], neighbors)

    resize(&aw.prov_adj_cost, len(neighbors))
    if edge_costs != nil && len(edge_costs) == len(neighbors) {
        copy(aw.prov_adj_cost[:], edge_costs)
    } else {
        for i in 0 ..< len(neighbors) do aw.prov_adj_cost[i] = 1.0
    }
}

army_set_war :: proc(aw: ^Army_World, a, b: u16, at_war: bool) {
    if int(a) >= geo.MAX_STATES || int(b) >= geo.MAX_STATES || a == b do return
    aw.war_matrix[a][b] = at_war
    aw.war_matrix[b][a] = at_war
    if at_war {
        aw.allied_matrix[a][b] = false
        aw.allied_matrix[b][a] = false
    }
}

army_set_allied :: proc(aw: ^Army_World, a, b: u16, allied: bool) {
    if int(a) >= geo.MAX_STATES || int(b) >= geo.MAX_STATES || a == b do return
    aw.allied_matrix[a][b] = allied
    aw.allied_matrix[b][a] = allied
    if allied {
        aw.war_matrix[a][b] = false
        aw.war_matrix[b][a] = false
    }
}

army_spawn :: proc(
aw: ^Army_World,
owner_state, prov_id: u16,
levies, regulars, knights, siege_train, mercenaries, battle_mages: f64,
commander := INVALID_ARMY_ACTOR,
mage := INVALID_ARMY_ACTOR,
is_mercenary := false,
) -> Army_Ref {
    slot: u16
    gen:  u16 = 1
    if len(aw.free_slots) > 0 {
        slot = pop(&aw.free_slots)
        gen  = aw.units[slot].gen + 1
        if gen == 0 do gen = 1
    } else {
        slot = u16(len(aw.units))
        append(&aw.units, Army_Unit{})
    }

    aw.next_id += 1
    u := &aw.units[slot]
    u^ = Army_Unit{
        id                   = aw.next_id,
        gen                  = gen,
        owner_state          = owner_state,
        alive                = ARMY_ALIVE,
        is_mercenary         = is_mercenary,
        prov_id              = prov_id,
        target_prov_id       = prov_id,
        next_hop_prov        = prov_id,
        home_base_prov       = prov_id,
        env_supply           = 1.0,
        order                = .Hold,
        commander            = commander,
        mage_attach          = mage,
        commander_skill      = 1.0,
        commander_charisma   = 0.5,
        mage_skill           = 0.8 if battle_mages > 0.0 else 0.0,
        commander_loyalty    = 50,
        loyalty_to_commander = 45,
        loyalty_to_state     = 20 if is_mercenary else 75,
        supply               = 1.0,
        morale               = 0.88,
        cohesion             = 0.72 if is_mercenary else 0.85,
        fatigue              = 0.0,
        veterancy            = 0.35 if is_mercenary else 0.15,
        levies               = max(0.0, levies),
        regulars             = max(0.0, regulars),
        knights              = max(0.0, knights),
        siege_train          = max(0.0, siege_train),
        mercenaries          = max(0.0, mercenaries),
        battle_mages         = max(0.0, battle_mages),
    }
    return Army_Ref{idx = slot, gen = gen}
}

army_disband :: proc(aw: ^Army_World, ref: Army_Ref) {
    u := army_resolve(aw, ref)
    if u == nil do return
    u.alive = ARMY_DEAD
    append(&aw.free_slots, ref.idx)
}

army_set_order :: proc(aw: ^Army_World, ref: Army_Ref, order: Army_Order, target_prov: u16) {
    u := army_resolve(aw, ref)
    if u == nil do return
    u.order          = order
    u.target_prov_id = target_prov
    if target_prov == u.prov_id {
        u.next_hop_prov  = u.prov_id
        u.march_progress = 0.0
    }
}

// Построение CSR-индекса отрядов по провинциям за O(U + P)
army_rebuild_prov_index :: proc(aw: ^Army_World) {
    for p in 0 ..< aw.num_provs {
        aw.prov_army_count[p]  = 0
        aw.prov_army_offset[p] = 0
    }
    for &u in aw.units {
        if u.alive != ARMY_DEAD && int(u.prov_id) < aw.num_provs {
            aw.prov_army_count[u.prov_id] += 1
        }
    }
    tot := 0
    for p in 0 ..< aw.num_provs {
        aw.prov_army_offset[p] = tot
        tot += aw.prov_army_count[p]
        aw.prov_army_count[p]  = 0
    }
    resize(&aw.prov_army_buf, tot)
    for i in 0 ..< len(aw.units) {
        u := &aw.units[i]
        if u.alive == ARMY_DEAD || int(u.prov_id) >= aw.num_provs do continue
        p   := int(u.prov_id)
        pos := aw.prov_army_offset[p] + aw.prov_army_count[p]
        aw.prov_army_buf[pos] = u16(i)
        aw.prov_army_count[p] += 1
    }
}