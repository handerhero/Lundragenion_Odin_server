package province

import "core:sync"
import "core:thread"

province_emit_news :: proc(pw: ^Province_World, origin_prov: u16, kind: News_Kind, true_mag: i16) -> bool {
    if int(origin_prov) >= len(pw.states) do return false

    slot := -1
    oldest_tick := u32(0xFFFFFFFF)
    oldest_idx  := 0
    for i in 0 ..< MAX_ACTIVE_NEWS {
        if !pw.news.events[i].active {
            slot = i
            break
        }
        if pw.news.events[i].start_tick < oldest_tick {
            oldest_tick = pw.news.events[i].start_tick
            oldest_idx  = i
        }
    }
    if slot < 0 do slot = oldest_idx

    ev := &pw.news.events[slot]
    ev.active      = true
    ev.kind        = kind
    ev.origin_prov = origin_prov
    ev.origin_stat = pw.states[origin_prov].owner_state_id
    ev.true_mag    = true_mag
    ev.start_tick  = pw.news.cur_tick
    for i in 0 ..< len(ev.best_rel) do ev.best_rel[i] = 0

    cur_bucket := pw.news.cur_tick % NEWS_WHEEL_SLOTS
    append(&pw.news.buckets[cur_bucket], News_Hop{
        news_slot     = u16(slot),
        target_prov   = origin_prov,
        perceived_mag = true_mag,
        reliability   = 255,
    })
    return true
}

province_reduce_to_states :: proc(pw: ^Province_World, out: ^[MAX_STATES]Country_Aggregate) {
    out^ = {}
    pop_w_sum: [MAX_STATES]f64

    for i in 0 ..< len(pw.states) {
        p := &pw.states[i]
        s := int(p.owner_state_id)
        if s < 0 || s >= MAX_STATES || !pw.state_alive[s] do continue

        a   := &out[s]
        pop := f64(p.population)
        a.alive_provs    += 1
        a.population     += pop
        a.land_cap       += f64(p.land_cap)
        a.garrison       += f64(p.garrison)
        a.m_circ         += p.m_circ
        a.m_hoard        += p.m_hoard
        a.local_treasury += p.local_treasury
        if i < len(pw.ext_out) {
            a.remitted_to_cent += pw.ext_out[i].remitted_to_cent
        }
        if .Capital in p.flags do a.capital_prov = p.id

        a.mean_unrest    += f64(p.unrest) * pop
        a.mean_crime     += f64(p.crime) * pop
        a.mean_w_real    += f64(p.w_real_local) * pop
        a.mean_trust     += f64(p.coin_trust) * pop
        a.mean_tech      += (f64(p.tech_progress) / f64(FIXED_ONE)) * pop
        a.mean_magic     += (f64(p.magic_progress) / f64(FIXED_ONE)) * pop
        a.rebel_pressure += f64(p.rebel_pressure) * pop
        if i < len(pw.envs) do a.mana_avg += f64(pw.envs[i].mana_field) * pop
        pop_w_sum[s]     += pop

        for ax in 0 ..< POLICY_AXES {
            a.policy_wish[ax] += f64(p.policy_wish[ax]) * pop
        }
        for st in 0 ..< STRATA_COUNT {
            a.estate_shares[st] += f64(p.strata[st].pop_share) * pop
        }
        for g in 0 ..< GOODS_COUNT {
            a.gdp_nominal += f64(p.prod_last[g] * p.price[g])
        }
    }

    for s in 0 ..< MAX_STATES {
        if pop_w_sum[s] <= 0.0 do continue
        inv := 1.0 / pop_w_sum[s]
        a   := &out[s]
        a.mean_unrest    *= inv
        a.mean_crime     *= inv
        a.mean_w_real    *= inv
        a.mean_trust     *= inv
        a.mean_tech      *= inv
        a.mean_magic     *= inv
        a.mana_avg       *= inv
        a.rebel_pressure *= inv
        for ax in 0 ..< POLICY_AXES  do a.policy_wish[ax]   *= inv
        for st in 0 ..< STRATA_COUNT do a.estate_shares[st] *= inv
    }
}

@(private)
flush_minted_and_events :: proc(pw: ^Province_World, quakes: []bool, plagues: []bool) {
    for i in 0 ..< len(pw.states) {
        pw.total_minted += pw.ext_out[i].gold_minted
        if quakes[i] {
            _ = province_emit_news(pw, u16(i), .Earthquake_Quake, 140)
        }
        if plagues[i] {
            _ = province_emit_news(pw, u16(i), .Plague_Outbreak, 160)
        }
    }
}

Province_Shared :: struct {
    pw:        ^Province_World,
    quakes:    []bool,
    plagues:   []bool,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Province_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Province_Shared,
}

@(private)
province_worker_proc :: proc(data: rawptr) {
    w  := (^Province_Worker)(data)
    sh := w.sh
    pw := sh.pw
    n  := len(pw.states)

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        for i := w.tid; i < n; i += w.n_threads {
            p := &pw.states[i]
            s := int(p.owner_state_id)
            sh.quakes[i]  = false
            sh.plagues[i] = false
            if s >= 0 && s < MAX_STATES && pw.state_alive[s] {
                _, q, pl := province_step_local(p, &pw.envs[i], &pw.directives[s], &pw.ext_in[i], &pw.ext_out[i])
                sh.quakes[i]  = q
                sh.plagues[i] = pl
            }
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

province_step_world_single :: proc(pw: ^Province_World, out_agg: ^[MAX_STATES]Country_Aggregate) -> (trade_vol: f64) {
    n := len(pw.states)
    for i in 0 ..< n {
        p := &pw.states[i]
        s := int(p.owner_state_id)
        if s >= 0 && s < MAX_STATES && pw.state_alive[s] {
            _, q, pl := province_step_local(p, &pw.envs[i], &pw.directives[s], &pw.ext_in[i], &pw.ext_out[i])
            pw.total_minted += pw.ext_out[i].gold_minted
            if q  do _ = province_emit_news(pw, u16(i), .Earthquake_Quake, 140)
            if pl do _ = province_emit_news(pw, u16(i), .Plague_Outbreak, 160)
        }
    }
    for &e in pw.edges {
        trade_vol += province_step_edge_flows(pw, &e)
    }
    province_step_news_wheel(pw)
    province_reduce_to_states(pw, out_agg)
    return
}

province_step_world_parallel :: proc(
pw:      ^Province_World,
sh:      ^Province_Shared,
out_agg: ^[MAX_STATES]Country_Aggregate,
) -> (trade_vol: f64) {
    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)

    flush_minted_and_events(pw, sh.quakes, sh.plagues)

    for &e in pw.edges {
        trade_vol += province_step_edge_flows(pw, &e)
    }
    province_step_news_wheel(pw)
    province_reduce_to_states(pw, out_agg)
    return
}

province_pool_start :: proc(pw: ^Province_World, n_threads: int) -> (sh: ^Province_Shared, workers: []Province_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Province_Shared)
    sh.pw      = pw
    sh.quakes  = make([]bool, len(pw.states))
    sh.plagues = make([]bool, len(pw.states))
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Province_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Province_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], province_worker_proc)
    }
    return
}

province_pool_stop :: proc(sh: ^Province_Shared, workers: []Province_Worker, threads: []^thread.Thread) {
    sh.stop = true
    sync.barrier_wait(&sh.bar_start)
    for th in threads {
        thread.join(th)
        thread.destroy(th)
    }
    delete(sh.quakes)
    delete(sh.plagues)
    delete(threads)
    delete(workers)
    free(sh)
}