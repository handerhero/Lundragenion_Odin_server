package engine

import "core:sync"
import "core:thread"
import army "../army"
import country "../country"
import geo "../geo"
import persona "../persona"
import province "../province"
import religion "../religion"

@(private)
engine_worker_loop :: proc(data: rawptr) {
    w   := (^Engine_Worker)(data)
    sh  := w.sh
    sim := sh.sim

    rows_per_t := (geo.PG_EDGE + w.n_threads - 1) / w.n_threads
    y0 := w.tid * rows_per_t
    y1 := min(geo.PG_EDGE, y0 + rows_per_t)
    n_prov := len(sim.prov.states)

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        // Фаза 1: параллельный шаг гео-сеток + провинций + отрядов army + религий/богов
        if y0 < y1 {
            geo.planet_grid_step_rows_avx2(
            sim.pgrid, y0, y1,
            &sim.snap.pg_season_t, &sim.snap.pg_rain_t,
            &sim.snap.pg_crime_s,  &sim.snap.pg_mana_s,
            &sh.accums[w.tid],
            )
        }
        for r := w.tid; r < sim.num_regions; r += w.n_threads {
            pr := sim.regions[r]
            if pr != nil && pr.active {
                geo.geo_step_player_region(
                pr, sim.snap.reg_rain[r], sim.snap.reg_temp[r],
                sim.snap.reg_crime[r], sim.snap.reg_tax[r], sim.snap.reg_trust[r],
                sim.snap.reg_archmages[r], sim.snap.reg_enforce[r],
                )
            }
        }
        for i := w.tid; i < n_prov; i += w.n_threads {
            p := &sim.prov.states[i]
            s := int(p.owner_state_id)
            sh.quakes[i]  = false
            sh.plagues[i] = false
            if s >= 0 && s < geo.MAX_STATES && sim.cw.state_alive[s] {
                _, q, pl := province.province_step_local(p, &sim.prov.envs[i], &sim.prov.directives[s], &sim.prov.ext_in[i], &sim.prov.ext_out[i])
                sh.quakes[i]  = q
                sh.plagues[i] = pl
            }
        }

        n_units := len(sim.aw.units)
        for u := w.tid; u < n_units; u += w.n_threads {
            army.army_step_unit(&sim.aw, u)
        }
        for s := w.tid; s < geo.MAX_STATES; s += w.n_threads {
            religion.religion_step_state(&sim.rw, s)
        }
        for p := w.tid; p < n_prov; p += w.n_threads {
            religion.religion_step_province(&sim.rw, p)
        }

        sync.barrier_wait(&sh.bar_mid)

        // Фаза 2: параллельный шаг аппаратов государств (country) и дворов (persona)
        for s := w.tid; s < geo.MAX_STATES; s += w.n_threads {
            country.country_step_state(&sim.cw, s)
            persona.persona_step_country(&sim.pers, s, sh.day)
        }

        sync.barrier_wait(&sh.bar_end)
    }
}

engine_pool_start :: proc(sim: ^Planetary_Sim, n_threads: int) -> Engine_Pool {
    nt := clamp(n_threads, 1, 16)
    sh := new(Engine_Shared)
    sh.sim     = sim
    sh.quakes  = make([]bool, len(sim.prov.states))
    sh.plagues = make([]bool, len(sim.prov.states))
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_mid,   nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers := make([]Engine_Worker, nt)
    threads := make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Engine_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], engine_worker_loop)
    }
    return Engine_Pool{sh = sh, workers = workers, threads = threads}
}

engine_pool_stop :: proc(pool: ^Engine_Pool) {
    pool.sh.stop = true
    sync.barrier_wait(&pool.sh.bar_start)
    for th in pool.threads {
        thread.join(th)
        thread.destroy(th)
    }
    delete(pool.sh.quakes)
    delete(pool.sh.plagues)
    delete(pool.threads)
    delete(pool.workers)
    free(pool.sh)
}

// Полный детерминированный шаг дня через все 6 модулей
sim_step_day :: proc(sim: ^Planetary_Sim, pool: ^Engine_Pool, day: int, scenario: Scenario_Kind) -> Day_Output {
    prepare_day(sim, day, scenario)
    persona.persona_rebuild_rosters(&sim.pers)

    sim.aw.cur_day = day
    clear(&sim.aw.events)
    army.army_pre_step(&sim.aw)

    sim.rw.cur_day = day
    clear(&sim.rw.events)
    religion.religion_pre_step(&sim.rw)

    pool.sh.day = u32(day)
    sync.barrier_wait(&pool.sh.bar_start)

    // Серединная синхронизация: сворачиваем гео-сетку и пробрасываем выход Богов в country
    sync.barrier_wait(&pool.sh.bar_mid)
    geo.geo_reduce_planet_accums(
    sim.pgrid, pool.sh.accums[:len(pool.workers)],
    sim.pg_fert_avg[:], sim.pg_bandit_avg[:], sim.pg_mana_avg[:],
    )
    for s in 0 ..< geo.MAX_STATES {
        ro := &sim.rw.state_out[s]
        sim.cw.deity_in[s] = country.Deity_Indirect_Effect{
            patron_deity_id = ro.patron_deity_id,
            divine_favor    = ro.divine_favor,
            weather_nudge   = ro.weather_nudge,
            holy_war_zeal   = ro.holy_war_zeal,
            mana_tide_bias  = ro.mana_tide_bias,
            heresy_pressure = ro.heresy_pressure,
        }
    }

    sync.barrier_wait(&pool.sh.bar_end)

    // Безопасная 1-поточная пост-фаза без гонок
    persona.persona_flush_cross_actions(&sim.pers, sim.cw.treasury[:])
    army.army_post_step(&sim.aw)
    religion.religion_post_step(&sim.rw)
    country.country_resolve_espionage(&sim.cw)

    return finish_day(sim, day, pool.sh.quakes, pool.sh.plagues)
}