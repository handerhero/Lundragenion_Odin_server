package persona

import "core:sync"
import "core:thread"

Persona_Shared :: struct {
    pw:        ^Persona_World,
    day:       u32,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Persona_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Persona_Shared,
}

@(private)
persona_worker_proc :: proc(data: rawptr) {
    w  := (^Persona_Worker)(data)
    sh := w.sh
    pw := sh.pw

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        for s := w.tid; s < MAX_STATES; s += w.n_threads {
            persona_step_country(pw, s, sh.day)
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

// Слияние структурных, финансовых и межстрановых изменений в 1 поток (0.0 cons_err)
persona_flush_cross_actions :: proc(pw: ^Persona_World, country_treasury: []f64 = nil) {
    pw.treasury_delta_out = {}

    for s in 0 ..< MAX_STATES {
        q := &pw.cross_queues[s]
        if len(q^) == 0 do continue
        r := &pw.countries[s].rng_state

        for &act in q^ {
            switch act.kind {
            case .Settle_Death_Estate:
                settle_and_free_actor(pw, act.actor, act.packed_u32 != 0, false)

            case .Demote_Actor:
                settle_and_free_actor(pw, act.actor, false, true)

            case .Spawn_Replacement:
                pv    := u16(act.packed_u32 & 0xFFFF)
                role  := Actor_Role((act.packed_u32 >> 16) & 0xFF)
                est   := Estate_Kind((act.packed_u32 >> 24) & 0xFF)
                liege := act.target
                if persona_resolve(pw, liege) == nil do liege = pw.countries[s].sovereign
                // Спавн без печати новых денег (имущество покойного распределено по закону о наследстве!)
                _ = persona_alloc(pw, act.country_id, role, est, pv, liege, r, 0.0, act.prov_id, false)

            case .Ascend_Actor:
                pv    := u16(act.packed_u32 & 0xFFFF)
                role  := Actor_Role((act.packed_u32 >> 16) & 0xFF)
                est   := Estate_Kind((act.packed_u32 >> 24) & 0xFF)
                liege := act.target
                if persona_resolve(pw, liege) == nil do liege = pw.countries[s].sovereign
                // Самородок стартует с 0.0 личных денег (0.0 cons_err), наживает в игре
                ref := persona_alloc(pw, act.country_id, role, est, pv, liege, r, 0.0, 0, false)
                if np := persona_resolve(pw, ref); np != nil {
                    np.prestige += 12.0
                    // В передовую метрополию восходящий поток может принести талант с периферии
                    if pw.appeals[s].appeal_score > 0.65 && rng_f32(r) < 0.25 {
                        np.culture_id += 1
                    }
                }

            case .Embezzle_Treasury:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    cs_id := int(act.country_id)
                    base_t := country_treasury[cs_id] if (country_treasury != nil && cs_id < len(country_treasury)) else pw.inputs[cs_id].treasury
                    avail := max(0.0, base_t + pw.treasury_delta_out[cs_id])
                    take  := min(avail * 0.12, act.amount)
                    if take > 0.0 {
                        pw.treasury_delta_out[cs_id] -= take
                        ap.wealth                    += take
                    }
                }

            case .Purge_Confiscate:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    take := min(ap.wealth, act.amount)
                    ap.wealth -= take
                    pw.treasury_delta_out[int(act.country_id)] += take
                    if ap.corrupt_lvl > 180 {
                        settle_and_free_actor(pw, act.actor, true, false)
                    }
                }

            case .Deploy_Holding:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    amt := min(ap.wealth * 0.50, act.amount)
                    if amt > 0.1 {
                    // Если уже есть доля в этой стране — докапитализируем, иначе занимаем пустой слот
                        slot := -1
                        for hi in 0 ..< MAX_HOLDINGS {
                            if ap.holdings[hi].amount > 0.0 && ap.holdings[hi].country_id == act.country_id {
                                slot = hi; break
                            }
                            if ap.holdings[hi].amount <= 0.0 && slot < 0 {
                                slot = hi
                            }
                        }
                        if slot >= 0 {
                            ap.wealth -= amt
                            ap.holdings[slot].country_id = act.country_id
                            ap.holdings[slot].prov_id    = act.prov_id
                            ap.holdings[slot].amount    += amt
                        }
                    }
                }

            case .Repatriate_Holding:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    hi := int(act.packed_u32)
                    if hi >= 0 && hi < MAX_HOLDINGS && ap.holdings[hi].amount > 0.0 {
                        amt := ap.holdings[hi].amount
                        // 10% трение вывода капитала остаётся в обороте провинции размещения
                        friction := amt * 0.10
                        push_prov_circ(pw, ap.holdings[hi].prov_id, friction)
                        ap.wealth += (amt - friction)
                        ap.holdings[hi] = {}
                    }
                }

            case .Seize_Holding:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    hi := int(act.packed_u32)
                    if hi >= 0 && hi < MAX_HOLDINGS && ap.holdings[hi].amount > 0.0 {
                        amt := ap.holdings[hi].amount
                        hst := int(ap.holdings[hi].country_id)
                        if hst >= 0 && hst < MAX_STATES && pw.inputs[hst].alive {
                            pw.treasury_delta_out[hst] += amt * 0.70
                            push_prov_circ(pw, ap.holdings[hi].prov_id, amt * 0.30)
                        } else {
                            push_prov_circ(pw, ap.holdings[hi].prov_id, amt)
                        }
                        ap.holdings[hi] = {}
                    }
                }

            case .Invest_Province:
                if ap := persona_resolve(pw, act.actor); ap != nil {
                    amt := min(ap.wealth, act.amount)
                    if amt > 0.0 {
                        ap.wealth -= amt
                        push_prov_circ(pw, act.prov_id, amt)
                        ap.own_power += f32(amt) * 0.05
                    }
                }

            case .Bribe_Transfer:
                ap := persona_resolve(pw, act.actor)
                tp := persona_resolve(pw, act.target)
                if ap != nil && tp != nil {
                    amt := min(ap.wealth, act.amount)
                    if amt > 0.1 {
                        ap.wealth -= amt
                        tp.wealth += amt
                        persona_upsert_link(pw, act.target, act.actor, 28, {.Ally}, 120)
                        if ap.state_id != tp.state_id {
                            tp.patron_country = ap.state_id
                            persona_upsert_link(pw, act.target, act.actor, 15, {.Foreign_Patron}, 140)
                        }
                    }
                }

            case .Assassinate_Actor:
                ap := persona_resolve(pw, act.actor)
                tp := persona_resolve(pw, act.target)
                if ap != nil && tp != nil && act.target != pw.countries[tp.state_id].sovereign {
                    settle_and_free_actor(pw, act.target, false, false)
                    ap.infamy += 12.0
                    ap.traits += {.Ruthless}
                }

            case .Flee_To_Country:
                ap := persona_resolve(pw, act.actor)
                dest := int(act.country_id)
                if ap == nil || dest < 0 || dest >= MAX_STATES || !pw.appeals[dest].alive do continue
                dest_sov := pw.countries[dest].sovereign
                if persona_resolve(pw, dest_sov) == nil do continue

                // O(N_dest) скан по CSR-срезу целевой страны вместо всей планеты
                weak_ref := INVALID_ACTOR
                weak_sc  := f32(1e9)
                d_off := pw.state_offset[dest]
                d_cnt := pw.state_count[dest]
                if d_off + d_cnt <= len(pw.roster_buf) {
                    for j in pw.roster_buf[d_off : d_off + d_cnt] {
                        cand := &pw.actors[j]
                        if cand.alive != ACTOR_ALIVE || int(cand.state_id) != dest do continue
                        if cand.role == .Sovereign || cand.role == .Heir do continue
                        sc := cand.own_power + f32(cand.competence) * 0.02
                        if sc < weak_sc {
                            weak_sc  = sc
                            weak_ref = Actor_Ref{j, cand.gen}
                        }
                    }
                }
                if weak_ref != INVALID_ACTOR {
                    settle_and_free_actor(pw, weak_ref, false, true)
                }

                // Консолидация зарубежных активов, которые уже лежали в стране убежища
                for &h in ap.holdings {
                    if h.amount > 0.0 && int(h.country_id) == dest {
                        ap.wealth += h.amount
                        h = {}
                    }
                }

                dest_prov := pw.appeals[dest].capital_prov
                ap.state_id             = u16(dest)
                ap.home_prov_id         = dest_prov
                ap.liege                = dest_sov
                ap.on_council           = false
                ap.is_plotting          = false
                ap.fear                 = 10
                ap.loyalty_to_sovereign = 55
                ap.loyalty_to_liege     = 55
                ap.traits              += {.Exiled}

                invest := ap.wealth * 0.25
                ap.wealth -= invest
                push_prov_circ(pw, dest_prov, invest)
            }
        }
        clear(q)
    }
}

persona_step_world_parallel :: proc(pw: ^Persona_World, sh: ^Persona_Shared, day: u32, country_treasury: []f64 = nil) {
    persona_rebuild_rosters(pw)

    sh.day = day
    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)

    persona_flush_cross_actions(pw, country_treasury)
}

persona_pool_start :: proc(pw: ^Persona_World, n_threads: int) -> (sh: ^Persona_Shared, workers: []Persona_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Persona_Shared)
    sh.pw = pw
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Persona_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Persona_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], persona_worker_proc)
    }
    return
}

persona_pool_stop :: proc(sh: ^Persona_Shared, workers: []Persona_Worker, threads: []^thread.Thread) {
    sh.stop = true
    sync.barrier_wait(&sh.bar_start)
    for th in threads {
        thread.join(th)
        thread.destroy(th)
    }
    delete(threads)
    delete(workers)
    free(sh)
}