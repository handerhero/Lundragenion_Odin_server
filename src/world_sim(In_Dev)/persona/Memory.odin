package persona

import "core:math"

rng_u64 :: #force_inline proc(s: ^u64) -> u64 {
    x := s^
    if x == 0 do x = 0x9E3779B97F4A7C15
    x ~= x << 13
    x ~= x >> 7
    x ~= x << 17
    s^ = x
    return x
}

rng_f32 :: #force_inline proc(s: ^u64) -> f32 {
    return f32(rng_u64(s) >> 40) * (1.0 / 16777216.0)
}

rng_u8 :: #force_inline proc(s: ^u64, lo, hi: u8) -> u8 {
    if hi <= lo do return lo
    return lo + u8(rng_u64(s) % u64(hi - lo + 1))
}

// Треугольное распределение (0..1) для естественного колокола вокруг базиса
rng_bell_f32 :: #force_inline proc(s: ^u64) -> f32 {
    return (rng_f32(s) + rng_f32(s) + rng_f32(s)) * (1.0 / 3.0)
}

persona_resolve :: #force_inline proc(pw: ^Persona_World, ref: Actor_Ref) -> ^Persona {
    if ref.idx == 0xFFFF || int(ref.idx) >= len(pw.actors) do return nil
    p := &pw.actors[ref.idx]
    if p.alive != ACTOR_ALIVE || p.gen != ref.gen do return nil
    return p
}

persona_world_init :: proc(pw: ^Persona_World, reserve_actors, num_provinces: int) {
    pw.actors             = make([dynamic]Persona, 0, reserve_actors)
    pw.free_slots         = make([dynamic]u16, 0, 256)
    pw.roster_buf         = make([dynamic]u16, 0, reserve_actors)
    pw.prov_views         = make([]Prov_Actor_View, num_provinces)
    pw.money_to_prov_circ = make([]f64, num_provinces)
    pw.next_dynasty_id    = 1
}

persona_world_destroy :: proc(pw: ^Persona_World) {
    delete(pw.actors)
    delete(pw.free_slots)
    delete(pw.roster_buf)
    delete(pw.prov_views)
    delete(pw.money_to_prov_circ)
    for s in 0 ..< MAX_STATES do delete(pw.cross_queues[s])
}

// Сублинейная квота элит (сходится к <= 1 из 100 000 при росте населения до 1 млрд)
calc_target_elites :: proc(pop_total: f64, n_prov: int) -> int {
    if pop_total <= 100.0 {
        return clamp(4 + n_prov, 4, 400)
    }
    raw := 3.0 + (pop_total / 100_000.0) * (0.985 + 4.0 / (1.0 + pop_total / 3_000_000.0))
    return clamp(int(math.round(raw)), 4, 10_000)
}

calc_gov_openness :: proc(gov: Gov_Kind, mode: Institutional_Mode, role: Actor_Role) -> f32 {
    op := f32(0.18)
    switch gov {
    case .Merchant_Republic: op = 0.35
    case .Military_Junta:    op = 0.25
    case .Absolute_Monarchy: op = 0.22
    case .Magocracy:         op = 0.20
    case .Theocracy:         op = 0.18
    case .Feudal_Monarchy:   op = 0.10
    case .Noble_Oligarchy:   op = 0.08
    }
    if mode == .Kleptocracy do op *= 0.35
    else if mode == .Totalitarian do op *= 0.45
    if role == .Heir do op *= 0.03 // наследственный бутылочный горлышко: одна семья
    return max(0.005, op)
}

// Базис характеристик от конкуренции на пьедестал истории (ниже население/закрытее лифт -> ниже базис)
calc_selection_quality :: proc(pw: ^Persona_World, state_id: u16, role: Actor_Role, home_prov: u16) -> f32 {
    inp := &pw.inputs[state_id]
    pop := inp.pop_total
    if pop <= 100.0 {
    // Фоллбэк до первого заполнения pop_total
        pop = f64(max(1, pw.country_prov_count[state_id])) * 85_000.0
    }
    openness := calc_gov_openness(inp.gov_type, inp.mode, role)
    pool := pop * f64(openness)
    if role == .Governor || role == .Guildmaster {
        n_pv := max(1, pw.country_prov_count[state_id])
        pool = pool / math.sqrt(f64(n_pv))
    }
    pool = max(250.0, pool)
    q_comp := clamp(f32((math.log10(pool) - 2.4) / 5.6), 0.05, 1.0)

    dev := pw.country_mean_dev[state_id]
    if int(home_prov) < len(pw.prov_views) {
        dev = max(dev * 0.5, pw.prov_views[home_prov].dev_level)
    }
    return clamp(0.70 * q_comp + 0.30 * clamp(dev, 0.0, 1.0), 0.08, 1.0)
}

@(private)
roll_comp_stat :: proc(rng: ^u64, q: f32, heavy_tail: bool) -> u8 {
// Базис плавно сдвигается от ~85 (ранняя глушь) до ~185 (перенаселённая меритократия)
    mean := 65.0 + 120.0 * q
    spread := 45.0 + 25.0 * (1.0 - q * 0.4)
    v := mean + (rng_bell_f32(rng) - 0.5) * 2.0 * spread
    // Редкие статистические выбросы ("самородки истории")
    if heavy_tail && rng_f32(rng) < 0.03 {
        v += 45.0 + rng_f32(rng) * 40.0
    } else if rng_f32(rng) < 0.015 {
        v += 35.0 + rng_f32(rng) * 30.0
    }
    return u8(clamp(int(v), 20, 255))
}

persona_alloc :: proc(
pw: ^Persona_World,
state_id: u16,
role: Actor_Role,
estate: Estate_Kind,
home_prov: u16,
liege: Actor_Ref,
rng: ^u64,
init_wealth := f64(2.0),
dynasty_override := u16(0),
track_minted := true,
) -> Actor_Ref {
    slot: u16
    gen:  u16 = 1
    if len(pw.free_slots) > 0 {
        slot = pop(&pw.free_slots)
        gen  = pw.actors[slot].gen + 1
        if gen == 0 do gen = 1
    } else {
        slot = u16(len(pw.actors))
        append(&pw.actors, Persona{})
    }

    pw.next_id += 1
    if track_minted && init_wealth > 0.0 {
        pw.minted_wealth_total += init_wealth
    }

    dyn_id := dynasty_override
    if dyn_id == 0 {
        dyn_id = pw.next_dynasty_id
        pw.next_dynasty_id += 1
        if pw.next_dynasty_id == 0 do pw.next_dynasty_id = 1
    }

    cult_id := pw.inputs[state_id].primary_culture
    rel_id  := pw.inputs[state_id].primary_religion
    if int(home_prov) < len(pw.prov_views) {
        if pw.prov_views[home_prov].culture_id != 0 do cult_id = pw.prov_views[home_prov].culture_id
        if pw.prov_views[home_prov].religion_id != 0 do rel_id = pw.prov_views[home_prov].religion_id
    }

    q := calc_selection_quality(pw, state_id, role, home_prov)
    comp := roll_comp_stat(rng, q, false)
    intr := roll_comp_stat(rng, q * 0.9, true)
    char := roll_comp_stat(rng, 0.35 + 0.55 * q, true)

    p := &pw.actors[slot]
    p^ = Persona{
        id                   = pw.next_id,
        gen                  = gen,
        state_id             = state_id,
        home_prov_id         = home_prov,
        patron_country       = 0xFFFF,
        dynasty_id           = dyn_id,
        culture_id           = cult_id,
        religion_id          = rel_id,
        species_id           = 0,
        liege                = liege,
        plot_leader          = INVALID_ACTOR,
        own_power            = 1.0,
        prestige             = 15.0 + 35.0 * q,
        infamy               = 0.0,
        wealth               = init_wealth,
        estate               = estate,
        role                 = role,
        age                  = rng_u8(rng, 22, 54),
        max_lifespan         = 72,
        health               = rng_u8(rng, 180, 255),
        loyalty_to_liege     = i8(20 + int(rng_f32(rng) * 65.0)),
        loyalty_to_sovereign = i8(20 + int(rng_f32(rng) * 65.0)),
        ambition             = rng_u8(rng, 35, 240),
        intrigue             = intr,
        honor                = rng_u8(rng, 25, 230),
        competence           = comp,
        charisma             = char,
        corrupt_lvl          = rng_u8(rng, 0, 45),
        fear                 = 12,
        risk_appetite        = rng_u8(rng, 30, 225),
        alive                = ACTOR_ALIVE,
        on_council           = (role == .Sovereign || role == .Heir || role == .Minister || role == .General || role == .Archmage),
    }

    if comp > 205 || char > 215 {
        p.traits += {.Outlier_Genius}
    }

    // Стартовый профиль опыта сдвинут от базиса конкуренции и развития
    exp_base := int(15.0 + 75.0 * q)
    p.exp[Exp_Kind.Admin]    = u8(clamp(exp_base + (25 if (role == .Minister || role == .Governor || role == .Sovereign) else -10) + int(rng_u8(rng, 0, 30)), 0, 255))
    p.exp[Exp_Kind.Military] = u8(clamp(exp_base + (40 if (role == .General || estate == .Military) else -15) + int(rng_u8(rng, 0, 30)), 0, 255))
    p.exp[Exp_Kind.Commerce] = u8(clamp(exp_base + (40 if (role == .Guildmaster || estate == .Merchants) else -10) + int(rng_u8(rng, 0, 30)), 0, 255))
    p.exp[Exp_Kind.Intrigue] = u8(clamp(int(15.0 + 55.0 * q) + int(rng_u8(rng, 0, 35)), 0, 255))
    if role == .Archmage || estate == .Mages {
        p.exp[Exp_Kind.Arcane] = u8(clamp(exp_base + 45 + int(rng_u8(rng, 0, 40)), 10, 255))
        p.max_lifespan = u8(min(240, 80 + int(p.exp[Exp_Kind.Arcane]) / 2))
    }

    // Личная долгосрочная повестка
    switch role {
    case .Sovereign, .Heir:
        p.agenda = .Preserve_Status if p.honor > 120 else .Reform_Realm
    case .Guildmaster:
        p.agenda = .Accumulate_Trade
    case .Archmage:
        p.agenda = .Arcane_Ascension
    case .High_Priest:
        p.agenda = .Zeal_Crusade
    case .Pretender:
        p.agenda = .Usurp_Throne
    case .Viceroy, .Governor, .Minister, .General:
        if estate == .Merchants do p.agenda = .Accumulate_Trade
        else if estate == .Mages do p.agenda = .Arcane_Ascension
        else if p.ambition > 175 do p.agenda = .Usurp_Throne
        else if p.honor > 165 do p.agenda = .Reform_Realm
        else do p.agenda = .Preserve_Status
    }

    for ax in 0 ..< POLICY_AXES {
        p.personal_bias[ax] = i8(-35 + int(rng_f32(rng) * 70.0))
    }
    for &lk in p.links do lk.target = INVALID_ACTOR
    return Actor_Ref{idx = slot, gen = gen}
}

@(private)
push_prov_circ :: #force_inline proc(pw: ^Persona_World, prov_id: u16, amt: f64) {
    if amt <= 0.0 do return
    if int(prov_id) < len(pw.money_to_prov_circ) {
        pw.money_to_prov_circ[prov_id] += amt
    } else if len(pw.money_to_prov_circ) > 0 {
        pw.money_to_prov_circ[0] += amt
    }
}

// Сбор живых родственников / соклановцев внутри страны (для распределения наследства)
@(private)
collect_kin_candidates :: proc(pw: ^Persona_World, dead: ^Persona, dead_ref: Actor_Ref, out_buf: []Actor_Ref) -> int {
    n := 0
    st := dead.state_id
    // 1. Прямые Kin-связи
    for &lk in dead.links {
        if !(.Kin in lk.flags) do continue
        kp := persona_resolve(pw, lk.target)
        if kp == nil || kp.state_id != st || lk.target == dead_ref do continue
        if n < len(out_buf) {
            out_buf[n] = lk.target
            n += 1
        }
    }
    if n >= len(out_buf) do return n

    // 2. Члены той же династии в стране (через roster_buf)
    if dead.dynasty_id != 0 && int(st) < MAX_STATES {
        off := pw.state_offset[st]
        cnt := pw.state_count[st]
        if off + cnt <= len(pw.roster_buf) {
            for idx in pw.roster_buf[off : off + cnt] {
                cand := &pw.actors[idx]
                if cand.alive != ACTOR_ALIVE || cand.dynasty_id != dead.dynasty_id do continue
                cref := Actor_Ref{idx, cand.gen}
                if cref == dead_ref do continue
                dup := false
                for k in 0 ..< n do if out_buf[k] == cref { dup = true; break }
                if !dup && n < len(out_buf) {
                    out_buf[n] = cref
                    n += 1
                }
            }
        }
    }
    return n
}

// Полная ликвидация активов умершего/выбывшего по закону о наследстве (строго 1-поточно, 0.0 cons_err)
settle_and_free_actor :: proc(pw: ^Persona_World, ref: Actor_Ref, treason_confiscate := false, is_demotion := false) {
    if ref.idx == 0xFFFF || int(ref.idx) >= len(pw.actors) do return
    p := &pw.actors[ref.idx]
    if p.alive == ACTOR_DEAD || p.gen != ref.gen do return

    st := int(p.state_id)
    valid_st := st >= 0 && st < MAX_STATES && pw.inputs[st].alive

    // 1. Ликвидация или передача межгосударственного портфеля holdings
    estate_pool := p.wealth
    p.wealth = 0.0

    for &h in p.holdings {
        if h.amount <= 0.0 do continue
        amt := h.amount
        h.amount = 0.0

        hst := int(h.country_id)
        host_valid := hst >= 0 && hst < MAX_STATES && pw.inputs[hst].alive
        at_war_with_host := valid_st && host_valid && pw.inputs[st].has_war_enemy && int(pw.inputs[st].war_enemy_state) == hst

        if is_demotion {
        // При маргинализации доля возвращается в местное обращение региона вложения
            push_prov_circ(pw, h.prov_id, amt)
        } else if host_valid && (at_war_with_host || pw.inputs[hst].mode == .Totalitarian) {
        // Вражеский или тоталитарный хост конфискует 60% капитала в свою казну, 40% остаётся в провинции
            tax := amt * 0.60
            pw.treasury_delta_out[hst] += tax
            push_prov_circ(pw, h.prov_id, amt - tax)
        } else {
        // Обычная репатриация при смерти: 25% оседает в местном обороте региона, 75% идёт в наследственную массу
            local_stay := amt * 0.25
            push_prov_circ(pw, h.prov_id, local_stay)
            estate_pool += (amt - local_stay)
        }
        h.country_id = 0
        h.prov_id = 0
    }

    if estate_pool > 0.0 {
        if is_demotion || !valid_st {
            push_prov_circ(pw, p.home_prov_id, estate_pool)
        } else if treason_confiscate || (pw.inputs[st].mode == .Totalitarian && p.is_plotting) {
        // Конфискация при измене/чистке
            crown_take := estate_pool * 0.75
            pw.treasury_delta_out[st] += crown_take
            push_prov_circ(pw, p.home_prov_id, estate_pool - crown_take)
        } else {
            law := pw.inputs[st].inheritance_law
            kin_buf: [8]Actor_Ref
            n_kin := collect_kin_candidates(pw, p, ref, kin_buf[:])

            switch law {
            case .Primogeniture:
                primary := INVALID_ACTOR
                if p.role == .Sovereign {
                    if hp := persona_resolve(pw, pw.countries[st].heir); hp != nil && pw.countries[st].heir != ref {
                        primary = pw.countries[st].heir
                    }
                }
                if primary == INVALID_ACTOR && n_kin > 0 {
                    primary = kin_buf[0]
                }
                if hp := persona_resolve(pw, primary); hp != nil {
                    inherit := estate_pool * 0.85
                    hp.wealth += inherit
                    push_prov_circ(pw, p.home_prov_id, estate_pool - inherit)
                    // Передача вражды/союзников наследнику по крови
                    for &lk in p.links {
                        if (.Feud in lk.flags || .Ally in lk.flags) && lk.target != primary {
                            persona_upsert_link(pw, primary, lk.target, lk.opinion / 2, lk.flags & {.Feud, .Ally}, max(u8(20), lk.strength / 2))
                        }
                    }
                } else {
                    push_prov_circ(pw, p.home_prov_id, estate_pool)
                }

            case .Gavelkind:
                if n_kin > 0 {
                    kin_total := estate_pool * 0.75
                    each := kin_total / f64(n_kin)
                    distributed := 0.0
                    for k in 0 ..< n_kin {
                        if kp := persona_resolve(pw, kin_buf[k]); kp != nil {
                            kp.wealth += each
                            distributed += each
                        }
                    }
                    push_prov_circ(pw, p.home_prov_id, estate_pool - distributed)
                } else {
                    push_prov_circ(pw, p.home_prov_id, estate_pool)
                }

            case .Crown_Escheat:
                if n_kin > 0 {
                    crown := estate_pool * 0.50
                    kin_share := estate_pool * 0.35
                    if kp := persona_resolve(pw, kin_buf[0]); kp != nil {
                        kp.wealth += crown - crown + kin_share // точный перевод
                        pw.treasury_delta_out[st] += crown
                        push_prov_circ(pw, p.home_prov_id, estate_pool - crown - kin_share)
                    } else {
                        pw.treasury_delta_out[st] += crown
                        push_prov_circ(pw, p.home_prov_id, estate_pool - crown)
                    }
                } else {
                    crown := estate_pool * 0.70
                    pw.treasury_delta_out[st] += crown
                    push_prov_circ(pw, p.home_prov_id, estate_pool - crown)
                }

            case .Guild_Trust:
                peers: [4]Actor_Ref
                n_peers := 0
                off := pw.state_offset[st]
                cnt := pw.state_count[st]
                if off + cnt <= len(pw.roster_buf) {
                    for idx in pw.roster_buf[off : off + cnt] {
                        cand := &pw.actors[idx]
                        if cand.alive != ACTOR_ALIVE || cand.estate != p.estate do continue
                        cref := Actor_Ref{idx, cand.gen}
                        if cref == ref do continue
                        peers[n_peers] = cref
                        n_peers += 1
                        if n_peers >= len(peers) do break
                    }
                }
                spent := 0.0
                if n_peers > 0 {
                    pool_p := estate_pool * 0.45
                    each := pool_p / f64(n_peers)
                    for k in 0 ..< n_peers {
                        if pp := persona_resolve(pw, peers[k]); pp != nil {
                            pp.wealth += each
                            spent += each
                        }
                    }
                }
                if n_kin > 0 {
                    if kp := persona_resolve(pw, kin_buf[0]); kp != nil {
                        k_amt := estate_pool * 0.30
                        kp.wealth += k_amt
                        spent += k_amt
                    }
                }
                push_prov_circ(pw, p.home_prov_id, estate_pool - spent)
            }
        }
    }

    p.alive = ACTOR_DEAD
    append(&pw.free_slots, ref.idx)
}

// Безопасный однопоточный kill (для внешнего кода и flush)
persona_kill :: proc(pw: ^Persona_World, ref: Actor_Ref) {
    settle_and_free_actor(pw, ref, false, false)
}

// Потокобезопасная пометка смерти внутри параллельного persona_step_country
mark_actor_dying_parallel :: proc(pw: ^Persona_World, state_id: int, ref: Actor_Ref, treason := false) {
    p := persona_resolve(pw, ref)
    if p == nil do return
    p.alive = ACTOR_DYING
    append(&pw.cross_queues[state_id], Cross_Action{
        kind       = .Settle_Death_Estate,
        actor      = ref,
        country_id = u16(state_id),
        packed_u32 = 1 if treason else 0,
    })
}

// Полный аудит денег в подсистеме персоналий (liquid + holdings + prov_circ)
persona_compute_wealth_total :: proc(pw: ^Persona_World) -> f64 {
    tot := 0.0
    for &p in pw.actors {
        if p.alive != ACTOR_DEAD {
            tot += p.wealth
            for &h in p.holdings {
                if h.amount > 0.0 do tot += h.amount
            }
        }
    }
    for v in pw.money_to_prov_circ do tot += v
    return tot
}

persona_upsert_link :: proc(pw: ^Persona_World, a_ref, b_ref: Actor_Ref, op_delta: i8, add_flags: Link_Flags, strength: u8) {
    if a_ref == b_ref do return
    pa := persona_resolve(pw, a_ref)
    if pa == nil || persona_resolve(pw, b_ref) == nil do return

    empty_i := -1
    weak_i  := -1
    weak_sc := 9999

    for i in 0 ..< MAX_ACTOR_LINKS {
        lk := &pa.links[i]
        if lk.target == b_ref {
            lk.opinion = i8(clamp(int(lk.opinion) + int(op_delta), -127, 127))
            lk.flags  += add_flags
            lk.strength = max(lk.strength, strength)
            return
        }
        if lk.target == INVALID_ACTOR || persona_resolve(pw, lk.target) == nil {
            if empty_i < 0 do empty_i = i
        } else {
            sc := int(lk.strength) + (500 if (.Kin in lk.flags || .Feud in lk.flags) else 0)
            if sc < weak_sc { weak_sc = sc; weak_i = i }
        }
    }

    slot := empty_i if empty_i >= 0 else weak_i
    if slot >= 0 {
        pa.links[slot] = Actor_Link{
            target   = b_ref,
            opinion  = op_delta,
            flags    = add_flags,
            strength = strength,
        }
    }
}

persona_init_country :: proc(pw: ^Persona_World, state_id: int, gov: Gov_Kind, state_provs: []u16, seed: u64, init_wealth := f64(2.0)) {
    cs := &pw.countries[state_id]
    cs.rng_state = seed ~ (u64(state_id + 1) * 0x94D049BB133111EB)
    cs.active    = true
    r := &cs.rng_state

    n_prov   := len(state_provs)
    cap_prov := state_provs[0] if n_prov > 0 else u16(0)
    pw.country_prov_count[state_id] = n_prov

    lead_est := Estate_Kind.Crown_Admin
    if gov == .Merchant_Republic do lead_est = .Merchants
    else if gov == .Theocracy    do lead_est = .Clergy
    else if gov == .Magocracy    do lead_est = .Mages
    else if gov == .Military_Junta do lead_est = .Military

    sov  := persona_alloc(pw, u16(state_id), .Sovereign, lead_est, cap_prov, INVALID_ACTOR, r)
    royal_dyn := pw.actors[sov.idx].dynasty_id
    heir := persona_alloc(pw, u16(state_id), .Heir, lead_est, cap_prov, sov, r, 1.5, royal_dyn)
    cs.sovereign = sov
    cs.heir      = heir
    persona_upsert_link(pw, sov, heir, 70, {.Kin}, 200)
    persona_upsert_link(pw, heir, sov, 70, {.Kin}, 200)

    if n_prov <= 2 {
        roles := [3]Actor_Role{.Guildmaster, .High_Priest, .General}
        ests  := [3]Estate_Kind{.Merchants, .Clergy, .Military}
        for k in 0 ..< 3 {
            pv := state_provs[k % max(1, n_prov)] if n_prov > 0 else u16(0)
            _ = persona_alloc(pw, u16(state_id), roles[k], ests[k], pv, sov, r)
        }
        return
    }

    council_n := clamp(2 + n_prov / 20, 3, 8)
    for k in 0 ..< council_n {
        role := Actor_Role.Minister
        est  := Estate_Kind(k % ESTATE_COUNT)
        if k == 1 { role = .General; est = .Military }
        else if k == 2 && gov == .Magocracy { role = .Archmage; est = .Mages }
        else if k == 3 && gov == .Merchant_Republic { role = .Guildmaster; est = .Merchants }
        _ = persona_alloc(pw, u16(state_id), role, est, cap_prov, sov, r)
    }

    viceroys: [dynamic]Actor_Ref
    defer delete(viceroys)
    if n_prov >= 16 {
        n_vic := clamp(n_prov / 16, 2, 24)
        for v in 0 ..< n_vic {
            vpv := state_provs[(v * n_prov) / n_vic]
            vref := persona_alloc(pw, u16(state_id), .Viceroy, .High_Nobility, vpv, sov, r)
            append(&viceroys, vref)
        }
    }

    step := 1 if n_prov <= 180 else 2
    for idx := 0; idx < n_prov; idx += step {
        pv := state_provs[idx]
        liege := sov
        if len(viceroys) > 0 {
            liege = viceroys[(idx * len(viceroys)) / n_prov]
        }
        est := Estate_Kind.High_Nobility
        switch gov {
        case .Absolute_Monarchy:
            est = .Crown_Admin if (idx % 3 != 0) else .High_Nobility
        case .Merchant_Republic:
            est = .Merchants if (idx % 3 != 0) else .High_Nobility
        case .Theocracy:
            est = .Clergy if (idx % 3 != 0) else .High_Nobility
        case .Magocracy:
            est = .Mages if (idx % 3 != 0) else .High_Nobility
        case .Military_Junta:
            est = .Military if (idx % 3 != 0) else .High_Nobility
        case .Feudal_Monarchy, .Noble_Oligarchy:
            if idx % 5 == 0 do est = .Merchants
            else if idx % 15 == 0 do est = .Mages
        }
        _ = persona_alloc(pw, u16(state_id), .Governor, est, pv, liege, r)
    }
}

persona_on_province_captured :: proc(pw: ^Persona_World, prov_id: u16, old_state, new_state: u16) {
    new_sov := pw.countries[new_state].sovereign
    for i in 0 ..< len(pw.actors) {
        p := &pw.actors[i]
        if p.alive != ACTOR_ALIVE || p.state_id != old_state || p.home_prov_id != prov_id do continue
        if p.role == .Sovereign || p.role == .Heir || p.role == .Minister do continue

        p.state_id             = new_state
        p.liege                = new_sov
        p.loyalty_to_liege     = -65
        p.loyalty_to_sovereign = -75
        p.on_council           = false
    }
}

persona_rebuild_rosters :: proc(pw: ^Persona_World) {
    pw.state_count        = {}
    pw.state_offset       = {}
    pw.country_mean_dev   = {}
    pw.country_prov_count = {}
    pw.trade_hub_prov     = {}

    best_hub_val: [MAX_STATES]f32
    for i in 0 ..< len(pw.prov_views) {
        pv := &pw.prov_views[i]
        s := int(pv.owner_state)
        if s >= MAX_STATES do continue
        pw.country_prov_count[s] += 1
        pw.country_mean_dev[s] += pv.dev_level
        hub_sc := pv.value_score + pv.dev_level * 0.5
        if hub_sc > best_hub_val[s] {
            best_hub_val[s] = hub_sc
            pw.trade_hub_prov[s] = u16(i)
        }
    }
    for s in 0 ..< MAX_STATES {
        if pw.country_prov_count[s] > 0 {
            pw.country_mean_dev[s] /= f32(pw.country_prov_count[s])
        }
    }

    for &p in pw.actors {
        if p.alive == ACTOR_ALIVE && int(p.state_id) < MAX_STATES {
            pw.state_count[p.state_id] += 1
        }
    }
    total := 0
    for s in 0 ..< MAX_STATES {
        pw.state_offset[s] = total
        total += pw.state_count[s]
        pw.state_count[s] = 0
    }
    resize(&pw.roster_buf, total)
    for i in 0 ..< len(pw.actors) {
        p := &pw.actors[i]
        if p.alive != ACTOR_ALIVE || int(p.state_id) >= MAX_STATES do continue
        s   := int(p.state_id)
        pos := pw.state_offset[s] + pw.state_count[s]
        pw.roster_buf[pos] = u16(i)
        pw.state_count[s] += 1
    }
}