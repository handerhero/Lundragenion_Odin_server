package persona

import "core:math"

@(private)
emit_event :: proc(out: ^Persona_To_Country, kind: Persona_Event_Kind, prov: u16, actor: Actor_Ref, dest := u16(0), amt := f64(0)) {
    if kind == .None do return
    if int(out.event_count) < MAX_COUNTRY_EVENTS {
        out.events[out.event_count] = Persona_Event{
            kind        = kind,
            origin_prov = prov,
            dest_state  = dest,
            actor       = actor,
            amount      = amt,
        }
        out.event_count += 1
    }
    // Совместимость со скалярным last_event: критические события не затираются мелкими
    if out.last_event == .None || kind == .Coup_Success || kind == .Totalitarian_Takeover || kind == .Viceroy_Revolt || kind == .Sovereign_Died {
        out.last_event        = kind
        out.event_origin_prov = prov
        out.dest_country_id   = dest
        if kind == .Coup_Success || kind == .Totalitarian_Takeover || kind == .Viceroy_Revolt {
            out.rebel_leader = actor
        }
    }
}

@(private)
actor_total_holdings :: #force_inline proc(p: ^Persona) -> f64 {
    tot := 0.0
    for &h in p.holdings do if h.amount > 0.0 do tot += h.amount
    return tot
}

persona_calc_actor_pref :: proc(p: ^Persona, provs: []Prov_Actor_View, axis: Policy_Axis) -> f32 {
    base := f32(0.15)
    if int(p.home_prov_id) < len(provs) {
        base = provs[p.home_prov_id].policy_wish[axis]
    }
    personal := f32(p.personal_bias[axis]) / 254.0
    role_adj := f32(0.0)
    switch axis {
    case .Tax_Extraction:
        if p.role == .Sovereign || p.role == .Minister do role_adj = +0.04
        if p.role == .Guildmaster do role_adj = -0.05
    case .Military_Budget:
        if p.estate == .Military || p.role == .General do role_adj = +0.16
        if p.agenda == .Zeal_Crusade do role_adj += 0.06
    case .Mage_Autonomy:
        if p.estate == .Mages || p.role == .Archmage do role_adj = +0.30
        if p.estate == .Clergy do role_adj = -0.15
    case .Trade_Tariffs:
        if p.estate == .Merchants || p.role == .Guildmaster do role_adj = -0.08
        if actor_total_holdings(p) > 3.0 do role_adj -= 0.07 // транснациональные олигархи против барьеров
    case .Enforcement:
        if p.estate == .Military do role_adj = +0.15
    }
    return clamp(base + personal * 0.25 + role_adj, 0.01, 0.90)
}

@(private)
promote_sovereign :: proc(pw: ^Persona_World, state_id: int, roster: []u16) {
    cs    := &pw.countries[state_id]
    old_m := cs.sovereign

    old_dyn := u16(0)
    if om := persona_resolve(pw, old_m); om != nil {
        old_dyn = om.dynasty_id
    }

    new_m := INVALID_ACTOR
    if persona_resolve(pw, cs.heir) != nil && cs.heir != old_m {
        new_m = cs.heir
    } else {
        best_sc := f32(-1.0)
        for idx in roster {
            p := &pw.actors[idx]
            if p.alive != ACTOR_ALIVE do continue
            ref := Actor_Ref{idx, p.gen}
            if ref == old_m do continue
            dyn_bonus := f32(2.5) if (old_dyn != 0 && p.dynasty_id == old_dyn) else f32(0.0)
            sc := p.subtree_power + f32(p.competence) * 0.02 + p.prestige * 0.01 + dyn_bonus
            if sc > best_sc { best_sc = sc; new_m = ref }
        }
    }

    // Потокобезопасная пометка смерти (раздел наследства пройдёт в flush!)
    mark_actor_dying_parallel(pw, state_id, old_m, false)
    if new_m == INVALID_ACTOR do return

    new_dyn := u16(0)
    if nm := persona_resolve(pw, new_m); nm != nil {
        nm.role       = .Sovereign
        nm.liege      = INVALID_ACTOR
        nm.on_council = true
        cs.sovereign  = new_m
        new_dyn       = nm.dynasty_id

        comp_f := f32(nm.competence) / 255.0
        coron_shock := i32(-35.0 * (1.0 - comp_f) - (15.0 if nm.age < 26 else 0.0))
        for idx in roster {
            p := &pw.actors[idx]
            ref := Actor_Ref{idx, p.gen}
            if p.alive != ACTOR_ALIVE || ref == new_m do continue
            if p.liege == old_m || p.liege == INVALID_ACTOR do p.liege = new_m
            p.fear = u8(int(p.fear) / 2)
            shock := coron_shock
            if new_dyn != 0 && p.dynasty_id == new_dyn do shock /= 2
            p.loyalty_to_sovereign = i8(clamp(int(p.loyalty_to_sovereign) + int(shock), -127, 127))
        }
    }

    // Поиск нового наследника: приоритет своей династии/крови, а не случайному юнцу со стороны
    best_h   := INVALID_ACTOR
    best_hsc := f32(-1e9)
    for idx in roster {
        p := &pw.actors[idx]
        if p.alive != ACTOR_ALIVE do continue
        ref := Actor_Ref{idx, p.gen}
        if ref == new_m do continue
        if p.liege == old_m || p.liege == INVALID_ACTOR {
            p.liege = new_m
        }
        sc := f32(100.0) - f32(p.age)
        if new_dyn != 0 && p.dynasty_id == new_dyn do sc += 500.0
        if p.estate == .Crown_Admin || p.estate == .High_Nobility do sc += 40.0
        if sc > best_hsc {
            best_hsc = sc
            best_h   = ref
        }
    }
    if bh := persona_resolve(pw, best_h); bh != nil {
        bh.role       = .Heir
        bh.on_council = true
        cs.heir       = best_h
        persona_upsert_link(pw, new_m, best_h, 55, {.Kin}, 180)
        persona_upsert_link(pw, best_h, new_m, 55, {.Kin}, 180)
    }
}

persona_step_country :: proc(pw: ^Persona_World, state_id: int, day: u32) {
    inp := &pw.inputs[state_id]
    out := &pw.outputs[state_id]
    cs  := &pw.countries[state_id]
    out^ = {}
    if !inp.alive || !cs.active do return

    off := pw.state_offset[state_id]
    cnt := pw.state_count[state_id]
    if cnt == 0 do return
    roster := pw.roster_buf[off : off + cnt]
    r := &cs.rng_state

    if persona_resolve(pw, cs.sovereign) == nil {
        promote_sovereign(pw, state_id, roster)
    }
    sov_p := persona_resolve(pw, cs.sovereign)
    if sov_p == nil do return

    // 1. Обновление веса (с учётом капитала, военного опыта, магии, престижа), опыта и страха
    gain_exp := (day % 30) == 0 && day > 0
    for idx in roster {
        p := &pw.actors[idx]
        if p.alive != ACTOR_ALIVE do continue
        pv_pow := f32(1.0)
        if int(p.home_prov_id) < len(pw.prov_views) && int(pw.prov_views[p.home_prov_id].owner_state) == state_id {
            pv_pow = max(0.3, pw.prov_views[p.home_prov_id].power_score)
        }

        char_mult := 0.80 + 0.45 * (f32(p.charisma) / 255.0)
        role_mult := f32(2.0) if p.role == .Sovereign else (f32(1.4) if p.on_council else f32(1.0))

        tot_cap := max(0.0, p.wealth + actor_total_holdings(p))
        cap_mult := 1.0 + 0.14 * f32(math.ln(1.0 + tot_cap))

        skill_mult := f32(1.0)
        if p.role == .General || p.estate == .Military {
            skill_mult += 0.35 * (f32(p.exp[Exp_Kind.Military]) / 255.0)
        } else if p.role == .Archmage || p.estate == .Mages {
            skill_mult += 0.45 * (f32(p.exp[Exp_Kind.Arcane]) / 255.0)
        } else {
            skill_mult += 0.20 * (f32(p.exp[Exp_Kind.Admin]) / 255.0)
        }

        p.own_power     = pv_pow * role_mult * char_mult * cap_mult * skill_mult * (1.0 + clamp(p.prestige, 0.0, 200.0) * 0.002)
        p.subtree_power = p.own_power

        if p.fear > 0 && (day & 3) == 0 {
            decay := max(1, int(p.fear) / 160)
            p.fear = u8(max(0, int(p.fear) - decay))
        }
        if gain_exp {
            switch p.role {
            case .Minister, .Governor, .Sovereign:
                if p.exp[Exp_Kind.Admin] < 255 do p.exp[Exp_Kind.Admin] += 1
            case .General:
                if p.exp[Exp_Kind.Military] < 255 && (inp.at_war || rng_f32(r) < 0.35) {
                    p.exp[Exp_Kind.Military] += 1
                    if inp.at_war && p.prestige < 240.0 do p.prestige += 0.6
                }
            case .Guildmaster:
                if p.exp[Exp_Kind.Commerce] < 255 do p.exp[Exp_Kind.Commerce] += 1
            case .Archmage:
                if p.exp[Exp_Kind.Arcane] < 255 do p.exp[Exp_Kind.Arcane] += 1
                p.max_lifespan = u8(min(240, max(int(p.max_lifespan), 80 + int(p.exp[Exp_Kind.Arcane]) / 2)))
            case .Viceroy, .Heir, .High_Priest, .Pretender:
                if p.exp[Exp_Kind.Intrigue] < 255 && rng_f32(r) < 0.40 do p.exp[Exp_Kind.Intrigue] += 1
            }
        }
    }

    // 2. Иерархическая агрегация силы
    for idx in roster {
        p := &pw.actors[idx]
        if p.alive != ACTOR_ALIVE || p.liege == INVALID_ACTOR || p.liege == cs.sovereign do continue
        if lp := persona_resolve(pw, p.liege); lp != nil && int(lp.state_id) == state_id {
            if p.loyalty_to_liege > -20 do lp.subtree_power += p.own_power * 0.75
        }
    }

    // 3. Лояльность, сословия, военный/магический вес, и поиск слабейшего для нисходящего потока
    est_pow, est_gri, est_cnt: [ESTATE_COUNT]f32
    weighted_pref, mon_pref: [POLICY_AXES]f32
    tot_w, loyal_w, klepto_w := f32(0.0), f32(0.0), f32(0.0)
    mil_cmd_sum, mil_w_sum   := f32(0.0), f32(0.0)
    arc_pow_sum, arc_w_sum   := f32(0.0), f32(0.0)

    weakest_ref   := INVALID_ACTOR
    weakest_hold  := f32(1e9)
    weakest_hon_k := INVALID_ACTOR // для отрицательного отбора при гниении

    for ax in 0 ..< POLICY_AXES {
        mon_pref[ax] = persona_calc_actor_pref(sov_p, pw.prov_views, Policy_Axis(ax))
    }

    sov_charisma := (f32(sov_p.charisma) / 255.0 - 0.5) * 0.28
    sov_infamy   := clamp(sov_p.infamy * 0.0025, 0.0, 0.35)
    macro_util   := (inp.mean_w_real - 0.99) * 2.2 + (inp.legitimacy - 0.62) * 1.15 - inp.mean_unrest * 1.30 + sov_charisma - sov_infamy

    for idx in roster {
        p := &pw.actors[idx]
        if p.alive != ACTOR_ALIVE do continue
        ref := Actor_Ref{idx, p.gen}

        pv_unr := f32(0.05)
        pv_cult, pv_rel := p.culture_id, p.religion_id
        if int(p.home_prov_id) < len(pw.prov_views) {
            pv_unr = pw.prov_views[p.home_prov_id].unrest
            if pw.prov_views[p.home_prov_id].culture_id != 0 do pv_cult = pw.prov_views[p.home_prov_id].culture_id
            if pw.prov_views[p.home_prov_id].religion_id != 0 do pv_rel = pw.prov_views[p.home_prov_id].religion_id
        }

        // Проверка: не воюет ли держава со страной, где у олигарха размазан капитал
        foreign_stake_pen := f32(0.0)
        for &h in p.holdings {
            if h.amount > 0.5 && inp.has_war_enemy && h.country_id == inp.war_enemy_state {
                foreign_stake_pen -= 0.22
                break
            }
        }

        if ref != cs.sovereign {
            pol_gap := f32(0.0)
            for ax in 0 ..< POLICY_AXES {
                pol_gap += abs(persona_calc_actor_pref(p, pw.prov_views, Policy_Axis(ax)) - inp.current_policy[ax])
            }
            amb_f := f32(p.ambition) / 255.0
            envy  := (-0.22 * amb_f) if (p.ambition > 165 && p.subtree_power > sov_p.own_power * 0.30) else f32(0.0)
            ext   := f32(-0.35) if (p.patron_country != 0xFFFF && int(p.patron_country) != state_id) else f32(0.0)
            cult_pen := f32(-0.12) if (inp.primary_culture != 0 && p.culture_id != inp.primary_culture && pv_cult == p.culture_id) else f32(0.0)
            rel_pen  := f32(-0.12) if (inp.primary_religion != 0 && p.religion_id != inp.primary_religion && pv_rel == p.religion_id) else f32(0.0)

            sov_link_bonus := f32(0.0)
            for &lk in p.links {
                if lk.target == cs.sovereign {
                    sov_link_bonus += f32(lk.opinion) / 360.0
                    if .Kin in lk.flags  do sov_link_bonus += 0.25
                    if .Feud in lk.flags do sov_link_bonus -= 0.55
                }
            }

            tgt_f  := clamp(0.48 + macro_util - pol_gap * 0.72 - pv_unr * 0.45 + envy + ext + foreign_stake_pen + cult_pen + rel_pen + sov_link_bonus, -1.0, 1.0)
            tgt_i8 := tgt_f * 127.0
            delta_f := 0.025 * (tgt_i8 - f32(p.loyalty_to_sovereign)) + (rng_f32(r) * 2.0 - 1.0) * 0.65
            step := i32(delta_f)
            frac := delta_f - f32(step)
            if frac > 0 && rng_f32(r) < frac do step += 1
            else if frac < 0 && rng_f32(r) < -frac do step -= 1

            p.loyalty_to_sovereign = i8(clamp(i32(p.loyalty_to_sovereign) + step, -127, 127))
            if p.liege == cs.sovereign do p.loyalty_to_liege = p.loyalty_to_sovereign
        }

        w := max(0.05, p.own_power)
        tot_w += w
        if p.corrupt_lvl >= 110 do klepto_w += w
        e := int(p.estate)
        est_pow[e] += w
        est_cnt[e] += w
        if p.loyalty_to_sovereign < 0 do est_gri[e] += (f32(-p.loyalty_to_sovereign) / 127.0) * w
        if p.loyalty_to_sovereign >= 12 || p.fear > 115 do loyal_w += w

        if p.role == .General || p.estate == .Military {
            mil_cmd_sum += (f32(p.competence) * 0.5 + f32(p.exp[Exp_Kind.Military]) * 0.5) / 255.0 * w
            mil_w_sum   += w
        }
        if p.role == .Archmage || p.estate == .Mages {
            arc_pow_sum += (f32(p.competence) * 0.4 + f32(p.exp[Exp_Kind.Arcane]) * 0.6) / 255.0 * w
            arc_w_sum   += w
        }

        for ax in 0 ..< POLICY_AXES {
            weighted_pref[ax] += persona_calc_actor_pref(p, pw.prov_views, Policy_Axis(ax)) * w
        }

        // Оценка "удержания на пьедестале" для нисходящего потока
        if ref != cs.sovereign && ref != cs.heir {
            link_cnt := 0
            for &lk in p.links do if lk.target != INVALID_ACTOR do link_cnt += 1
            title_inertia := f32(1.4) if p.on_council else (f32(0.8) if p.role == .Viceroy else f32(0.25))
            hold_sc := p.own_power + f32(math.ln(1.0 + max(0.0, p.wealth + actor_total_holdings(p)))) * 0.45 + f32(link_cnt) * 0.12 + title_inertia + p.prestige * 0.008
            if hold_sc < weakest_hold {
                weakest_hold = hold_sc
                weakest_ref  = ref
            }
            if p.honor > 155 && p.corrupt_lvl < 60 && !p.on_council {
                weakest_hon_k = ref
            }
        }
    }

    out.klepto_ratio     = klepto_w / max(0.01, tot_w)
    out.military_command = clamp(0.65 + 0.70 * (mil_cmd_sum / max(0.01, mil_w_sum)), 0.50, 1.45) if mil_w_sum > 0.0 else 0.85
    out.arcane_power     = clamp(0.50 + 0.90 * (arc_pow_sum / max(0.01, arc_w_sum)), 0.30, 1.60) if arc_w_sum > 0.0 else 0.50

    // 4. Политический выбор
    norm_w := max(0.01, tot_w)
    for ax in 0 ..< POLICY_AXES {
        avg_w := weighted_pref[ax] / norm_w
        switch inp.decision_rule {
        case .Monarch_Unilateral:
            blend := clamp(0.18 + inp.psi * 0.65, 0.18, 0.85)
            out.policy_target[ax] = (1.0 - blend) * mon_pref[ax] + blend * avg_w
        case .Weighted_Median:
            out.policy_target[ax] = avg_w
        case .Veto_Players:
            cur    := inp.current_policy[ax]
            vetoed := false
            for idx in roster {
                p := &pw.actors[idx]
                if p.alive != ACTOR_ALIVE do continue
                if p.subtree_power / norm_w > 0.12 && p.loyalty_to_sovereign < -20 {
                    if abs(persona_calc_actor_pref(p, pw.prov_views, Policy_Axis(ax)) - cur) > 0.18 {
                        vetoed = true; break
                    }
                }
            }
            out.policy_target[ax] = cur if vetoed else avg_w
        case .Council_Majority:
            vf, va := f32(0.0), f32(0.0)
            cur := inp.current_policy[ax]
            for idx in roster {
                p := &pw.actors[idx]
                if p.alive != ACTOR_ALIVE || !p.on_council do continue
                if persona_calc_actor_pref(p, pw.prov_views, Policy_Axis(ax)) >= cur do vf += p.subtree_power
                else do va += p.subtree_power
            }
            out.policy_target[ax] = clamp(cur + (0.02 if vf >= va else -0.02), 0.02, 0.90)
        }
    }

    // 5. Раз в 15 дней: КОРРУПЦИЯ / МЕЖГОС. КАПИТАЛ / ГРАФ СВЯЗЕЙ / БЕГСТВО / ИНТРИГИ / ПЕРЕВОРОТЫ
    if (day % 15) == 0 && cnt >= 3 {
        own_appeal := pw.appeals[state_id].appeal_score
        best_dest  := -1
        best_app   := own_appeal + 0.18
        for ds in 0 ..< MAX_STATES {
            if ds == state_id || !pw.appeals[ds].alive do continue
            if pw.appeals[ds].appeal_score > best_app {
                best_app  = pw.appeals[ds].appeal_score
                best_dest = ds
            }
        }

        // Поиск лучшей цели для размазывания капитала по межгосударственному региону
        best_trade_ds := -1
        best_trade_sc := f32(0.0)
        for ds in 0 ..< MAX_STATES {
            if ds == state_id || !pw.appeals[ds].alive do continue
            if inp.has_war_enemy && int(inp.war_enemy_state) == ds do continue
            if pw.inputs[ds].mode == .Totalitarian do continue
            reg_bonus := f32(0.45) if (inp.region_id != 0 && pw.inputs[ds].region_id == inp.region_id) else f32(0.0)
            low_tar   := 1.0 - pw.inputs[ds].current_policy[Policy_Axis.Trade_Tariffs]
            sc := pw.appeals[ds].appeal_score + reg_bonus + low_tar * 0.40 - pw.appeals[ds].rot_index * 0.50
            if sc > best_trade_sc {
                best_trade_sc = sc
                best_trade_ds = ds
            }
        }

        best_klepto_tot := INVALID_ACTOR
        best_tot_score  := f32(0.0)

        for idx in roster {
            p := &pw.actors[idx]
            if p.alive != ACTOR_ALIVE do continue
            ref := Actor_Ref{idx, p.gen}
            if ref == cs.sovereign || p.role == .Heir do continue

            is_oligarch := (p.estate == .Merchants || p.estate == .High_Nobility || p.role == .Guildmaster || p.role == .Minister)
            is_corrupt  := p.corrupt_lvl >= 110

            // 5.1 Распил казны
            if is_corrupt && (inp.rot_index > 0.25 || inp.mode == .Kleptocracy) && inp.treasury > 5.0 {
                skim := f64(0.002 + 0.004 * (f32(p.exp[Exp_Kind.Admin]) / 255.0)) * inp.treasury * 0.08
                if skim > 0.05 && rng_f32(r) < 0.25 {
                    append(&pw.cross_queues[state_id], Cross_Action{
                        kind = .Embezzle_Treasury, actor = ref, country_id = u16(state_id), amount = skim,
                    })
                }
            }

            // 5.2 Заражение коррупцией при гниении
            if is_oligarch && !is_corrupt && inp.rot_index > 0.34 && p.honor < 135 {
                p_corrupt := (inp.rot_index - 0.30) * (1.0 - f32(p.honor) / 255.0) * 0.14
                if rng_f32(r) < p_corrupt {
                    p.corrupt_lvl = u8(min(255, int(p.corrupt_lvl) + 45))
                }
            }

            // 5.3 РАЗМАЗЫВАНИЕ КАПИТАЛА ПО МЕЖГОСУДАРСТВЕННОМУ РЕГИОНУ (для барыг, олигархов и клептократов)
            if (is_oligarch || is_corrupt) && best_trade_ds >= 0 && p.wealth > 4.5 && rng_f32(r) < 0.10 {
            // Ищем целевую провинцию (торговый хаб или столица выбранной страны)
                tpv := pw.trade_hub_prov[best_trade_ds]
                if tpv == 0 do tpv = pw.appeals[best_trade_ds].capital_prov
                deploy_amt := min(p.wealth * 0.22, 25.0)
                if deploy_amt > 0.5 {
                    append(&pw.cross_queues[state_id], Cross_Action{
                        kind       = .Deploy_Holding,
                        actor      = ref,
                        country_id = u16(best_trade_ds),
                        prov_id    = tpv,
                        amount     = deploy_amt,
                    })
                }
            }

            // Проверка уже размещённых активов: возврат из гниющей страны или конфискация врагом/тоталитаризмом
            for hi in 0 ..< MAX_HOLDINGS {
                h := &p.holdings[hi]
                if h.amount <= 0.0 do continue
                hst := int(h.country_id)
                if hst >= MAX_STATES || !pw.appeals[hst].alive do continue
                if (inp.has_war_enemy && int(inp.war_enemy_state) == hst) || pw.inputs[hst].mode == .Totalitarian {
                    if rng_f32(r) < 0.18 {
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind       = .Seize_Holding,
                            actor      = ref,
                            country_id = u16(hst),
                            prov_id    = h.prov_id,
                            packed_u32 = u32(hi),
                        })
                        emit_event(out, .Foreign_Asset_Seized, h.prov_id, ref, u16(hst), h.amount)
                    }
                } else if pw.appeals[hst].rot_index > 0.52 && rng_f32(r) < 0.20 {
                    append(&pw.cross_queues[state_id], Cross_Action{
                        kind       = .Repatriate_Holding,
                        actor      = ref,
                        packed_u32 = u32(hi),
                    })
                }
            }

            // 5.4 Инвестиция в родную провинцию (богач строит базу влияния)
            if p.wealth > 8.0 && (p.agenda == .Accumulate_Trade || .Patron_Builder in p.traits || rng_f32(r) < 0.025) {
                inv := min(p.wealth * 0.15, 12.0)
                if inv > 1.0 && rng_f32(r) < 0.06 {
                    p.traits += {.Patron_Builder}
                    p.prestige += 3.5
                    append(&pw.cross_queues[state_id], Cross_Action{
                        kind = .Invest_Province, actor = ref, country_id = u16(state_id), prov_id = p.home_prov_id, amount = inv,
                    })
                    emit_event(out, .Province_Invested, p.home_prov_id, ref, u16(state_id), inv)
                }
            }

            // 5.5 Бегство в успешную страну (олигарх предпочитает страну, где у него уже лежат активы!)
            if (is_oligarch || is_corrupt) && (p.wealth + actor_total_holdings(p)) > 3.0 {
                pref_dest := best_dest
                best_h_amt := 0.0
                for &h in p.holdings {
                    if h.amount > best_h_amt && int(h.country_id) != state_id && int(h.country_id) < MAX_STATES && pw.appeals[h.country_id].alive {
                        if pw.appeals[h.country_id].appeal_score > own_appeal + 0.05 {
                            best_h_amt = h.amount
                            pref_dest  = int(h.country_id)
                        }
                    }
                }
                if pref_dest >= 0 {
                    flee_urg := f32(0.0)
                    if !is_corrupt && (inp.rot_index > 0.42 || inp.mode == .Totalitarian) {
                        flee_urg = (inp.rot_index - 0.35) * (0.4 + 0.6 * f32(p.exp[Exp_Kind.Commerce]) / 255.0)
                    } else if is_corrupt && inp.rot_index > 0.56 {
                        flee_urg = (inp.rot_index - 0.48) * 0.9
                    }
                    if best_h_amt > 1.0 do flee_urg *= 1.35 // легче бежать, когда капитал уже выведен!
                    if flee_urg > 0.0 && rng_f32(r) < flee_urg * 0.045 {
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind = .Flee_To_Country, actor = ref, country_id = u16(pref_dest),
                        })
                        emit_event(out, .Oligarch_Fled, p.home_prov_id, ref, u16(pref_dest))
                        continue
                    }
                }
            }

            // 5.6 Живой граф связей: союзы, соперничество, компромат (Blackmail), подкупы
            if cnt >= 4 && rng_f32(r) < 0.06 {
                other_idx := roster[int(rng_u64(r) % u64(cnt))]
                op := &pw.actors[other_idx]
                other_ref := Actor_Ref{other_idx, op.gen}
                if op.alive == ACTOR_ALIVE && other_ref != ref {
                // Совпадение взглядов -> союз / наставничество
                    same_est := op.estate == p.estate
                    if same_est && p.loyalty_to_sovereign * op.loyalty_to_sovereign > 0 {
                        persona_upsert_link(pw, ref, other_ref, 14, {.Ally}, 90)
                        persona_upsert_link(pw, other_ref, ref, 14, {.Ally}, 90)
                        if p.competence > op.competence + 40 && op.age + 10 < p.age {
                            if op.exp[Exp_Kind.Admin] < 250 do op.exp[Exp_Kind.Admin] += 2
                        }
                    } else if p.ambition > 140 && op.ambition > 140 && p.role == op.role {
                        persona_upsert_link(pw, ref, other_ref, -18, {.Rival}, 110)
                    }
                    // Сбор компромата интриганами
                    if p.intrigue > 145 && op.corrupt_lvl > 95 && rng_f32(r) < 0.25 {
                        persona_upsert_link(pw, ref, other_ref, -10, {.Blackmail}, 160)
                    }
                    // Внутренний подкуп ради перетягивания союзника
                    if p.wealth > 6.0 && p.loyalty_to_sovereign < -25 && op.honor < 120 && rng_f32(r) < 0.08 {
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind = .Bribe_Transfer, actor = ref, target = other_ref, country_id = u16(state_id), amount = 1.5,
                        })
                    }
                }
            }

            // 5.7 Точечные политические убийства (вражда / узурпация / избавление от опасного генерала)
            if p.intrigue > 160 && p.honor < 100 && p.fear < 120 && rng_f32(r) < 0.012 {
                for &lk in p.links {
                    if !(.Feud in lk.flags || .Rival in lk.flags) do continue
                    tp := persona_resolve(pw, lk.target)
                    if tp == nil || tp.state_id != u16(state_id) || lk.target == cs.sovereign do continue
                    if f32(p.intrigue) > f32(tp.intrigue) * 1.15 && rng_f32(r) < 0.20 {
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind = .Assassinate_Actor, actor = ref, target = lk.target, country_id = u16(state_id),
                        })
                        break
                    }
                }
            }

            // 5.8 Кандидат в тоталитарные диктаторы среди клептократов
            if is_corrupt && inp.mode != .Totalitarian && p.charisma >= 145 &&
            (p.exp[Exp_Kind.Intrigue] >= 65 || p.exp[Exp_Kind.Admin] >= 80) && p.fear < 120 {
                mil_sup, mil_tot := f32(0.0), f32(0.0)
                for midx in roster {
                    mp := &pw.actors[midx]
                    if mp.alive != ACTOR_ALIVE || (mp.estate != .Military && mp.role != .General) do continue
                    mil_tot += mp.own_power
                    has_ally := false
                    for &lk in mp.links {
                        if lk.target == ref && (lk.opinion > 15 || .Ally in lk.flags || .Kin in lk.flags) {
                            has_ally = true; break
                        }
                    }
                    if has_ally || (mp.loyalty_to_sovereign < -15 && p.charisma >= 175) {
                        mil_sup += mp.own_power
                    }
                }
                mil_ratio := mil_sup / max(0.01, mil_tot)
                if mil_tot > 0.1 && mil_ratio >= 0.55 {
                    sc := (f32(p.charisma) / 255.0) * mil_ratio * (0.5 + 0.5 * f32(p.exp[Exp_Kind.Intrigue]) / 255.0)
                    if sc > best_tot_score { best_tot_score = sc; best_klepto_tot = ref }
                }
            }
        }

        // Попытка создания ТОТАЛИТАРНОГО режима
        if tp := persona_resolve(pw, best_klepto_tot); tp != nil && inp.rot_index > 0.38 && rng_f32(r) < 0.045 * best_tot_score {
            old_m := cs.sovereign
            tp.role                 = .Sovereign
            tp.liege                = INVALID_ACTOR
            tp.on_council           = true
            tp.loyalty_to_sovereign = 127
            tp.fear                 = 0
            tp.infamy              += 35.0
            cs.sovereign            = best_klepto_tot
            mark_actor_dying_parallel(pw, state_id, old_m, true)

            for idx in roster {
                ap := &pw.actors[idx]
                if ap.alive != ACTOR_ALIVE do continue
                aref := Actor_Ref{idx, ap.gen}
                if aref == best_klepto_tot do continue
                if ap.liege == old_m || ap.liege == INVALID_ACTOR do ap.liege = best_klepto_tot
                if ap.estate == .Military || ap.role == .General {
                    ap.loyalty_to_sovereign = i8(clamp(int(ap.loyalty_to_sovereign) + 75, 25, 115))
                    ap.fear = 40
                } else {
                    ap.fear = u8(min(255, int(ap.fear) + 170))
                    if ap.corrupt_lvl >= 110 && ap.wealth > 1.0 && rng_f32(r) < 0.45 {
                        conf := ap.wealth * 0.50
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind = .Purge_Confiscate, actor = aref, country_id = u16(state_id), amount = conf,
                        })
                    }
                }
            }

            out.suggested_mode  = .Totalitarian
            out.suggested_gov   = .Absolute_Monarchy
            out.mode_changed    = true
            out.regime_backlash = 0.25
            emit_event(out, .Totalitarian_Takeover, tp.home_prov_id, best_klepto_tot)
            return
        }

        // 5.9 Мирное давление на конституционную реформу (переход к совету/вето)
        if inp.decision_rule == .Monarch_Unilateral && inp.legitimacy < 0.55 && inp.treasury < 15.0 {
            reform_w := f32(0.0)
            for idx in roster {
                p := &pw.actors[idx]
                ref := Actor_Ref{idx, p.gen}
                if p.alive != ACTOR_ALIVE || ref == cs.sovereign do continue
                if p.agenda == .Reform_Realm || p.estate == .Merchants || p.estate == .High_Nobility {
                    if p.loyalty_to_sovereign < 10 do reform_w += p.own_power
                }
            }
            if reform_w / norm_w > 0.48 && rng_f32(r) < 0.03 {
                out.suggested_rule = .Veto_Players
                out.rule_changed   = true
                emit_event(out, .Constitutional_Reform, sov_p.home_prov_id, cs.sovereign)
            }
        }

        // 5.10 Оценка трона, сепаратизма и дворцовых переворотов
        treas_ref    := max(1.0, inp.pop_total * 4.0 * max(0.25, inp.price_level))
        fisc_solv    := clamp(f32(inp.treasury / treas_ref), 0.0, 1.2)
        food_factor  := clamp((inp.mean_w_real - 0.55) / 0.55, 0.0, 1.2)
        throne_value := clamp((0.40 * fisc_solv + 0.35 * food_factor + 0.25 * inp.legitimacy) * (1.0 - 0.65 * inp.mean_unrest), 0.02, 1.2)
        scapegoat    := clamp((1.0 - throne_value) * 0.45, 0.0, 0.45)

        leader         := INVALID_ACTOR
        best_l_score   := f32(0.0)
        best_sep_actor := INVALID_ACTOR
        best_sep_drive := f32(0.0)
        loyal_pow      := sov_p.own_power * 1.35
        spymaster_int  := f32(sov_p.intrigue) / 255.0

        for idx in roster {
            p := &pw.actors[idx]
            if p.alive != ACTOR_ALIVE do continue
            ref := Actor_Ref{idx, p.gen}
            if ref == cs.sovereign do continue

            p.is_plotting = false
            loy_f  := f32(p.loyalty_to_sovereign) / 127.0
            fear_f := f32(p.fear) / 255.0
            amb_f  := f32(p.ambition) / 255.0
            aware  := p.on_council || (int(p.home_prov_id) < len(pw.prov_views) && pw.prov_views[p.home_prov_id].news_alert)

            if (p.role == .Viceroy || p.role == .Governor) && int(p.home_prov_id) < len(pw.prov_views) {
                pv := &pw.prov_views[p.home_prov_id]
                if !pv.is_capital && loy_f < -0.35 && fear_f < 0.65 {
                    rel_strength := p.subtree_power / max(0.5, sov_p.own_power)
                    sep_drive := (pv.value_score * 0.45 + rel_strength * 0.50) * (0.5 + pv.repression * 1.1 + (1.0 - pv.center_proj) * 0.7) +
                    max(f32(0.0), -loy_f - 0.35) * 0.5 - fear_f * 0.65
                    if p.agenda == .Separatist_Dream do sep_drive += 0.15
                    if sep_drive > best_sep_drive {
                        best_sep_drive = sep_drive
                        best_sep_actor = ref
                    }
                }
            }

            if loy_f < -0.30 && fear_f < 0.45 && aware {
                appetite := amb_f * throne_value - scapegoat * (1.0 - 0.50 * amb_f)
                if p.agenda == .Usurp_Throne do appetite += 0.12
                if appetite > 0.02 {
                    sc := p.subtree_power * appetite
                    if sc > best_l_score { best_l_score = sc; leader = ref }
                }
            } else if loy_f > 0.10 || fear_f > 0.45 {
                loyal_pow += p.own_power
                if f32(p.intrigue) / 255.0 > spymaster_int {
                    spymaster_int = f32(p.intrigue) / 255.0
                }
            }
        }

        if sp := persona_resolve(pw, best_sep_actor); sp != nil && best_sep_drive > 0.65 {
            p_sep := clamp((best_sep_drive - 0.60) * 0.035, 0.0, 0.08)
            if rng_f32(r) < p_sep {
                emit_event(out, .Viceroy_Revolt, sp.home_prov_id, best_sep_actor)
                return
            }
        }

        lp_lead := persona_resolve(pw, leader)
        if lp_lead != nil {
            plot_pow, sum_intrigue := f32(0.0), f32(0.0)
            n_plot := 0

            for idx in roster {
                p := &pw.actors[idx]
                if p.alive != ACTOR_ALIVE do continue
                ref := Actor_Ref{idx, p.gen}
                if ref == cs.sovereign do continue

                loy_f  := f32(p.loyalty_to_sovereign) / 127.0
                fear_f := f32(p.fear) / 255.0
                amb_f  := f32(p.ambition) / 255.0
                hon_f  := f32(p.honor) / 255.0
                risk_f := f32(p.risk_appetite) / 255.0
                aware  := p.on_council || (int(p.home_prov_id) < len(pw.prov_views) && pw.prov_views[p.home_prov_id].news_alert)
                if loy_f >= -0.30 || fear_f >= 0.45 || !aware do continue
                if amb_f * (0.4 + 0.6 * throne_value) * (1.0 - 0.45 * hon_f) + risk_f * 0.12 <= fear_f + 0.14 + scapegoat * 0.35 do continue

                can_coord  := (ref == leader) || (p.liege == leader && p.loyalty_to_liege > 0) || (p.on_council && lp_lead.on_council)
                hates_lead := false
                for &lk in p.links {
                    if lk.target == leader {
                        if .Feud in lk.flags || lk.opinion < -20 { hates_lead = true; break }
                        if lk.opinion > 5 || .Kin in lk.flags || .Ally in lk.flags || .Blackmail in lk.flags do can_coord = true
                    }
                }
                if !can_coord || hates_lead do continue

                p.is_plotting = true
                p.plot_leader = leader
                plot_pow     += p.own_power
                sum_intrigue += f32(p.intrigue) / 255.0
                n_plot       += 1
            }

            if n_plot >= 3 {
                ratio := plot_pow / max(0.01, plot_pow + loyal_pow)
                if ratio > 0.44 {
                    act_prob := clamp((ratio - 0.42) * 0.55 * (0.2 + 0.8 * throne_value), 0.0, 0.30)
                    if rng_f32(r) < act_prob {
                        mean_int  := sum_intrigue / f32(n_plot)
                        leak_prob := clamp(0.04 * f32(n_plot) * (0.6 + spymaster_int - mean_int), 0.02, 0.70)

                        if rng_f32(r) < leak_prob {
                            emit_event(out, .Coup_Failed, sov_p.home_prov_id, leader)
                            for idx in roster {
                                p := &pw.actors[idx]
                                if p.alive != ACTOR_ALIVE do continue
                                if p.is_plotting {
                                    p.fear = u8(min(255, int(p.fear) + 150)); p.own_power *= 0.70; p.is_plotting = false
                                } else {
                                    p.fear = u8(min(255, int(p.fear) + 45))
                                }
                            }
                        } else if rng_f32(r) < ratio {
                            old_m := cs.sovereign
                            lp_lead.role = .Sovereign; lp_lead.liege = INVALID_ACTOR; lp_lead.on_council = true
                            lp_lead.is_plotting = false; lp_lead.loyalty_to_sovereign = 127; lp_lead.fear = 0
                            lp_lead.prestige += 25.0
                            cs.sovereign = leader
                            mark_actor_dying_parallel(pw, state_id, old_m, true)

                            for idx in roster {
                                p := &pw.actors[idx]
                                if p.alive != ACTOR_ALIVE do continue
                                ref := Actor_Ref{idx, p.gen}
                                if ref == leader do continue
                                if p.liege == old_m || p.liege == INVALID_ACTOR do p.liege = leader
                                if p.is_plotting {
                                    p.is_plotting = false
                                    p.loyalty_to_sovereign = i8(clamp(int(p.loyalty_to_sovereign) + 140, 45, 120))
                                    p.fear = 15
                                    persona_upsert_link(pw, ref, leader, 45, {.Ally}, 160)
                                } else {
                                    p.fear = u8(min(255, int(p.fear) + 135))
                                }
                            }

                            out.regime_backlash = clamp(1.0 - plot_pow / norm_w, 0.05, 0.70)
                            switch lp_lead.estate {
                            case .Military:      out.suggested_gov = .Military_Junta
                            case .Mages:         out.suggested_gov = .Magocracy
                            case .Merchants:     out.suggested_gov = .Merchant_Republic
                            case .Clergy:        out.suggested_gov = .Theocracy
                            case .High_Nobility: out.suggested_gov = .Noble_Oligarchy
                            case .Crown_Admin:   out.suggested_gov = .Absolute_Monarchy
                            case .Peasantry:     out.suggested_gov = .Feudal_Monarchy
                            }
                            emit_event(out, .Coup_Success, lp_lead.home_prov_id, leader)
                        } else {
                            emit_event(out, .Coup_Failed, sov_p.home_prov_id, leader)
                            for idx in roster {
                                p := &pw.actors[idx]
                                if p.alive == ACTOR_ALIVE && p.is_plotting {
                                    p.fear = 220; p.own_power *= 0.55; p.is_plotting = false
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 5.11 Калиброванные восходящие и нисходящие исторические потоки (раз в 30 дней со сдвигом по state_id)
    if day > 0 && ((day + u32(state_id)) % 30) == 0 {
        n_prov := pw.country_prov_count[state_id]
        target_cnt := calc_target_elites(inp.pop_total, n_prov)
        // Температура истории: мир = медленно, война/кризис/бунт = быстрая ротация
        hist_temp := 0.03 + (0.08 if inp.at_war else 0.0) + inp.mean_unrest * 0.12 + inp.rot_index * 0.08

        // Определяем конъюнктуру восходящего потока
        asc_role := Actor_Role.Governor
        asc_est  := Estate_Kind.High_Nobility
        if inp.at_war && rng_f32(r) < 0.45 {
            asc_role = .General; asc_est = .Military
        } else if inp.mean_unrest > 0.40 && rng_f32(r) < 0.35 {
            asc_role = .Pretender; asc_est = .Peasantry
        } else if pw.country_mean_dev[state_id] > 0.45 && rng_f32(r) < 0.40 {
            asc_role = .Guildmaster; asc_est = .Merchants
        } else if (inp.gov_type == .Magocracy || inp.current_policy[Policy_Axis.Mage_Autonomy] > 0.62) && rng_f32(r) < 0.22 {
            asc_role = .Archmage; asc_est = .Mages
        } else if inp.rot_index > 0.45 {
            asc_role = .Minister; asc_est = .High_Nobility
        }

        hub_pv := pw.trade_hub_prov[state_id]
        if hub_pv == 0 do hub_pv = sov_p.home_prov_id

        if cnt < target_cnt && rng_f32(r) < 0.35 + hist_temp {
        // Чистый восходящий поток (квота населения выросла)
            append(&pw.cross_queues[state_id], Cross_Action{
                kind       = .Ascend_Actor,
                target     = cs.sovereign,
                country_id = u16(state_id),
                packed_u32 = u32(hub_pv) | (u32(asc_role) << 16) | (u32(asc_est) << 24),
            })
        } else if cnt > target_cnt + 2 && weakest_ref != INVALID_ACTOR && rng_f32(r) < 0.30 {
        // Сжатие пьедестала при упадке/чуме (чистый нисходящий поток)
            append(&pw.cross_queues[state_id], Cross_Action{
                kind       = .Demote_Actor,
                actor      = weakest_ref,
                country_id = u16(state_id),
            })
        } else if cnt >= 4 && rng_f32(r) < hist_temp {
        // Замещение: слабый или (при гниении!) честный вымывается вниз, конъюнктурный всходит
            demote_cand := weakest_ref
            if inp.rot_index > 0.50 && weakest_hon_k != INVALID_ACTOR && rng_f32(r) < 0.55 {
                demote_cand = weakest_hon_k
            } else if weakest_hold > 2.6 {
                demote_cand = INVALID_ACTOR // защита инерцией старого порядка!
            }
            if demote_cand != INVALID_ACTOR {
                append(&pw.cross_queues[state_id], Cross_Action{
                    kind       = .Demote_Actor,
                    actor      = demote_cand,
                    country_id = u16(state_id),
                })
                append(&pw.cross_queues[state_id], Cross_Action{
                    kind       = .Ascend_Actor,
                    target     = cs.sovereign,
                    country_id = u16(state_id),
                    packed_u32 = u32(hub_pv) | (u32(asc_role) << 16) | (u32(asc_est) << 24),
                })
            }
        }
    }

    // 6. Ежегодное старение (с учётом магического долголетия max_lifespan)
    if (day % 360) == 0 && day > 0 {
        for idx in roster {
            p := &pw.actors[idx]
            if p.alive != ACTOR_ALIVE do continue
            ref := Actor_Ref{idx, p.gen}
            if p.age < 245 do p.age += 1
            old_thresh := max(u8(45), p.max_lifespan - 17)
            dmg := rng_u8(r, 6, 26) if p.age > old_thresh else rng_u8(r, 0, 4)
            p.health = u8(max(0, int(p.health) - int(dmg)))
            if p.health < 12 {
                if ref == cs.sovereign {
                    emit_event(out, .Sovereign_Died, p.home_prov_id, ref)
                    promote_sovereign(pw, state_id, roster)
                    sov_p = persona_resolve(pw, cs.sovereign)
                } else {
                    old_role, old_est, old_pv, old_liege := p.role, p.estate, p.home_prov_id, p.liege
                    old_dyn := p.dynasty_id
                    mark_actor_dying_parallel(pw, state_id, ref, false)
                    if old_role != .Pretender {
                    // Передаём династию преемнику, если строй/роль наследственная
                        keep_dyn := old_dyn if (old_est == .High_Nobility || old_role == .Viceroy) else u16(0)
                        append(&pw.cross_queues[state_id], Cross_Action{
                            kind       = .Spawn_Replacement,
                            target     = old_liege,
                            country_id = u16(state_id),
                            prov_id    = keep_dyn,
                            packed_u32 = u32(old_pv) | (u32(old_role) << 16) | (u32(old_est) << 24),
                        })
                    }
                }
            }
        }
    }

    for e in 0 ..< ESTATE_COUNT {
        out.estate_power[e]     = est_pow[e] / norm_w
        out.estate_grievance[e] = est_gri[e] / max(0.01, est_cnt[e])
    }
    if sov_p != nil {
        admin_bonus := 0.25 * (f32(sov_p.exp[Exp_Kind.Admin]) / 255.0)
        out.ruler_competence = clamp(0.45 + 0.70 * (f32(sov_p.competence) / 255.0) + admin_bonus, 0.35, 1.40)
    } else {
        out.ruler_competence = 0.65
    }
    out.winning_coalition = clamp(loyal_w / norm_w, 0.10, 0.90)
}