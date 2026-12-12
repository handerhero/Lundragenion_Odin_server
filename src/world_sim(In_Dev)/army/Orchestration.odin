package army

import "core:sync"
import "core:thread"
import geo "../geo"

Army_Shared :: struct {
    aw:        ^Army_World,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Army_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Army_Shared,
}

@(private)
army_worker_proc :: proc(data: rawptr) {
    w  := (^Army_Worker)(data)
    sh := w.sh
    aw := sh.aw

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        n_u := len(aw.units)
        for i := w.tid; i < n_u; i += w.n_threads {
            army_step_unit(aw, i)
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

// Предшаг: прокладка маршрутов и расчёт линий снабжения (заблокированных вражескими крепостями!)
army_pre_step :: proc(aw: ^Army_World) {
    has_armies: [geo.MAX_STATES]bool
    for &u in aw.units {
        if u.alive != ARMY_DEAD && int(u.owner_state) < geo.MAX_STATES {
            has_armies[u.owner_state] = true
            if (u.order == .March || u.order == .March_On_Capital || u.order == .Retreat) && u.prov_id != u.target_prov_id {
                if u.next_hop_prov == u.prov_id {
                    u.next_hop_prov = army_find_next_hop(aw, u.prov_id, u.target_prov_id, u.owner_state)
                }
            }
        }
    }

    for s in 0 ..< geo.MAX_STATES {
        if !has_armies[s] do continue
        for p in 0 ..< aw.num_provs do aw.scratch_supply[p] = 0.0
        clear(&aw.scratch_queue)

        // Источники снабжения: неосаждённые подконтрольные провинции державы/союзников
        for p in 0 ..< aw.num_provs {
            pv := &aw.prov_views[p]
            if is_friendly_prov(aw, u16(s), pv) && !aw.prov_sieges[p].active {
                aw.scratch_supply[p] = 1.0
                append(&aw.scratch_queue, u16(p))
            }
        }

        head := 0
        for head < len(aw.scratch_queue) {
            cur := aw.scratch_queue[head]
            head += 1
            cur_sup := aw.scratch_supply[cur]
            if cur_sup <= 0.15 do continue

            off := aw.prov_adj_offset[cur]
            cnt := aw.prov_adj_count[cur]
            if off + cnt > len(aw.prov_adj_list) do continue
            for i in 0 ..< cnt {
                nb := aw.prov_adj_list[off + i]
                if int(nb) >= aw.num_provs do continue
                npv := &aw.prov_views[nb]
                // Незахваченная вражеская крепость обрезает линию снабжения дальше!
                if is_hostile_prov(aw, u16(s), npv) && npv.fort_level > 0.5 && npv.fort_integrity > 0.25 {
                    aw.scratch_supply[nb] = max(aw.scratch_supply[nb], 0.10)
                    continue
                }
                cost := aw.prov_adj_cost[off + i]
                nxt_sup := max(0.05, cur_sup - 0.14 * cost)
                if nxt_sup > aw.scratch_supply[nb] + 0.01 {
                    aw.scratch_supply[nb] = nxt_sup
                    append(&aw.scratch_queue, nb)
                }
            }
        }

        for &u in aw.units {
            if u.alive != ARMY_DEAD && int(u.owner_state) == s && int(u.prov_id) < aw.num_provs {
                u.env_supply = aw.scratch_supply[u.prov_id]
            }
        }
    }
}

// Постшаг: пространственное разрешение боёв/осад/воздействий и сводка по странам
army_post_step :: proc(aw: ^Army_World) {
    for s in 0 ..< geo.MAX_STATES do aw.outputs[s] = {}

    army_rebuild_prov_index(aw)

    for p in 0 ..< aw.num_provs {
        army_resolve_province(aw, p)
    }

    for i in 0 ..< len(aw.units) {
        u := &aw.units[i]
        if u.alive == ARMY_DEAD {
        // Очистка слота, если умер во время шага
            continue
        }
        st := int(u.owner_state)
        if st >= geo.MAX_STATES do continue
        out := &aw.outputs[st]
        man := army_total_manpower(u)
        if man < 0.05 {
            u.alive = ARMY_DEAD
            append(&aw.free_slots, u16(i))
            continue
        }
        out.active_armies   += 1
        out.active_manpower += man
        out.upkeep_required += u.daily_upkeep
        out.loot_captured   += u.loot_buffer
        u.loot_buffer        = 0.0

        for e in 0 ..< ARMY_ESTATE_COUNT {
            out.casualties_by_estate[e] += u.day_casualties[e]
        }
        if u.mutinous {
            out.mutiny_count += 1
            out.mutiny_leader = u.commander
        }
    }
}

army_step_world_single :: proc(aw: ^Army_World, day: int) {
    aw.cur_day = day
    clear(&aw.events)
    army_pre_step(aw)
    for i in 0 ..< len(aw.units) {
        army_step_unit(aw, i)
    }
    army_post_step(aw)
}

army_step_world_parallel :: proc(aw: ^Army_World, sh: ^Army_Shared, day: int) {
    aw.cur_day = day
    clear(&aw.events)
    army_pre_step(aw)

    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)

    army_post_step(aw)
}

army_pool_start :: proc(aw: ^Army_World, n_threads: int) -> (sh: ^Army_Shared, workers: []Army_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Army_Shared)
    sh.aw = aw
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Army_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Army_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], army_worker_proc)
    }
    return
}

army_pool_stop :: proc(sh: ^Army_Shared, workers: []Army_Worker, threads: []^thread.Thread) {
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