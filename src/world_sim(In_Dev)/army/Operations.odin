package army

import "core:math"
import "core:math/rand"
import geo "../geo"

@(private)
is_friendly_prov :: #force_inline proc(aw: ^Army_World, state_id: u16, pv: ^Army_Prov_View) -> bool {
    if pv.controller_state == state_id do return true
    if int(pv.controller_state) < geo.MAX_STATES && aw.allied_matrix[state_id][pv.controller_state] do return true
    return false
}

@(private)
is_hostile_prov :: #force_inline proc(aw: ^Army_World, state_id: u16, pv: ^Army_Prov_View) -> bool {
    if int(pv.controller_state) < geo.MAX_STATES && aw.war_matrix[state_id][pv.controller_state] do return true
    return false
}

// Вычисление следующего шага к target_prov через короткий BFS по графу (вызывается при смене цели)
army_find_next_hop :: proc(aw: ^Army_World, from_prov, target_prov, owner_state: u16) -> u16 {
    if from_prov == target_prov || int(from_prov) >= aw.num_provs || int(target_prov) >= aw.num_provs {
        return from_prov
    }
    // Если сосед прямой — без BFS
    off := aw.prov_adj_offset[from_prov]
    cnt := aw.prov_adj_count[from_prov]
    if off + cnt <= len(aw.prov_adj_list) {
        for nb in aw.prov_adj_list[off : off + cnt] {
            if nb == target_prov do return target_prov
        }
    }

    for p in 0 ..< aw.num_provs do aw.scratch_parent[p] = 0xFFFF
    clear(&aw.scratch_queue)
    aw.scratch_parent[from_prov] = from_prov
    append(&aw.scratch_queue, from_prov)

    found := false
    head  := 0
    for head < len(aw.scratch_queue) {
        cur := aw.scratch_queue[head]
        head += 1
        if cur == target_prov { found = true; break }

        c_off := aw.prov_adj_offset[cur]
        c_cnt := aw.prov_adj_count[cur]
        if c_off + c_cnt > len(aw.prov_adj_list) do continue
        for nb in aw.prov_adj_list[c_off : c_off + c_cnt] {
            if int(nb) >= aw.num_provs || aw.scratch_parent[nb] != 0xFFFF do continue
            // Непроходимость через вражеские крепости возможна только если цель — сама эта крепость
            pv := &aw.prov_views[nb]
            if nb != target_prov && is_hostile_prov(aw, owner_state, pv) && pv.fort_level > 0.5 && pv.fort_integrity > 0.25 {
            // Помечаем только если нужно штурмовать: приоритет обхода крепостей!
                continue
            }
            aw.scratch_parent[nb] = cur
            append(&aw.scratch_queue, nb)
        }
    }

    // Если все пути закрыты крепостями — повторяем без запрета, чтобы армия подошла осаждать первую крепость на пути
    if !found {
        for p in 0 ..< aw.num_provs do aw.scratch_parent[p] = 0xFFFF
        clear(&aw.scratch_queue)
        aw.scratch_parent[from_prov] = from_prov
        append(&aw.scratch_queue, from_prov)
        head = 0
        for head < len(aw.scratch_queue) {
            cur := aw.scratch_queue[head]
            head += 1
            if cur == target_prov { found = true; break }
            c_off := aw.prov_adj_offset[cur]
            c_cnt := aw.prov_adj_count[cur]
            if c_off + c_cnt > len(aw.prov_adj_list) do continue
            for nb in aw.prov_adj_list[c_off : c_off + c_cnt] {
                if int(nb) >= aw.num_provs || aw.scratch_parent[nb] != 0xFFFF do continue
                aw.scratch_parent[nb] = cur
                append(&aw.scratch_queue, nb)
            }
        }
    }

    if !found do return from_prov
    step := target_prov
    for aw.scratch_parent[step] != from_prov && aw.scratch_parent[step] != 0xFFFF {
        step = aw.scratch_parent[step]
    }
    return step
}

// Параллельный шаг внутреннего состояния одного отряда (мутирует только свой Army_Unit!)
army_step_unit :: proc(aw: ^Army_World, u_idx: int) {
    u := &aw.units[u_idx]
    if u.alive == ARMY_DEAD do return
    u.day_casualties = {}

    tot := army_total_manpower(u)
    if tot < 0.05 {
        u.alive = ARMY_DEAD
        return
    }

    st := int(u.owner_state)
    inp := &aw.inputs[st]
    if u.retreat_cooldown > 0 do u.retreat_cooldown -= 1

    // 1. Жалование, содержание и риск мятежа / дезертирства наёмников
    u.daily_upkeep = (u.levies * 0.02 + u.regulars * 0.06 + u.knights * 0.14 +
    u.siege_train * 0.10 + u.mercenaries * 0.18 + u.battle_mages * 0.25)

    if inp.pay_ratio < 0.85 {
        u.unpaid_days += 1
        u.morale   = max(0.05, u.morale - 0.008 * (1.0 - inp.pay_ratio))
        u.cohesion = max(0.08, u.cohesion - 0.006 * (1.0 - inp.pay_ratio))
        if u.loyalty_to_state > -120 do u.loyalty_to_state -= 1
    } else {
        if u.unpaid_days > 0 do u.unpaid_days -= 1
        u.morale   = min(1.0, u.morale + 0.006)
        u.cohesion = min(1.0, u.cohesion + 0.005)
    }

    // Проверка на мятеж / "переход Рубикона"
    if !u.mutinous && ((u.unpaid_days > 45 && u.is_mercenary) ||
    (u.commander_loyalty < -45 && u.loyalty_to_commander > 35 && u.veterancy > 0.30)) {
        u.mutinous = true
        if u.commander_loyalty < -45 && inp.capital_prov < u16(aw.num_provs) {
            u.order          = .March_On_Capital
            u.target_prov_id = inp.capital_prov
        } else {
            u.order = .Raid_Forage
        }
    }

    // 2. Снабжение и истощение (зависит от env_supply, осад, зимы и крепостей в тылу)
    pv := &aw.prov_views[u.prov_id] if int(u.prov_id) < aw.num_provs else nil
    weather_pen := pv.weather_penalty if pv != nil else f32(0.0)

    supply_target := u.env_supply
    if u.order == .Raid_Forage && pv != nil {
        supply_target = max(supply_target, 0.55)
    }
    if supply_target > u.supply {
        u.supply = min(1.0, u.supply + 0.08 * (supply_target - u.supply) + 0.02)
    } else {
        burn := 0.025 + (0.025 if u.order == .March || u.order == .March_On_Capital else 0.0) + weather_pen * 0.03
        u.supply = max(0.0, u.supply - burn * (1.0 - supply_target))
    }

    // Голод и болезни бьют по численности (потери раскладываются по сословиям!)
    if u.supply < 0.25 {
        attr_rate := 0.004 + (0.25 - f64(u.supply)) * 0.03 + f64(weather_pen) * 0.006
        if u.levies > 0       { d := u.levies * attr_rate;       u.levies -= d;       u.day_casualties[5] += d }
        if u.regulars > 0     { d := u.regulars * attr_rate;     u.regulars -= d;     u.day_casualties[4] += d }
        if u.knights > 0      { d := u.knights * attr_rate * 0.6; u.knights -= d;     u.day_casualties[1] += d }
        if u.mercenaries > 0  { d := u.mercenaries * attr_rate * 1.4; u.mercenaries -= d; u.day_casualties[4] += d }
        if u.battle_mages > 0 { d := u.battle_mages * attr_rate * 0.4; u.battle_mages -= d; u.day_casualties[6] += d }
        u.morale   = max(0.05, u.morale - 0.015)
        u.cohesion = max(0.08, u.cohesion - 0.012)
        u.fatigue  = min(1.0, u.fatigue + 0.02)
    } else {
        u.fatigue = max(0.0, u.fatigue - (0.04 if u.order == .Hold || u.order == .Suppress else 0.005))
    }

    // 3. Физический марш (не позволяет перескочить страну за пару дней!)
    if u.alive == ARMY_ROUTED && u.retreat_cooldown == 0 {
        u.alive = ARMY_ALIVE
        u.order = .Hold
    }

    if (u.order == .March || u.order == .March_On_Capital || u.order == .Retreat) && u.prov_id != u.target_prov_id {
        if u.next_hop_prov == u.prov_id || int(u.next_hop_prov) >= aw.num_provs {
        // Запрашиваем следующий шаг (маршрут уже просчитан в pre_step или сейчас по локальному соседу)
            u.next_hop_prov = u.target_prov_id
        }
        // Если у текущего региона не взята вражеская крепость, дальше вглубь без взятия идти нельзя (кроме Retreat)
        if pv != nil && u.order != .Retreat && is_hostile_prov(aw, u.owner_state, pv) && pv.fort_level > 0.5 && pv.fort_integrity > 0.25 {
            u.order          = .Siege
            u.march_progress = 0.0
        } else if int(u.next_hop_prov) < aw.num_provs && u.next_hop_prov != u.prov_id {
            npv := &aw.prov_views[u.next_hop_prov]
            move_cost := max(0.7, npv.move_cost) * (1.0 + weather_pen * 0.7) / (1.0 + npv.road_level * 0.45)
            siege_drag := f32(1.0 + 0.35 * (u.siege_train / max(1.0, tot)))
            // В норме переход 1 провинции занимает ~4..14 дней!
            speed := (0.22 * (0.5 + 0.5 * u.supply) * (1.0 - 0.4 * u.fatigue)) / (move_cost * siege_drag)
            u.march_progress += max(0.02, speed)
            u.fatigue = min(1.0, u.fatigue + 0.015)
            if u.march_progress >= 1.0 {
                u.prov_id        = u.next_hop_prov
                u.march_progress = 0.0
                if u.prov_id == u.target_prov_id {
                    u.order = .Hold
                }
            }
        }
    }
}

@(private)
unit_combat_power :: proc(u: ^Army_Unit, magic_mult, holy_zeal, tech_era: f32) -> f64 {
    raw := u.levies * 0.70 +
    u.regulars * 1.45 +
    u.knights * 2.50 +
    u.mercenaries * 1.35 +
    u.siege_train * 0.40 +
    u.battle_mages * (6.0 + 6.0 * f64(u.mage_skill)) * f64(magic_mult)
    qual := (0.55 + 0.45 * f64(u.morale)) *
    (0.60 + 0.40 * f64(u.cohesion)) *
    (0.75 + 0.50 * f64(u.veterancy)) *
    (0.60 + 0.40 * f64(u.supply)) *
    (1.0 - 0.30 * f64(u.fatigue)) *
    f64(u.commander_skill) *
    f64(tech_era) *
    (1.0 + f64(holy_zeal) * 0.12)
    return max(0.01, raw * qual)
}

@(private)
apply_combat_casualties :: proc(u: ^Army_Unit, loss_frac: f64) {
    f := clamp(loss_frac, 0.0, 0.50)
    if u.levies > 0       { d := u.levies * f * 1.15;      u.levies -= d;       u.day_casualties[5] += d }
    if u.regulars > 0     { d := u.regulars * f;           u.regulars -= d;     u.day_casualties[4] += d }
    if u.knights > 0      { d := u.knights * f * 0.85;     u.knights -= d;      u.day_casualties[1] += d }
    if u.siege_train > 0  { d := u.siege_train * f * 0.70; u.siege_train -= d;  u.day_casualties[5] += d }
    if u.mercenaries > 0  { d := u.mercenaries * f * 1.05; u.mercenaries -= d;  u.day_casualties[4] += d }
    if u.battle_mages > 0 { d := u.battle_mages * f * 0.6; u.battle_mages -= d; u.day_casualties[6] += d }
    u.veterancy = min(1.0, u.veterancy + 0.015)
}

// Пространственное разрешение боёв, осад крепостей и воздействия на провинцию p (вызывается 1 потоком / по провинциям)
army_resolve_province :: proc(aw: ^Army_World, p_idx: int) {
    pv  := &aw.prov_views[p_idx]
    imp := &aw.prov_impacts[p_idx]
    imp^ = Army_Prov_Impact{
        fort_integrity_new = pv.fort_integrity,
        garrison_new       = pv.garrison,
        new_controller     = pv.controller_state,
    }

    cnt := aw.prov_army_count[p_idx]
    if cnt == 0 {
    // Если осаждающих больше нет, осада снимается
        if aw.prov_sieges[p_idx].active {
            aw.prov_sieges[p_idx] = {}
        }
        return
    }
    off := aw.prov_army_offset[p_idx]
    slice := aw.prov_army_buf[off : off + cnt]

    // 1. Полевой бой (если в провинции сошлись враждующие армии)
    first_state := u16(0xFFFF)
    has_war_clash := false
    for u_i in slice {
        u := &aw.units[u_i]
        if u.alive != ARMY_ALIVE do continue
        if first_state == 0xFFFF {
            first_state = u.owner_state
        } else if u.owner_state != first_state && aw.war_matrix[first_state][u.owner_state] {
            has_war_clash = true
            break
        }
    }

    if has_war_clash {
        imp.battle_happened = true
        // Сторона A (союзники first_state) vs Сторона B (враги first_state)
        pow_a, pow_b := 0.0, 0.0
        for u_i in slice {
            u := &aw.units[u_i]
            if u.alive != ARMY_ALIVE do continue
            inp := &aw.inputs[u.owner_state]
            cp  := unit_combat_power(u, inp.magic_mult, inp.holy_zeal, inp.tech_era)
            if u.owner_state == first_state || aw.allied_matrix[first_state][u.owner_state] {
                pow_a += cp
            } else if aw.war_matrix[first_state][u.owner_state] {
                pow_b += cp
            }
        }
        // Бонус рельефа стороне-контролёру провинции
        if pv.controller_state == first_state || (int(pv.controller_state) < geo.MAX_STATES && aw.allied_matrix[first_state][pv.controller_state]) {
            pow_a *= (1.0 + f64(pv.defense_terrain) * 0.35)
        } else {
            pow_b *= (1.0 + f64(pv.defense_terrain) * 0.35)
        }

        if pow_a > 0.0 && pow_b > 0.0 {
            ratio_a := clamp(pow_b / pow_a, 0.15, 4.0)
            ratio_b := clamp(pow_a / pow_b, 0.15, 4.0)
            base_rate := 0.035 // ~3.5% потерь в день, никаких мгновенных аннигиляций за 1 тик

            for u_i in slice {
                u := &aw.units[u_i]
                if u.alive != ARMY_ALIVE do continue
                is_a := (u.owner_state == first_state || aw.allied_matrix[first_state][u.owner_state])
                if !is_a && !aw.war_matrix[first_state][u.owner_state] do continue

                ratio := ratio_a if is_a else ratio_b
                apply_combat_casualties(u, base_rate * ratio)
                u.morale   = max(0.02, u.morale - f32(0.05 * ratio))
                u.cohesion = max(0.05, u.cohesion - f32(0.03 * ratio))
                u.fatigue  = min(1.0, u.fatigue + 0.04)

                // Паническое отступление при потере боевого духа
                if u.morale < 0.20 || u.cohesion < 0.18 {
                    u.alive            = ARMY_ROUTED
                    u.order            = .Retreat
                    u.target_prov_id   = u.home_base_prov
                    u.retreat_cooldown = 12
                    aw.outputs[u.owner_state].war_score_delta -= 0.03
                    append(&aw.events, Army_Event{
                        day = aw.cur_day, state_id = u.owner_state, prov_id = u16(p_idx),
                        kind = .Army_Routed, army_ref = Army_Ref{u_i, u.gen}, actor = u.commander,
                    })
                }
            }
        }
    }

    // 2. Осада крепости (если враг контролирует провинцию и на поле нет вражеской армии)
    if !has_war_clash {
        siege_state := u16(0xFFFF)
        siege_power := 0.0
        siege_man   := 0.0
        for u_i in slice {
            u := &aw.units[u_i]
            if u.alive != ARMY_ALIVE do continue
            if is_hostile_prov(aw, u.owner_state, pv) {
                if siege_state == 0xFFFF do siege_state = u.owner_state
                if u.owner_state == siege_state || aw.allied_matrix[siege_state][u.owner_state] {
                    siege_man   += army_total_manpower(u)
                    siege_power += u.siege_train * 2.8 + u.battle_mages * (2.0 + f64(u.mage_skill)) + math.sqrt(max(1.0, army_total_manpower(u))) * 0.20
                }
            }
        }

        if siege_state != 0xFFFF && siege_man > 0.5 {
            sg := &aw.prov_sieges[p_idx]
            if !sg.active || sg.attacker_state != siege_state {
                sg^ = Siege_State{active = true, attacker_state = siege_state}
            }
            sg.days_elapsed += 1
            imp.siege_active = true

            if pv.fort_level <= 0.1 || pv.garrison <= 0.5 {
            // Неукреплённая провинция берётся за несколько дней (оккупационный гарнизон всё равно нужен)
                if sg.days_elapsed >= 4 {
                    imp.controller_changed = true
                    imp.new_controller     = siege_state
                    sg^ = {}
                    aw.outputs[siege_state].war_score_delta += 0.04
                }
            } else {
            // Долгая осада крепости: ~30..150 дней в зависимости от стен и обоза
                def_res := max(2.0, f64(pv.fort_level) * 14.0 + pv.garrison * 0.15)
                dmg_int := f32(clamp(siege_power / (def_res * 22.0), 0.002, 0.045))
                imp.fort_integrity_new = max(0.0, pv.fort_integrity - dmg_int)
                imp.garrison_new       = max(0.0, pv.garrison - max(0.05, pv.garrison * 0.008))
                sg.breach_progress     = 1.0 - imp.fort_integrity_new

                // Болезни и истощение осаждающих
                if sg.days_elapsed > 20 {
                    sg.disease_level = min(1.0, sg.disease_level + 0.006 * (1.0 + pv.weather_penalty))
                    for u_i in slice {
                        u := &aw.units[u_i]
                        if u.alive == ARMY_ALIVE && is_hostile_prov(aw, u.owner_state, pv) {
                            apply_combat_casualties(u, f64(sg.disease_level) * 0.004)
                        }
                    }
                }

                if imp.fort_integrity_new <= 0.01 || imp.garrison_new <= 0.5 {
                    imp.controller_changed = true
                    imp.new_controller     = siege_state
                    imp.fort_integrity_new = 0.25 // частично разрушенная крепость
                    imp.garrison_new       = min(2.0, siege_man * 0.08) // отщепление оккупационного гарнизона!
                    // Отщепляем оккупационный гарнизон из наступающей армии
                    for u_i in slice {
                        u := &aw.units[u_i]
                        if u.alive == ARMY_ALIVE && u.owner_state == siege_state && u.regulars + u.levies > 2.0 {
                            u.levies   = max(0.0, u.levies * 0.92)
                            u.regulars = max(0.0, u.regulars * 0.94)
                            break
                        }
                    }
                    sg^ = {}
                    aw.outputs[siege_state].war_score_delta += 0.08
                    append(&aw.events, Army_Event{
                        day = aw.cur_day, state_id = siege_state, prov_id = u16(p_idx),
                        kind = .Siege_Won,
                    })
                }
            }
        } else if aw.prov_sieges[p_idx].active {
            aw.prov_sieges[p_idx] = {}
        }
    }

    // 3. Физическое воздействие армий на провинцию пребывания (фураж, грабёж, подавление, мана)
    for u_i in slice {
        u := &aw.units[u_i]
        if u.alive == ARMY_DEAD do continue
        man := army_total_manpower(u)
        if man <= 0.0 do continue

        // Фуражная нагрузка
        need_forage := man * 0.025 * (1.2 - f64(u.env_supply) * 0.6)
        imp.forage_drain += need_forage
        if imp.forage_drain > pv.local_supply_cap {
            imp.unrest_delta += 0.015
        }

        // Мародёрство (низкая дисциплина, долг по жалованью или прямой приказ на грабёж)
        if u.cohesion < 0.35 || u.unpaid_days > 30 || u.order == .Raid_Forage || u.mutinous {
            want_loot := man * (0.04 if u.order == .Raid_Forage else 0.02)
            avail_loot := max(0.0, pv.m_circ_avail - imp.loot_requested)
            grab := min(avail_loot * 0.05, want_loot)
            imp.loot_requested += grab
            u.loot_buffer      += grab
            imp.dev_damage     += 0.002
            imp.unrest_delta   += 0.045
        } else if is_friendly_prov(aw, u.owner_state, pv) {
        // Дисциплинированная армия подавляет бунты и усиливает власть центра
            supp := f32(min(0.8, math.sqrt(man) * 0.06)) * u.cohesion
            if u.order == .Suppress do supp *= 1.6
            imp.repression_power += supp
            imp.unrest_delta     -= supp * 0.03
        }

        if u.battle_mages > 0.0 {
            imp.mana_drain += f32(u.battle_mages * 0.05)
        }
    }
}