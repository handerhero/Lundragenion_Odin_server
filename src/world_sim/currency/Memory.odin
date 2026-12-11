package currency

import "base:runtime"
import "core:math/rand"
import geo "../geo"

currency_world_init :: proc(cw: ^Currency_World, num_provs: int, seed := u64(9001)) {
    cw^ = {}
    cw.num_provs = num_provs
    cw.wallets   = make([]Prov_Wallet, num_provs)
    cw.events    = make([dynamic]Currency_Event, 0, 64)

    for c in 0 ..< MAX_CURRENCIES {
        cw.state_rng[c] = runtime.default_random_generator(&cw.state_rng_state[c])
        rand.reset(seed + u64(c + 1) * 49999, cw.state_rng[c])
        cw.fx_queues[c] = make([dynamic]FX_Order, 0, 32)
    }
}

currency_world_destroy :: proc(cw: ^Currency_World) {
    delete(cw.wallets)
    delete(cw.events)
    for c in 0 ..< MAX_CURRENCIES {
        delete(cw.fx_queues[c])
    }
}

currency_init_country :: proc(
cw: ^Currency_World,
state_id: int,
gov: geo.Government_Type,
purity: f32,
tech_era: f32,
fx_pool_seed: f64,
) {
    if state_id < 0 || state_id >= MAX_CURRENCIES do return
    regime := Monetary_Regime.Metallic_Coin
    if gov == .Merchant_Republic && tech_era >= 1.05 do regime = .Banking_Notes

    cw.currencies[state_id] = Currency_Def{
        id              = u16(state_id),
        issuer_state    = u16(state_id),
        alive           = true,
        regime          = regime,
        purity          = clamp(purity, 0.2, 1.0),
        fx_rate         = clamp(purity * 1.05, 0.3, 1.3),
        prev_fx_rate    = clamp(purity * 1.05, 0.3, 1.3),
        reserve_ratio   = 0.30,
        bank_health     = 0.85,
        fx_pool_reserve = max(0.0, fx_pool_seed),
    }
}

currency_init_prov_wallet :: proc(
cw: ^Currency_World,
prov_id: int,
owner_state: u16,
init_circ, init_hoard, init_treas, init_bullion: f64,
) {
    if prov_id < 0 || prov_id >= cw.num_provs do return
    w := &cw.wallets[prov_id]
    w^ = Prov_Wallet{
        owner_state         = owner_state,
        primary_curr        = owner_state,
        bullion             = max(0.0, init_bullion),
        local_treasury_curr = owner_state,
        local_treasury_amt  = max(0.0, init_treas),
    }
    w.slots[0] = Currency_Slot{
        currency_id = owner_state,
        circ        = max(0.0, init_circ),
        hoard       = max(0.0, init_hoard),
    }
    for k in 1 ..< MAX_PROV_SLOTS {
        w.slots[k].currency_id = 0xFFFF
    }
}

// Фиксация начального объёма каждой валюты (вызывать один раз после инициализации всех модулей)
currency_snapshot_initial :: proc(cw: ^Currency_World, country_treasury: []f64, persona_wealth_by_curr: []f64 = nil) {
    for c in 0 ..< MAX_CURRENCIES {
        def := &cw.currencies[c]
        if !def.alive do continue
        tot := def.fx_pool_reserve
        if c < len(country_treasury) do tot += country_treasury[c]
        if persona_wealth_by_curr != nil && c < len(persona_wealth_by_curr) do tot += persona_wealth_by_curr[c]
        for &w in cw.wallets {
            for &s in w.slots {
                if int(s.currency_id) == c do tot += s.circ + s.hoard
            }
            if int(w.local_treasury_curr) == c do tot += w.local_treasury_amt
        }
        def.m_initial = tot
    }
}

// Безопасное добавление денег в кошелёк провинции (в нужный слот валюты, не печатая из воздуха!)
currency_wallet_add :: proc(cw: ^Currency_World, prov_id: int, curr_id: u16, amt_circ, amt_hoard: f64) -> bool {
    if prov_id < 0 || prov_id >= cw.num_provs || (amt_circ == 0.0 && amt_hoard == 0.0) do return false
    w := &cw.wallets[prov_id]

    // 1. Ищем существующий слот этой валюты
    empty_i := -1
    weak_i  := -1
    weak_v  := 1e30
    for k in 0 ..< MAX_PROV_SLOTS {
        if w.slots[k].currency_id == curr_id {
            w.slots[k].circ  = max(0.0, w.slots[k].circ  + amt_circ)
            w.slots[k].hoard = max(0.0, w.slots[k].hoard + amt_hoard)
            return true
        }
        if k > 0 && w.slots[k].currency_id == 0xFFFF && empty_i < 0 {
            empty_i = k
        } else if k > 0 {
            val := (w.slots[k].circ + w.slots[k].hoard) * f64(max(0.01, cw.currencies[w.slots[k].currency_id].fx_rate))
            if val < weak_v { weak_v = val; weak_i = k }
        }
    }

    // 2. Занимаем пустой иностранный слот
    if empty_i >= 0 {
        w.slots[empty_i] = Currency_Slot{currency_id = curr_id, circ = max(0.0, amt_circ), hoard = max(0.0, amt_hoard)}
        return true
    }

    // 3. Вытесняем самый слабый слот (конвертируя остаток через FX_Pool в слот 0 при наличии ликвидности)
    if weak_i > 0 {
        old_c := w.slots[weak_i].currency_id
        old_amt := w.slots[weak_i].circ + w.slots[weak_i].hoard
        if old_amt > 0.0 && int(old_c) < MAX_CURRENCIES {
            rate := f64(cw.currencies[old_c].fx_rate / max(0.01, cw.currencies[w.primary_curr].fx_rate))
            want_prim := old_amt * rate
            if cw.currencies[w.primary_curr].fx_pool_reserve >= want_prim {
                cw.currencies[old_c].fx_pool_reserve += old_amt
                cw.currencies[w.primary_curr].fx_pool_reserve -= want_prim
                w.slots[0].circ += want_prim
            } else {
            // Если в пуле нет местной валюты — старый остаток уходит в пул, а новая валюта не ставится (или теряем только принудительный обмен)
            // Для строгого 0.0 cons_err просто кладём old_amt в FX_Pool только если обмен состоялся!
                return false
            }
        }
        w.slots[weak_i] = Currency_Slot{currency_id = curr_id, circ = max(0.0, amt_circ), hoard = max(0.0, amt_hoard)}
        return true
    }
    return false
}

// Смена владельца провинции (смена primary_curr без потери прежних монет — старая валюта сдвигается в слот 1..3!)
currency_on_province_owner_changed :: proc(cw: ^Currency_World, prov_id: int, new_owner: u16) {
    if prov_id < 0 || prov_id >= cw.num_provs do return
    w := &cw.wallets[prov_id]
    old_c := w.slots[0].currency_id
    if old_c == new_owner {
        w.owner_state  = new_owner
        w.primary_curr = new_owner
        return
    }
    old_circ, old_hoard := w.slots[0].circ, w.slots[0].hoard

    // Если новая валюта уже была в иностранном слоте — переносим её в слот 0
    found_new := Currency_Slot{currency_id = new_owner}
    for k in 1 ..< MAX_PROV_SLOTS {
        if w.slots[k].currency_id == new_owner {
            found_new = w.slots[k]
            w.slots[k] = Currency_Slot{currency_id = 0xFFFF}
            break
        }
    }
    w.owner_state  = new_owner
    w.primary_curr = new_owner
    w.slots[0]     = found_new
    if old_circ + old_hoard > 0.0 {
        if !currency_wallet_add(cw, prov_id, old_c, old_circ, old_hoard) {
        // Запасной сброс в FX_Pool старой страны без потери единицы
            if int(old_c) < MAX_CURRENCIES do cw.currencies[old_c].fx_pool_reserve += (old_circ + old_hoard)
        }
    }
}

// Двусторонняя оплата торговли в мультивалютной экономике (строгий 0.0 cons_err!)
// Покупатель (dst) платит валютой продавца (если она у него есть), либо своей (оседает у продавца!)
currency_settle_trade :: proc(
cw: ^Currency_World,
src_prov, dst_prov: int,
gold_value: f64,
tariff_frac: f64,
) -> (paid_gold_std: f64, ok: bool) {
    if src_prov < 0 || dst_prov < 0 || src_prov >= cw.num_provs || dst_prov >= cw.num_provs do return 0.0, false
    if gold_value <= 0.0 do return 0.0, false

    w_src := &cw.wallets[src_prov]
    w_dst := &cw.wallets[dst_prov]
    src_c := w_src.primary_curr
    dst_c := w_dst.primary_curr

    // Ищем у покупателя (dst) либо валюту продавца (src_c), либо его собственную (dst_c)
    pay_slot_idx := -1
    pay_curr     := dst_c
    for k in 0 ..< MAX_PROV_SLOTS {
        if w_dst.slots[k].currency_id == src_c && w_dst.slots[k].circ > 1e-6 {
            pay_slot_idx = k; pay_curr = src_c; break
        }
    }
    if pay_slot_idx < 0 {
        if w_dst.slots[0].circ > 1e-6 {
            pay_slot_idx = 0; pay_curr = dst_c
        } else {
            return 0.0, false
        }
    }

    fx := f64(max(0.02, cw.currencies[pay_curr].fx_rate))
    need_units := (gold_value / fx) * (1.0 + max(0.0, tariff_frac))
    avail := w_dst.slots[pay_slot_idx].circ * 0.18
    if avail <= 1e-9 do return 0.0, false

    actual_units := min(need_units, avail)
    actual_gold  := (actual_units / (1.0 + max(0.0, tariff_frac))) * fx
    pay_units    := actual_gold / fx
    tax_units    := actual_units - pay_units

    // Перевод товара-оплаты продавцу, пошлины — в местную казну покупателя (строго в этой же валюте или через обмен!)
    if !currency_wallet_add(cw, src_prov, pay_curr, pay_units, 0.0) do return 0.0, false

    w_dst.slots[pay_slot_idx].circ -= actual_units
    // Пошлина остаётся в обращении/казне покупателя (при совпадении валют — в local_treasury, иначе в слот 0/пул)
    if pay_curr == w_dst.local_treasury_curr {
        w_dst.local_treasury_amt += tax_units
    } else {
    // Кладем пошлину обратно в слот покупателя той же валюты или передаём через пул в местную казну
        if cw.currencies[w_dst.local_treasury_curr].fx_pool_reserve >= tax_units * (fx / f64(max(0.02, cw.currencies[w_dst.local_treasury_curr].fx_rate))) {
            conv := tax_units * (fx / f64(max(0.02, cw.currencies[w_dst.local_treasury_curr].fx_rate)))
            cw.currencies[pay_curr].fx_pool_reserve                  += tax_units
            cw.currencies[w_dst.local_treasury_curr].fx_pool_reserve -= conv
            w_dst.local_treasury_amt                                 += conv
        } else {
            w_dst.slots[pay_slot_idx].circ += tax_units // не смогли растаможить чужой валютой — возврат в кошелёк
        }
    }

    cw.currencies[pay_curr].trade_net_flow += pay_gold_std
    if src_c != dst_c {
        cw.currencies[src_c].trade_net_flow += actual_gold
        cw.currencies[dst_c].trade_net_flow -= actual_gold
    }
    return actual_gold, true
}

// Полный повалютный аудит (0.0 cons_err для КАЖДОЙ валюты!)
currency_audit_conservation :: proc(
cw: ^Currency_World,
country_treasury: []f64,
persona_wealth_by_curr: []f64 = nil,
army_loot_by_curr: []f64 = nil,
) -> (max_err: f64) {
    actual: [MAX_CURRENCIES]f64
    for c in 0 ..< MAX_CURRENCIES {
        def := &cw.currencies[c]
        if !def.alive do continue
        actual[c] = def.fx_pool_reserve
        if c < len(country_treasury) do actual[c] += country_treasury[c]
        if persona_wealth_by_curr != nil && c < len(persona_wealth_by_curr) do actual[c] += persona_wealth_by_curr[c]
        if army_loot_by_curr != nil && c < len(army_loot_by_curr) do actual[c] += army_loot_by_curr[c]
    }
    for &w in cw.wallets {
        for &s in w.slots {
            if int(s.currency_id) < MAX_CURRENCIES {
                actual[s.currency_id] += s.circ + s.hoard
            }
        }
        if int(w.local_treasury_curr) < MAX_CURRENCIES {
            actual[w.local_treasury_curr] += w.local_treasury_amt
        }
    }
    for c in 0 ..< MAX_CURRENCIES {
        def := &cw.currencies[c]
        if !def.alive do continue
        expected := def.m_initial + def.total_minted + def.total_credit_net - def.total_burned
        err := abs(actual[c] - expected)
        cw.cons_err_per_curr[c] = err
        if err > max_err do max_err = err
    }
    cw.max_cons_err = max_err
    return
}