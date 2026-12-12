package country

import "core:math/rand"
import "core:sync"
import "core:thread"
import geo "../geo"

Country_Shared :: struct {
    cw:        ^Country_World,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Country_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Country_Shared,
}

@(private)
country_worker_proc :: proc(data: rawptr) {
    w  := (^Country_Worker)(data)
    sh := w.sh
    cw := sh.cw

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        for s := w.tid; s < geo.MAX_STATES; s += w.n_threads {
            country_step_state(cw, s)
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

// 1-поточная оркестрация кросс-государственного шпионажа за приготовлениями к войне (без гонок)
country_resolve_espionage :: proc(cw: ^Country_World) {
    cw.intel_alert_count = {}

    for s in 0 ..< geo.MAX_STATES {
        if !cw.state_alive[s] do continue
        wp := &cw.apparatus[s].war_prep
        if wp.phase == .None || wp.phase == .Aborted do continue

        tgt := int(wp.target_state)
        if tgt < 0 || tgt >= geo.MAX_STATES || !cw.state_alive[tgt] do continue

        // Шанс вскрытия тайны: атака разведки цели + внутренняя дырявость vs контрразведка * скрытность
        spy_attack := cw.apparatus[tgt].espionage.spy_offense + cw.apparatus[s].espionage.infiltration * 0.65
        defense    := cw.apparatus[s].espionage.counter_intel * wp.secrecy * 1.35 + 0.15
        detect_p   := clamp((spy_attack - defense) * 0.08 + (0.04 if !wp.secret_mode else 0.0), 0.0, 0.25)

        if !wp.leaked_to_target && rand.float64(cw.state_rng[tgt]) < f64(detect_p) {
            wp.leaked_to_target = true
            add_event_state(cw, tgt, "[РАЗВЕДКА] Шпионы %s вскрыли военные приготовления %s!",
            cw.state_meta[tgt].code, cw.state_meta[s].code)
            // Внешняя утечка часто провоцирует и внутренний скандал в обходённом совете
            if wp.secret_mode && rand.float64(cw.state_rng[s]) < 0.45 {
                wp.leaked_internally = true
            }
        }

        if wp.leaked_to_target {
            cnt := int(cw.intel_alert_count[tgt])
            if cnt < MAX_INTEL_ALERTS {
                cw.intel_alerts[tgt][cnt] = Intel_Alert{
                    source_state = u16(s),
                    target_state = u16(tgt),
                    confidence   = clamp(1.0 - wp.secrecy, 0.25, 1.0),
                    day_detected = cw.cur_day,
                }
                cw.intel_alert_count[tgt] = u8(cnt + 1)
            }
        }
    }
}

country_merge_state_events :: proc(cw: ^Country_World) {
    for s in 0 ..< geo.MAX_STATES {
        for ev in cw.state_events[s] do append(&cw.events, ev)
        clear(&cw.state_events[s])
    }
}

country_post_step :: proc(cw: ^Country_World) {
    country_resolve_espionage(cw)
    country_merge_state_events(cw)
}

country_step_world_single :: proc(cw: ^Country_World) {
    for s in 0 ..< geo.MAX_STATES {
        country_step_state(cw, s)
    }
    country_post_step(cw)
}

country_step_world_parallel :: proc(cw: ^Country_World, sh: ^Country_Shared) {
    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)
    country_post_step(cw)
}

country_pool_start :: proc(cw: ^Country_World, n_threads: int) -> (sh: ^Country_Shared, workers: []Country_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Country_Shared)
    sh.cw = cw
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Country_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Country_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], country_worker_proc)
    }
    return
}

country_pool_stop :: proc(sh: ^Country_Shared, workers: []Country_Worker, threads: []^thread.Thread) {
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