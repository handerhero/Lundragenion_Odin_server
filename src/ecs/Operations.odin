package ecs
import "core:math"
import ct "../contracts"

entity_lane :: #force_inline proc "contextless" (w: ^World, e: Entity) -> (block, lane: u32, ok: bool) {
    if w == nil do return 0, 0, false
    idx, found := w.sparse[e]
    if !found do return 0, 0, false
    return idx / 4, idx % 4, true
}

entity_count :: #force_inline proc "contextless" (w: ^World) -> int {
    if w == nil do return 0
    return len(w.dense)
}

@(private = "package")
copy_entity_lane :: proc "contextless" (w: ^World, src_idx, dst_idx: u32) {
    sb, sl := src_idx / 4, src_idx % 4
    db, dl := dst_idx / 4, dst_idx % 4

    w.positions[db].x[dl] = w.positions[sb].x[sl]
    w.positions[db].y[dl] = w.positions[sb].y[sl]
    w.positions[db].z[dl] = w.positions[sb].z[sl]
    w.positions[db].w[dl] = w.positions[sb].w[sl]

    w.velocities[db].x[dl] = w.velocities[sb].x[sl]
    w.velocities[db].y[dl] = w.velocities[sb].y[sl]
    w.velocities[db].z[dl] = w.velocities[sb].z[sl]
    w.velocities[db].w[dl] = w.velocities[sb].w[sl]

    w.aabbs[db].x[dl] = w.aabbs[sb].x[sl]
    w.aabbs[db].y[dl] = w.aabbs[sb].y[sl]
    w.aabbs[db].z[dl] = w.aabbs[sb].z[sl]
    w.aabbs[db].w[dl] = w.aabbs[sb].w[sl]

    w.flags[db].v[dl] = w.flags[sb].v[sl]

    w.stats[db].hp[dl]          = w.stats[sb].hp[sl]
    w.stats[db].max_hp[dl]      = w.stats[sb].max_hp[sl]
    w.stats[db].stamina[dl]     = w.stats[sb].stamina[sl]
    w.stats[db].max_stamina[dl] = w.stats[sb].max_stamina[sl]
    w.stats[db].hunger[dl]      = w.stats[sb].hunger[sl]
    w.stats[db].max_hunger[dl]  = w.stats[sb].max_hunger[sl]
    w.stats[db].oxygen[dl]      = w.stats[sb].oxygen[sl]
    w.stats[db].max_oxygen[dl]  = w.stats[sb].max_oxygen[sl]
    w.stats[db].level[dl]       = w.stats[sb].level[sl]
    w.stats[db].xp[dl]          = w.stats[sb].xp[sl]

    w.materias[db].mass[dl]         = w.materias[sb].mass[sl]
    w.materias[db].density[dl]      = w.materias[sb].density[sl]
    w.materias[db].rigidity[dl]     = w.materias[sb].rigidity[sl]
    w.materias[db].elasticity[dl]   = w.materias[sb].elasticity[sl]
    w.materias[db].form_factor[dl]  = w.materias[sb].form_factor[sl]
    w.materias[db].mana_conduct[dl] = w.materias[sb].mana_conduct[sl]

    w.somas[db].avg_rigidity[dl]  = w.somas[sb].avg_rigidity[sl]
    w.somas[db].avg_mana_cond[dl] = w.somas[sb].avg_mana_cond[sl]
    w.somas[db].vital_sum[dl]     = w.somas[sb].vital_sum[sl]
    w.somas[db].manip_sum[dl]     = w.somas[sb].manip_sum[sl]
    w.somas[db].loco_sum[dl]      = w.somas[sb].loco_sum[sl]
    w.somas[db].perc_sum[dl]      = w.somas[sb].perc_sum[sl]
    w.somas[db].cost[dl]          = w.somas[sb].cost[sl]
    w.somas[db].hands[dl]         = w.somas[sb].hands[sl]
    w.somas[db].soul_id[dl]       = w.somas[sb].soul_id[sl]

    w.morphologies[db].v[dl] = w.morphologies[sb].v[sl]
}

get_entity_stats :: proc "contextless" (w: ^World, e: Entity) -> (Entity_Stats, bool) {
    b, l, ok := entity_lane(w, e)
    if !ok do return {}, false
    st := &w.stats[b]
    return Entity_Stats{
        hp          = st.hp[l],
        max_hp      = st.max_hp[l],
        stamina     = st.stamina[l],
        max_stamina = st.max_stamina[l],
        hunger      = st.hunger[l],
        max_hunger  = st.max_hunger[l],
        oxygen      = st.oxygen[l],
        max_oxygen  = st.max_oxygen[l],
        level       = st.level[l],
        xp          = st.xp[l],
    }, true
}

set_entity_stats :: proc "contextless" (w: ^World, e: Entity, s: Entity_Stats) -> bool {
    b, l, ok := entity_lane(w, e)
    if !ok do return false
    st := &w.stats[b]
    st.hp[l]          = s.hp
    st.max_hp[l]      = s.max_hp
    st.stamina[l]     = s.stamina
    st.max_stamina[l] = s.max_stamina
    st.hunger[l]      = s.hunger
    st.max_hunger[l]  = s.max_hunger
    st.oxygen[l]      = s.oxygen
    st.max_oxygen[l]  = s.max_oxygen
    st.level[l]       = s.level
    st.xp[l]          = s.xp
    return true
}

damage_entity :: proc "contextless" (w: ^World, e: Entity, amount: f32) -> (new_hp: f32, alive: bool, ok: bool) {
    b, l, found := entity_lane(w, e)
    if !found do return 0, false, false
    hp := max(f32(0), w.stats[b].hp[l] - max(f32(0), amount))
    w.stats[b].hp[l] = hp
    return hp, hp > 0, true
}

heal_entity :: proc "contextless" (w: ^World, e: Entity, amount: f32) -> (new_hp: f32, ok: bool) {
    b, l, found := entity_lane(w, e)
    if !found do return 0, false
    hp := min(w.stats[b].max_hp[l], w.stats[b].hp[l] + max(f32(0), amount))
    w.stats[b].hp[l] = hp
    return hp, true
}

// Сборка тела из векторов частей -> заполняет Soma и суммарную Materia (объём/масса/средняя броня)
op_bake_body_parts :: proc "contextless" (m: ^ct.Body_Morphology) -> (soma: ct.Soma_Summary, mat: ct.Materia_Vec) {
    if m == nil || m.count == 0 do return {}, {}

    tot_vol: f32 = 0
    for i in 0 ..< int(m.count) {
        p := m.parts[i]
        soma.vital_sum   += p.vital
        soma.manip_sum   += p.manip
        soma.loco_sum    += p.loco
        soma.perc_sum    += p.perc
        soma.neural_cost += p.neural_cost
        soma.hands       += p.equip_hands

        pm := p.materia
        mat.mass         += pm.mass
        tot_vol          += pm.mass / max(f32(0.01), pm.density)
        mat.rigidity     += pm.rigidity * pm.mass
        mat.elasticity   += pm.elasticity * pm.mass
        mat.mana_conduct += pm.mana_conduct * pm.mass
    }

    inv_m := f32(1.0) / max(f32(0.01), mat.mass)
    mat.density      = mat.mass / max(f32(0.01), tot_vol)
    mat.rigidity     *= inv_m
    mat.elasticity   *= inv_m
    mat.mana_conduct *= inv_m

    soma.mass          = mat.mass
    soma.volume        = tot_vol
    soma.avg_rigidity  = mat.rigidity
    soma.avg_mana_cond = mat.mana_conduct
    return soma, mat
}

// 1. МАТЕРИЯ против ЧАСТИ ТЕЛА (пуля/стрела попадает в конкретную часть: торс, голову, лапу)
op_projectile_vs_part :: proc "contextless" (
proj: ct.Materia_Vec,
vel_mps: f32,
target: ct.Body_Part,
) -> (penetration: f32, ricochet_prob: f32, floats: bool) {
    ke := f32(0.5) * proj.mass * vel_mps * vel_mps
    penetration = (ke * proj.form_factor * 0.01) * (proj.rigidity / max(f32(0.5), target.materia.rigidity))
    ricochet_prob = clamp((target.materia.rigidity / max(f32(0.1), proj.rigidity)) * proj.elasticity * 0.25, 0.0, 0.95)
    floats = proj.density < 1.0
    return
}

// 2. МАТЕРИЯ + ТЕЛА (плавучесть лодки с игроками и свиньями на борту)
op_vessel_buoyancy :: proc "contextless" (
vessel: ct.Materia_Vec,
cargo_mass_kg: f32,
) -> (max_payload_kg: f32, submersion: f32, floats: bool) {
    volume_l := vessel.mass / max(f32(0.01), vessel.density)
    max_payload_kg = volume_l - vessel.mass
    submersion = (vessel.mass + cargo_mass_kg) / max(f32(0.01), volume_l)
    floats = submersion < 1.0
    return
}

// 3. ДУША + МАТЕРИЯ без Тела (телекинез пули/меча, оживление лодки на дистанции)
op_soul_drive_materia :: proc "contextless" (
soul: ct.Anima_Vec,
mat: ct.Materia_Vec,
dist_m: f32,
) -> (accel_mps2: f32, can_control: bool) {
    dist_eff := f32(1.0) if dist_m <= soul.proj_range else soul.proj_range / max(f32(0.1), dist_m)
    accel_mps2 = (soul.aether * 40.0 * mat.mana_conduct * dist_eff) / max(f32(0.05), mat.mass)
    load := f32(0.5) + 0.15 * math.ln(1.0 + mat.mass)
    can_control = soul.will >= load
    return
}

// 4. ДУША + ТЕЛО (игрок, свинья, переселение души в свинью или человек-паук с 6 мечами)
op_soul_in_body :: proc "contextless" (
soul: ct.Anima_Vec,
soma: ct.Soma_Summary,
is_native: bool,
) -> (coord: f32, usable_hands: f32, move_speed: f32, spell_power: f32) {
    adapt_mult := f32(1.0) if is_native else (0.4 + 0.6 * min(f32(1.0), soul.adapt * 0.5))
    eff_will := soul.will * adapt_mult * (0.8 + 0.2 * math.sqrt(max(f32(0.1), soma.perc_sum)))
    coord = eff_will / (eff_will + max(f32(0.0), soma.neural_cost - eff_will) * 1.3)
    usable_hands = f32(soma.hands) * coord
    move_speed = (soma.loco_sum / max(f32(1.0), math.sqrt(soma.mass * 0.1))) * (0.4 + 0.6 * coord)
    spell_power = soul.aether * soma.avg_mana_cond * (0.5 + 0.5 * coord)
    return
}

// 5. ЧИСТАЯ ДУША без Тела (нелокальный ИИ, дух, астральное вселение)
op_disembodied_soul :: proc "contextless" (soul: ct.Anima_Vec) -> (ai_tasks: int, astral_spell: f32, possess_force: f32) {
    ai_tasks      = int(math.floor(soul.will * 1.5))
    astral_spell  = soul.aether * 0.7
    possess_force = soul.stability * 0.6 + soul.aether * 0.4
    return
}

ecs_write_soma_lane :: #force_inline proc "contextless" (w: ^World, b, l: u32, s: ct.Soma_Summary) {
    sc := &w.somas[b]
    sc.avg_rigidity[l]  = s.avg_rigidity
    sc.avg_mana_cond[l] = s.avg_mana_cond
    sc.vital_sum[l]     = s.vital_sum
    sc.manip_sum[l]     = s.manip_sum
    sc.loco_sum[l]      = s.loco_sum
    sc.perc_sum[l]      = s.perc_sum
    sc.cost[l]          = s.neural_cost
    sc.hands[l]         = s.hands
}

ecs_write_materia_lane :: #force_inline proc "contextless" (w: ^World, b, l: u32, m: ct.Materia_Vec) {
    mc := &w.materias[b]
    mc.mass[l]         = m.mass
    mc.density[l]      = m.density
    mc.rigidity[l]     = m.rigidity
    mc.elasticity[l]   = m.elasticity
    mc.form_factor[l]  = m.form_factor
    mc.mana_conduct[l] = m.mana_conduct
}

ecs_rebake_morphology :: proc "contextless" (w: ^World, e: Entity) -> bool {
    b, l, ok := entity_lane(w, e)
    if !ok do return false
    soma, mat := op_bake_body_parts(&w.morphologies[b].v[l])
    ecs_write_soma_lane(w, b, l, soma)
    ecs_write_materia_lane(w, b, l, mat)
    return true
}

get_entity_morphology :: proc "contextless" (w: ^World, e: Entity) -> (^ct.Body_Morphology, bool) {
    b, l, ok := entity_lane(w, e)
    if !ok || int(b) >= len(w.morphologies) do return nil, false
    return &w.morphologies[b].v[l], true
}