package religion

import "core:sync"
import "core:thread"
import geo "../geo"

Religion_Shared :: struct {
    rw:        ^Religion_World,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Religion_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Religion_Shared,
}

@(private)
religion_worker_proc :: proc(data: rawptr) {
    w  := (^Religion_Worker)(data)
    sh := w.sh
    rw := sh.rw

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        for s := w.tid; s < geo.MAX_STATES; s += w.n_threads {
            religion_step_state(rw, s)
        }
        for p := w.tid; p < rw.num_provs; p += w.n_threads {
            religion_step_province(rw, p)
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

// Предшаг: сбор паствы и жертв/пожертвований с мира по Богам
religion_pre_step :: proc(rw: ^Religion_World) {
    rw.tmp_deity_pop = {}
    rw.tmp_deity_rit = {}

    for p in 0 ..< rw.num_provs {
        pi := &rw.prov_in[p]
        if pi.population <= 0.0 do continue
        if int(pi.main_rel) < rw.rel_count {
            d_main := rw.religions[pi.main_rel].patron_deity
            rw.tmp_deity_pop[d_main] += f64(pi.population * (1.0 - pi.minority_share))
        }
        if pi.minority_share > 0.0 && int(pi.minority_rel) < rw.rel_count {
            d_min := rw.religions[pi.minority_rel].patron_deity
            rw.tmp_deity_pop[d_min] += f64(pi.population * pi.minority_share)
        }
    }

    for s in 0 ..< geo.MAX_STATES {
        sinp := &rw.state_in[s]
        if !sinp.alive || int(sinp.state_religion) >= rw.rel_count do continue
        rel := &rw.religions[sinp.state_religion]
        d_id := rel.patron_deity
        d := &rw.deities[d_id]

        rw.tmp_deity_rit[d_id] += max(0.0, sinp.temple_funding)
        // Боги Войны и Смерти/Чумы питаются также потерями в войнах
        if .War in d.domains || .Death_Plague in d.domains {
            rw.tmp_deity_rit[d_id] += sinp.war_casualties * (2.5 if sinp.is_holy_war else 1.0)
        }
    }

    for d_idx in 0 ..< rw.deity_count {
        religion_step_deity(rw, d_idx)
    }
}

// Постшаг: безопасное порождение расколов/ересей и слияние событий в 1 поток
religion_post_step :: proc(rw: ^Religion_World) {
    for p in 0 ..< rw.num_provs {
        po := &rw.prov_out[p]
        if po.heresy_sparked {
            pi := &rw.prov_in[p]
            po.new_heresy_rel_id = religion_spawn_schism(rw, pi.main_rel, u16(p), pi.owner_state)
        }
    }

    for s in 0 ..< geo.MAX_STATES {
        for ev in rw.state_events[s] do append(&rw.events, ev)
        clear(&rw.state_events[s])
    }
}

religion_step_world_single :: proc(rw: ^Religion_World, day: int) {
    rw.cur_day = day
    clear(&rw.events)

    religion_pre_step(rw)
    for s in 0 ..< geo.MAX_STATES do religion_step_state(rw, s)
    for p in 0 ..< rw.num_provs do religion_step_province(rw, p)
    religion_post_step(rw)
}

religion_step_world_parallel :: proc(rw: ^Religion_World, sh: ^Religion_Shared, day: int) {
    rw.cur_day = day
    clear(&rw.events)

    religion_pre_step(rw)

    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)

    religion_post_step(rw)
}

religion_pool_start :: proc(rw: ^Religion_World, n_threads: int) -> (sh: ^Religion_Shared, workers: []Religion_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Religion_Shared)
    sh.rw = rw
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Religion_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Religion_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], religion_worker_proc)
    }
    return
}

religion_pool_stop :: proc(sh: ^Religion_Shared, workers: []Religion_Worker, threads: []^thread.Thread) {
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