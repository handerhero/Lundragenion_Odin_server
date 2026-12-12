package currency

import "core:sync"
import "core:thread"

Currency_Shared :: struct {
    cw:        ^Currency_World,
    bar_start: sync.Barrier,
    bar_end:   sync.Barrier,
    stop:      bool,
}

Currency_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Currency_Shared,
}

@(private)
currency_worker_proc :: proc(data: rawptr) {
    w  := (^Currency_Worker)(data)
    sh := w.sh
    cw := sh.cw

    for {
        sync.barrier_wait(&sh.bar_start)
        if sh.stop do break

        for c := w.tid; c < MAX_CURRENCIES; c += w.n_threads {
            currency_step_def(cw, c)
        }
        for p := w.tid; p < cw.num_provs; p += w.n_threads {
            currency_step_province(cw, p)
        }
        sync.barrier_wait(&sh.bar_end)
    }
}

// Предшаг: сбор реальной денежной массы каждой валюты по миру
currency_pre_step :: proc(cw: ^Currency_World, country_treasury: []f64 = nil) {
    cw.tmp_supply  = {}
    cw.tmp_hoard   = {}
    cw.tmp_foreign = {}
    cw.tmp_bullion = {}

    for c in 0 ..< MAX_CURRENCIES {
        if cw.currencies[c].alive && c < len(country_treasury) {
            cw.tmp_supply[c] += max(0.0, country_treasury[c])
        }
    }
    for &w in cw.wallets {
        s_dom := int(w.owner_state)
        if s_dom < MAX_CURRENCIES do cw.tmp_bullion[s_dom] += w.bullion
        for &sl in w.slots {
            cid := int(sl.currency_id)
            if cid >= MAX_CURRENCIES || !cw.currencies[cid].alive do continue
            cw.tmp_supply[cid] += sl.circ + sl.hoard
            if cid == int(w.primary_curr) {
                cw.tmp_hoard[cid] += sl.hoard
            } else {
                cw.tmp_foreign[cid] += sl.circ + sl.hoard
            }
        }
        lt_c := int(w.local_treasury_curr)
        if lt_c < MAX_CURRENCIES do cw.tmp_supply[lt_c] += w.local_treasury_amt
    }
}

// Постшаг (1 поток): применение банковского кредита и безэмиссионный клиринг FX_Pool (0.0 cons_err)
currency_post_step :: proc(cw: ^Currency_World) {
// 1. Ввод / сжатие банковских кредитных денег в слот 0 провинций страны
    for c in 0 ..< MAX_CURRENCIES {
        def := &cw.currencies[c]
        if !def.alive do continue
        delta := cw.state_out[c].credit_delta
        if abs(delta) < 1e-9 do continue

        // Считаем базу слота 0 по провинциям этой страны
        prov_sum := 0.0
        first_p  := -1
        for i in 0 ..< cw.num_provs {
            w := &cw.wallets[i]
            if int(w.primary_curr) == c {
                if first_p < 0 do first_p = i
                prov_sum += max(0.01, w.slots[0].circ + w.slots[0].hoard)
            }
        }
        if first_p < 0 || prov_sum <= 0.0 do continue

        applied := 0.0
        for i in 0 ..< cw.num_provs {
            w := &cw.wallets[i]
            if int(w.primary_curr) != c do continue
            share := max(0.01, w.slots[0].circ + w.slots[0].hoard) / prov_sum
            d     := delta * share
            if d >= 0.0 {
                w.slots[0].circ += d
                applied         += d
            } else {
                take := min(w.slots[0].circ, -d)
                w.slots[0].circ -= take
                applied         -= take
            }
        }
        // Остаток округления для +delta докидываем в первую провинцию
        if delta > 0.0 {
            rem := delta - applied
            cw.wallets[first_p].slots[0].circ += rem
            applied += rem
        }
        def.credit_supply    = max(0.0, def.credit_supply + applied)
        def.total_credit_net += applied
    }

    // 2. Однопоточный клиринг всех валютных обменов через FX_Pool (без печати денег!)
    for c in 0 ..< MAX_CURRENCIES {
        q := &cw.fx_queues[c]
        if len(q^) == 0 do continue
        for &ord in q^ {
            fc := int(ord.from_curr)
            tc := int(ord.to_curr)
            if fc >= MAX_CURRENCIES || tc >= MAX_CURRENCIES || fc == tc do continue
            if !cw.currencies[fc].alive || !cw.currencies[tc].alive do continue

            spread := 0.985 // 1.5% комиссия пулу менял
            rate   := f64(cw.currencies[fc].fx_rate / max(0.02, cw.currencies[tc].fx_rate)) * spread
            want_to := ord.amount_from * rate
            if want_to <= 0.0 || cw.currencies[tc].fx_pool_reserve < want_to do continue

            switch ord.kind {
            case .Prov_Flight_Swap:
                p := int(ord.prov_id)
                if p >= 0 && p < cw.num_provs {
                    w := &cw.wallets[p]
                    actual_from := min(w.slots[0].hoard, ord.amount_from)
                    actual_to   := actual_from * rate
                    if actual_from > 0.0 && cw.currencies[tc].fx_pool_reserve >= actual_to {
                        if currency_wallet_add(cw, p, ord.to_curr, 0.0, actual_to) {
                            w.slots[0].hoard                -= actual_from
                            cw.currencies[fc].fx_pool_reserve += actual_from
                            cw.currencies[tc].fx_pool_reserve -= actual_to
                        }
                    }
                }
            case .Actor_Convert, .Treasury_Swap:
            // Обрабатывается через engine при подключении кошельков персоналий/казны
            }
        }
        clear(q)
    }

    // 3. Обновление сводки долларизации по странам
    dol_sum: [MAX_CURRENCIES]f32
    dol_cnt: [MAX_CURRENCIES]int
    for &w in cw.wallets {
        s := int(w.owner_state)
        if s < MAX_CURRENCIES {
            dol_sum[s] += w.dollarization
            dol_cnt[s] += 1
        }
    }
    for c in 0 ..< MAX_CURRENCIES {
        if dol_cnt[c] > 0 {
            cw.state_out[c].dollarization_avg = dol_sum[c] / f32(dol_cnt[c])
        }
    }
}

currency_step_world_single :: proc(cw: ^Currency_World, day: int, country_treasury: []f64 = nil) {
    cw.cur_day = day
    clear(&cw.events)
    currency_pre_step(cw, country_treasury)
    for c in 0 ..< MAX_CURRENCIES do currency_step_def(cw, c)
    for p in 0 ..< cw.num_provs   do currency_step_province(cw, p)
    currency_post_step(cw)
}

currency_step_world_parallel :: proc(cw: ^Currency_World, sh: ^Currency_Shared, day: int, country_treasury: []f64 = nil) {
    cw.cur_day = day
    clear(&cw.events)
    currency_pre_step(cw, country_treasury)

    sync.barrier_wait(&sh.bar_start)
    sync.barrier_wait(&sh.bar_end)

    currency_post_step(cw)
}

currency_pool_start :: proc(cw: ^Currency_World, n_threads: int) -> (sh: ^Currency_Shared, workers: []Currency_Worker, threads: []^thread.Thread) {
    nt := clamp(n_threads, 1, 16)
    sh = new(Currency_Shared)
    sh.cw = cw
    sync.barrier_init(&sh.bar_start, nt + 1)
    sync.barrier_init(&sh.bar_end,   nt + 1)

    workers = make([]Currency_Worker, nt)
    threads = make([]^thread.Thread, nt)
    for i in 0 ..< nt {
        workers[i] = Currency_Worker{tid = i, n_threads = nt, sh = sh}
        threads[i] = thread.create_and_start_with_data(&workers[i], currency_worker_proc)
    }
    return
}

currency_pool_stop :: proc(sh: ^Currency_Shared, workers: []Currency_Worker, threads: []^thread.Thread) {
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