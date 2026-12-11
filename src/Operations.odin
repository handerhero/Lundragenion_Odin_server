package main

import "core:math"
import "core:net"
import ck "chunk"
import "ecs"
import "physics"
import "world"
import ct "contracts"
import io "../server_io"
import "registers"

op_chunk_blocks :: #force_inline proc "contextless" (hdr: ^ck.Chunk_Header) -> []u16 {
    return ([^]ck.Block)(hdr.tiles)[:ck.CHUNK_BLOCK_COUNT]
}

op_str_eq_fold :: proc "contextless" (a, b: string) -> bool {
    if len(a) != len(b) do return false
    for i in 0..<len(a) {
        ca, cb := a[i], b[i]
        if ca >= 'A' && ca <= 'Z' do ca += 'a' - 'A'
        if cb >= 'A' && cb <= 'Z' do cb += 'a' - 'A'
        if ca != cb do return false
    }
    return true
}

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

op_is_nickname_online :: proc "contextless" (players: ^map[net.Endpoint]Player, nick: string, exclude_ep: net.Endpoint) -> bool {
    for ep, pl in players^ {
        if ep == exclude_ep do continue
        if op_str_eq_fold(pl.nickname, nick) do return true
    }
    return false
}

op_calc_spawn_quant :: proc "contextless" (bx, feet_y, bz: i64) -> world.Quant_Pos {
    return world.Quant_Pos{
        (bx << world.QUANT_SHIFT) + world.QUANTS_PER_BLOCK / 2,
        feet_y << world.QUANT_SHIFT,
        (bz << world.QUANT_SHIFT) + world.QUANTS_PER_BLOCK / 2,
        world.QUANTS_PER_BLOCK / 2,
    }
}

op_fallback_spawn_quant :: proc "contextless" () -> world.Quant_Pos {
    return world.Quant_Pos{
        16 * world.QUANTS_PER_BLOCK,
        3 * (world.CHUNK_EDGE_BLOCKS + 1) * world.QUANTS_PER_BLOCK,
        16 * world.QUANTS_PER_BLOCK,
        0,
    }
}

op_clamp_spawn_y :: proc "contextless" (q, fallback: world.Quant_Pos) -> world.Quant_Pos {
    min_y := i64(world.WORLD_MIN_CHUNK_Y) * world.QUANTS_PER_CHUNK
    max_y := i64(world.WORLD_MAX_CHUNK_Y + 1) * world.QUANTS_PER_CHUNK
    if q[1] < min_y || q[1] >= max_y do return fallback
    return q
}

op_validate_move :: proc "contextless" (
current_q, new_q: world.Quant_Pos,
dt: f64,
stamina: f32,
has_stats: bool,
) -> Move_Verdict {
    min_y := i64(world.WORLD_MIN_CHUNK_Y) * world.QUANTS_PER_CHUNK
    max_y := i64(world.WORLD_MAX_CHUNK_Y + 1) * world.QUANTS_PER_CHUNK
    if new_q[1] < min_y || new_q[1] >= max_y {
        return Move_Verdict{kind = .Out_Of_Bounds}
    }

    dx := f64(new_q[0] - current_q[0]) * world.BLOCKS_PER_QUANT
    dy := f64(new_q[1] - current_q[1]) * world.BLOCKS_PER_QUANT
    dz := f64(new_q[2] - current_q[2]) * world.BLOCKS_PER_QUANT
    dw := f64(new_q[3] - current_q[3]) * world.BLOCKS_PER_QUANT

    dist       := math.sqrt(dx * dx + dy * dy + dz * dz + dw * dw)
    horiz_dist := math.sqrt(dx * dx + dz * dz)
    horiz_spd  := horiz_dist / dt

    if dist > MAX_PERMISSIBLE_SPEED_BLOCKS * dt {
        return Move_Verdict{kind = .Speed_Exceeded, dist = dist}
    }

    sprinting := horiz_spd > SPRINT_SPEED_THRESHOLD
    if sprinting && has_stats && stamina <= 0.0 && horiz_spd > physics.WALK_SPEED * 1.35 {
        return Move_Verdict{kind = .No_Stamina, dist = dist}
    }

    return Move_Verdict{
        kind         = .Ok,
        is_sprinting = sprinting,
        dist         = dist,
        horiz_spd    = horiz_spd,
        vert_up      = max(0.0, dy),
    }
}

// Нелинейный расход стамины от реальной скорости движения + нагрузки экипировки
op_calc_stamina_drain :: proc "contextless" (
speed: f32,
equip_load: f32,
max_stamina: f32,
walk_spd: f32,
run_spd: f32,
) -> f32 {
    if speed <= 0.4 do return 0.0

    endurance_eff := f32(1.0) / (1.0 + 0.002 * max(f32(0), max_stamina - 100.0))
    load_mult     := f32(1.0) + 0.015 * max(f32(0), equip_load)

    if speed <= walk_spd {
        walk_frac := speed / max(f32(0.1), walk_spd)
        return (0.4 * walk_frac) * load_mult * endurance_eff
    }

    v_ratio     := (speed - walk_spd) / max(f32(0.1), run_spd - walk_spd)
    sprint_cost := f32(15.0) * math.pow(v_ratio, f32(2.2))
    return (0.4 + sprint_cost) * load_mult * endurance_eff
}

// Шаг движения, нелинейного расхода, восстановления и прокачки от бега
op_step_movement_and_training :: proc "contextless" (
st: ^ecs.Entity_Stats,
tr: ^ct.Training_State,
skills: ^ct.Branch_Skills,
equip_load: f32,
walk_spd, run_spd: f32,
dt: f64,
) -> (stats_changed: bool, stam_gain: f32) {
    dt_f32 := f32(dt)

    if tr.move_hold_timer > 0 {
        tr.move_hold_timer -= dt
        if tr.move_hold_timer <= 0 {
            tr.move_hold_timer = 0
            tr.move_speed = 0
        }
    }

    h_frac     := clamp(st.hunger / max(f32(1.0), st.max_hunger), 0.0, 1.0)
    h_mult     := f32(0.40) + 0.60 * h_frac
    stam_bonus := f32(1.0) + 0.002 * max(f32(0), st.max_stamina - 100.0)

    is_idle := tr.move_speed <= 0.4
    regen   := f32(0)
    if is_idle {
        if tr.active_exercise == .None || tr.active_exercise == .Aether_Breathing {
            regen = f32(8.0) * h_mult * stam_bonus * (1.35 if tr.active_exercise == .Aether_Breathing else 1.0)
        }
    } else {
    // На ходу работает аэробное восстановление
        regen = f32(2.8) * h_mult * stam_bonus
    }

    drain := f32(0)
    if tr.on_ground && !is_idle {
        drain = op_calc_stamina_drain(tr.move_speed, equip_load, st.max_stamina, walk_spd, run_spd)
    }

    net := regen - drain
    if net >= 0 {
        if st.stamina < st.max_stamina {
            st.stamina = min(st.max_stamina, st.stamina + net * dt_f32)
            stats_changed = true
        }
        // В покое и сытости снимаем усталость
        if is_idle && tr.fatigue > 0 && h_frac > 0.25 {
            tr.fatigue = max(f32(0), tr.fatigue - 0.004 * dt_f32)
        }
    } else if st.stamina > 0 {
        st.stamina = max(f32(0), st.stamina + net * dt_f32) // net < 0
        stats_changed = true
    }

    // Прокачка выносливости идёт при реальной нагрузке выше трусцы (drain > половины порога)
    if tr.on_ground && drain > regen * 0.5 && st.stamina > 0 && st.hunger > 15.0 {
        eff := max(f32(0.1), 1.0 - tr.fatigue)
        dim := f32(1.0) / (1.0 + max(f32(0), st.max_stamina - 100.0) / 80.0)
        intensity := min(f32(1.8), drain / 15.0)
        stam_gain = 0.04 * intensity * eff * dim * dt_f32
        st.max_stamina += stam_gain
        tr.pending_stam_xp += stam_gain
        tr.fatigue = min(f32(0.85), tr.fatigue + 0.0012 * intensity * dt_f32)
        skills[ct.Aspect_Branch.Motus] = min(f32(100), skills[ct.Aspect_Branch.Motus] + stam_gain * 0.5)
    }

    if st.hunger > 0 && !is_idle {
        st.hunger = max(f32(0), st.hunger - (0.04 + 0.012 * drain) * dt_f32)
        stats_changed = true
    } else if st.hunger > 0 {
        st.hunger = max(f32(0), st.hunger - 0.03 * dt_f32)
        stats_changed = true
    }

    if st.hp > 0 && st.hp < st.max_hp && st.hunger > st.max_hunger * 0.5 {
        st.hp = min(st.max_hp, st.hp + 1.0 * dt_f32)
        stats_changed = true
    }

    return stats_changed, stam_gain
}

// Шаг физических и ментально-эфирных упражнений
op_step_exercise :: proc "contextless" (
st: ^ecs.Entity_Stats,
tr: ^ct.Training_State,
skills: ^ct.Branch_Skills,
morph: ^ct.Body_Morphology,
anima: ^ct.Anima_Vec,
dt: f32,
) -> (keep_active: bool, stats_changed: bool, stam_gain: f32, limb_delta: f32, limb_kind: ct.Body_Part_Kind, branch_idx: u8) {
    if tr.active_exercise == .None do return false, false, 0, 0, .Torso, 0

    // Защита от макросов без еды/стамины
    if st.hunger < 12.0 || (tr.active_exercise != .Aether_Breathing && st.stamina <= 0.5) {
        tr.active_exercise = .None
        return false, false, 0, 0, .Torso, 0
    }

    eff := max(f32(0.1), 1.0 - tr.fatigue)
    dim := f32(1.0) / (1.0 + max(f32(0), st.max_stamina - 100.0) / 80.0)

    switch tr.active_exercise {
    case .None:
        return false, false, 0, 0, .Torso, 0

    case .Push_Ups:
        st.stamina = max(f32(0), st.stamina - 10.0 * dt)
        st.hunger  = max(f32(0), st.hunger - 0.20 * dt)
        tr.fatigue = min(f32(0.85), tr.fatigue + 0.0014 * dt)
        limb_delta = 0.004 * eff * dt
        limb_kind  = .Manipulator
        branch_idx = u8(ct.Aspect_Branch.Corpus)
        st.max_hp += 0.03 * eff * dt
        skills[branch_idx] = min(f32(100), skills[branch_idx] + 0.025 * eff * dt)
        if morph != nil {
            for i in 0 ..< int(morph.count) {
                if morph.parts[i].kind == .Manipulator {
                    morph.parts[i].manip += limb_delta
                    morph.parts[i].materia.rigidity += limb_delta * 0.5
                }
            }
        }
        stats_changed = true

    case .Squats:
        st.stamina = max(f32(0), st.stamina - 11.0 * dt)
        st.hunger  = max(f32(0), st.hunger - 0.22 * dt)
        tr.fatigue = min(f32(0.85), tr.fatigue + 0.0014 * dt)
        stam_gain  = 0.045 * eff * dim * dt
        st.max_stamina += stam_gain
        tr.pending_stam_xp += stam_gain
        limb_delta = 0.004 * eff * dt
        limb_kind  = .Locomotor
        branch_idx = u8(ct.Aspect_Branch.Motus)
        skills[branch_idx] = min(f32(100), skills[branch_idx] + 0.025 * eff * dt)
        if morph != nil {
            for i in 0 ..< int(morph.count) {
                if morph.parts[i].kind == .Locomotor {
                    morph.parts[i].loco += limb_delta
                }
            }
        }
        stats_changed = true

    case .Burpees:
        st.stamina = max(f32(0), st.stamina - 18.0 * dt)
        st.hunger  = max(f32(0), st.hunger - 0.34 * dt)
        tr.fatigue = min(f32(0.85), tr.fatigue + 0.0020 * dt)
        stam_gain  = 0.075 * eff * dim * dt
        st.max_stamina += stam_gain
        tr.pending_stam_xp += stam_gain
        branch_idx = u8(ct.Aspect_Branch.Motus)
        skills[branch_idx] = min(f32(100), skills[branch_idx] + 0.035 * eff * dt)
        stats_changed = true

    case .Shadow_Sparring:
        st.stamina = max(f32(0), st.stamina - 8.5 * dt)
        st.hunger  = max(f32(0), st.hunger - 0.16 * dt)
        tr.fatigue = min(f32(0.85), tr.fatigue + 0.0010 * dt)
        branch_idx = u8(ct.Aspect_Branch.Motus)
        skills[branch_idx] = min(f32(100), skills[branch_idx] + 0.03 * eff * dt)
        if anima != nil {
        // Прокачка воли Души (особенно актуально при 4–6 руках с мечами!)
            will_dim := f32(1.0) / (1.0 + anima.will * 0.25)
            anima.will += 0.015 * eff * will_dim * dt
            limb_delta = 0.015 * eff * will_dim * dt
        }
        stats_changed = true

    case .Aether_Breathing:
        st.hunger  = max(f32(0), st.hunger - 0.08 * dt)
        tr.fatigue = max(f32(0), tr.fatigue - 0.008 * dt) // Дыхание снимает усталость быстрее
        branch_idx = u8(ct.Aspect_Branch.Aether)
        skills[branch_idx] = min(f32(100), skills[branch_idx] + 0.03 * dt)
        if anima != nil {
            aeth_dim := f32(1.0) / (1.0 + anima.aether * 0.3)
            delta := 0.010 * aeth_dim * dt
            anima.aether    += delta
            anima.stability += delta * 0.5
            limb_delta       = delta
        }
        stats_changed = true
    }

    return true, stats_changed, stam_gain, limb_delta, limb_kind, branch_idx
}

op_step_player_stats :: proc "contextless" (
st: ^ecs.Entity_Stats,
is_running: ^bool,
run_drain_timer: ^f64,
dt: f64,
) -> (changed: bool) {
    dt_f32 := f32(dt)

    if is_running^ {
        run_drain_timer^ -= dt
        if run_drain_timer^ <= 0 {
            is_running^ = false
        }
        if st.stamina > 0 {
            st.stamina = max(f32(0), st.stamina - SPRINT_STAMINA_DRAIN * dt_f32)
            changed = true
        }
        if st.hunger > 0 {
            st.hunger = max(f32(0), st.hunger - (0.05 + SPRINT_HUNGER_DRAIN) * dt_f32)
            changed = true
        }
    } else {
        if st.stamina < st.max_stamina {
            st.stamina = min(st.max_stamina, st.stamina + 8.0 * dt_f32)
            changed = true
        }
        if st.hunger > 0 {
            st.hunger = max(f32(0), st.hunger - 0.05 * dt_f32)
            changed = true
        }
    }

    if st.hp > 0 && st.hp < st.max_hp && st.hunger > st.max_hunger * 0.5 {
        st.hp = min(st.max_hp, st.hp + 1.0 * dt_f32)
        changed = true
    }

    return changed
}

op_eye_quant_pos :: #force_inline proc "contextless" (body_pos: world.Quant_Pos, eye_height_blocks: f64) -> world.Quant_Pos {
    eye_q := i64(eye_height_blocks * f64(world.QUANTS_PER_BLOCK))
    return world.Quant_Pos{body_pos[0], body_pos[1] + eye_q, body_pos[2], body_pos[3]}
}

op_coord_to_wire :: #force_inline proc "contextless" (c: ct.Block_Coord_4D) -> io.Wire_Coord_4D {
    return {c.x, c.y, c.z, c.w}
}

op_wire_to_coord :: #force_inline proc "contextless" (w: io.Wire_Coord_4D) -> ct.Block_Coord_4D {
    return {w.x, w.y, w.z, w.w}
}

op_sheet_to_net :: proc "contextless" (
e: ecs.Entity,
sheet: ct.Character_Stat_Sheet,
act: ct.Player_Activity_Stats,
) -> io.Packet_Character_Sheet_Sync {
    return io.Packet_Character_Sheet_Sync{
        entity_id               = u32(e),
        equipped_phenomena      = sheet.equipped_phenomena,
        armor                   = sheet.armor,
        poise_damping           = sheet.poise_damping,
        melee_power             = sheet.melee_power,
        armor_cleave            = sheet.armor_cleave,
        attack_speed_mult       = sheet.attack_speed_mult,
        equip_load              = sheet.equip_load,
        mana_conductivity       = sheet.mana_conductivity,
        mana_reserve_bonus      = sheet.mana_reserve_bonus,
        cast_speed_mult         = sheet.cast_speed_mult,
        elemental_ward          = sheet.elemental_ward,
        life_leech              = sheet.life_leech,
        dig_power               = sheet.dig_power,
        dig_tier                = sheet.dig_tier,
        unlocked_artifact_slots = sheet.unlocked_artifact_slots,
        unlocked_backpack_slots = sheet.unlocked_backpack_slots,
        crafts_total            = act.crafts_total,
        crafts_pure             = act.crafts_pure,
        blocks_mined            = act.blocks_mined,
        blocks_placed           = act.blocks_placed,
    }
}

op_artifice_report_to_net :: proc "contextless" (
rep: ct.Synthesis_Report,
is_preview: bool,
result_slot: ct.Item_Slot,
) -> io.Packet_Artifice_Report {
    out := io.Packet_Artifice_Report{
        is_preview        = is_preview,
        outcome           = rep.outcome,
        breached_axes     = rep.breached_axes,
        clean_probability = rep.clean_probability,
        result_slot       = result_slot,
        collapsed_haar    = rep.collapsed_haar,
        axis_sigmas       = rep.axis_sigmas,
        phenomena         = rep.phenomena,
    }
    for i in 0 ..< 4 {
        out.compasses[i] = io.Wire_Compass{
            radius        = rep.compasses[i].radius,
            angle_deg     = rep.compasses[i].angle_deg,
            blur_half_deg = rep.compasses[i].blur_half_deg,
        }
    }
    return out
}

// Инициализация таблицы геймплейных свойств блоков после registry_bake из Sparse_Pool
op_bake_gameplay_tables :: proc "contextless" (
blocks_reg: ^registers.Blocks_State,
dig_dst: []ct.Dig_Props,
act_dst: []ct.Active_Block_Props,
ext_dst: []ct.Extended_Block_Props,
) {
    props := &blocks_reg.blocks.props
    dig_cid, has_dig := props.pool_by_type[typeid_of(ct.Dig_Props)]
    act_cid, has_act := props.pool_by_type[typeid_of(ct.Active_Block_Props)]
    ext_cid, has_ext := props.pool_by_type[typeid_of(ct.Extended_Block_Props)]

    for id in 0 ..< len(dig_dst) {
        if has_dig {
            p := &props.pools[dig_cid]
            if ptr, _ := p.ops.find_entry(p.impl, u32(id)); ptr != nil {
                dig_dst[id] = (^ct.Dig_Props)(ptr)^
            } else {
                dig_dst[id] = ct.Dig_Props{drop_item_id = u16(id), drop_count = 1}
            }
        }
        if has_act {
            p := &props.pools[act_cid]
            if ptr, _ := p.ops.find_entry(p.impl, u32(id)); ptr != nil {
                act_dst[id] = (^ct.Active_Block_Props)(ptr)^
            }
        }
        if has_ext {
            p := &props.pools[ext_cid]
            if ptr, _ := p.ops.find_entry(p.impl, u32(id)); ptr != nil {
                ext_dst[id] = (^ct.Extended_Block_Props)(ptr)^
            }
        }
    }
}

op_resolve_landing :: proc "contextless" (
st: ^ecs.Entity_Stats,
tr: ^ct.Training_State,
morph: ^ct.Body_Morphology,
equip_load: f32,
) -> (stamina_used: f32, hp_damage: f32) {
    fall := tr.fall_blocks
    tr.fall_blocks = 0
    if fall <= 2.5 do return 0, 0 // До 2.5 блоков — безопасный прыжок

    excess := fall - 2.5
    // Считаем амортизацию от упругости/тяги ног (человек ~2.0, паук с 8 лапами ~6.0)
    leg_cushion: f32 = 1.0
    if morph != nil {
        loco_sum: f32 = 0
        for i in 0 ..< int(morph.count) {
            if morph.parts[i].kind == .Locomotor {
                loco_sum += morph.parts[i].loco * (0.7 + 0.3 * morph.parts[i].materia.elasticity)
            }
        }
        leg_cushion = max(f32(0.8), 0.7 + loco_sum * 0.25)
    }

    load_mult   := f32(1.0) + 0.015 * max(f32(0), equip_load)
    shock_cost  := (excess * 8.0 * load_mult) / leg_cushion

    // Стамина гасит удар до порога (напр. до 6 блоков можно погасить ногами, дальше пробивает в HP)
    absorb_cap := min(st.stamina, shock_cost)
    st.stamina -= absorb_cap
    stamina_used = absorb_cap

    // Если стамины не хватило ИЛИ высота > 6.5 блоков — остаток уходит в урон здоровью
    unabsorbed := shock_cost - absorb_cap
    if fall > 6.5 {
        unabsorbed += (fall - 6.5) * 6.0 * load_mult / leg_cushion
    }
    if unabsorbed > 0.5 {
        hp_damage = unabsorbed * 0.85
        st.hp = max(f32(0), st.hp - hp_damage)
    }
    return stamina_used, hp_damage
}

// Точная скорость равновесия (бл/с), при которой Net_Stamina == 0 (бесконечное движение)
op_sustainable_speed :: proc "contextless" (
equip_load: f32,
max_stamina: f32,
hunger_frac: f32, // clamp(hunger / max_hunger, 0, 1)
walk_spd: f32,
run_spd: f32,
) -> f32 {
    h_mult     := f32(0.40) + 0.60 * clamp(hunger_frac, 0.0, 1.0)
    stam_bonus := f32(1.0) + 0.002 * max(f32(0), max_stamina - 100.0)
    r_move     := f32(2.8) * h_mult * stam_bonus

    endurance_eff := f32(1.0) / stam_bonus
    load_mult     := f32(1.0) + 0.015 * max(f32(0), equip_load)
    factor        := load_mult * endurance_eff

    if r_move >= 0.4 * factor {
        budget  := (r_move / factor) - 0.4
        v_ratio := math.pow(budget / 15.0, f32(1.0 / 2.2))
        return min(run_spd * 1.2, walk_spd + (run_spd - walk_spd) * v_ratio)
    }
    // Даже при экстремальном перегрузе и полном голоде остаётся положительная бесконечная скорость шага
    return walk_spd * (r_move / max(f32(0.01), 0.4 * factor))
}