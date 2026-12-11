package currency

import "core:math"
import "core:math/rand"
import curves "../curves"

// Эволюция денежной системы, курса, кредитного мультипликатора и банковских паник по одной валюте
currency_step_def :: proc(cw: ^Currency_World, c_idx: int) {
    def := &cw.currencies[c_idx]
    inp := &cw.state_in[c_idx]
    out := &cw.state_out[c_idx]
    out^ = {}
    if !def.alive || !inp.alive do return

    r := cw.state_rng[c_idx]
    def.prev_fx_rate = def.fx_rate
    def.purity       = clamp(def.purity + 0.05 * (inp.purity_target - def.purity), 0.10, 1.0)

    pop_density := f32(inp.pop_total / max(1.0, inp.area_km2_total))

    // 1. Усиление банкинга в Магократии кристаллами маны (без превращения кристаллов в деньги!)
    mana_bonus := f32(0.0)
    if inp.mana_crystal_avail > 0.01 && inp.arcane_inst > 0.10 {
        m_scale := f32(1.0) if inp.gov_type == .Magocracy else f32(0.35)
        mana_bonus = clamp(0.26 * curves.hill2(inp.mana_crystal_avail, 0.45) * (0.35 + 0.65 * inp.arcane_inst) * m_scale, 0.0, 0.28)
    }
    def.mana_vault_bonus = mana_bonus

    // 2. Плавный переход между денежными эпохами (без жёстких порогов!)
    bank_ready := curves.smooth5(inp.tech_era, 0.90, 1.30) *
    curves.hill2(pop_density * 0.4 + inp.merchants_share * 3.0, 0.55) *
    curves.smooth5(inp.credit_trust, 0.32, 0.78)

    fiat_ready := curves.smooth5(inp.tech_era, 1.15, 1.65) *
    curves.smooth5(inp.bureaucracy_eff, 0.52, 0.88) *
    curves.smooth5(inp.credit_trust, 0.52, 0.88) *
    curves.hill2(pop_density * 0.6 + inp.merchants_share * 2.0, 0.60)

    switch def.regime {
    case .Metallic_Coin:
        if def.purity < 0.78 && rand.float64(r) < f64(curves.rate_to_prob(0.60 * curves.smooth5(0.82 - def.purity, 0.0, 0.45), 1.0)) {
            def.regime = .Debased_Coin
            out.last_event = .Regime_Changed
        } else if rand.float64(r) < f64(curves.rate_to_prob(0.45 * bank_ready, 1.0)) {
            def.regime = .Banking_Notes
            out.last_event = .Regime_Changed
            append(&cw.events, Currency_Event{day = cw.cur_day, curr_id = u16(c_idx), kind = .Regime_Changed, fx_rate = def.fx_rate})
        }
    case .Debased_Coin:
        if def.purity > 0.86 && rand.float64(r) < f64(curves.rate_to_prob(0.35 * curves.smooth5(def.purity, 0.84, 0.98), 1.0)) {
            def.regime = .Metallic_Coin
            out.last_event = .Regime_Changed
        } else if rand.float64(r) < f64(curves.rate_to_prob(0.35 * bank_ready, 1.0)) {
            def.regime = .Banking_Notes
            out.last_event = .Regime_Changed
        }
    case .Banking_Notes:
        if rand.float64(r) < f64(curves.rate_to_prob(0.28 * fiat_ready, 1.0)) {
            def.regime = .Fiat_Managed
            out.last_event = .Regime_Changed
            append(&cw.events, Currency_Event{day = cw.cur_day, curr_id = u16(c_idx), kind = .Regime_Changed, fx_rate = def.fx_rate})
        } else if def.bank_health < 0.22 && rand.float64(r) < f64(curves.rate_to_prob(0.50 * curves.smooth5(0.28 - def.bank_health, 0.0, 0.25), 1.0)) {
            def.regime = .Debased_Coin
            out.last_event = .Bank_Run
        }
    case .Fiat_Managed:
    // Гиперинфляция и отказ рынка от фиата откатывают систему обратно к звонкой/порченой монете
        if def.fx_rate < 0.22 && rand.float64(r) < f64(curves.rate_to_prob(0.45 * curves.smooth5(0.30 - def.fx_rate, 0.0, 0.25), 1.0)) {
            def.regime = .Debased_Coin
            out.last_event = .Currency_Crisis
            append(&cw.events, Currency_Event{day = cw.cur_day, curr_id = u16(c_idx), kind = .Currency_Crisis, fx_rate = def.fx_rate})
        }
    }

    // 3. Банковское здоровье, кредитный мультипликатор и Bank Run
    tot_sup := max(1.0, cw.tmp_supply[c_idx])
    hoard_b := max(0.0, cw.tmp_hoard[c_idx])
    bull_b  := max(0.0, cw.tmp_bullion[c_idx])

    health_tgt := clamp(
    0.35 * inp.credit_trust + 0.30 * inp.op_legit + 0.20 * (1.0 - min(f32(1.0), inp.fiscal_stress * 0.5)) +
    mana_bonus - (0.12 if inp.at_war else 0.0),
    0.05, 1.0,
    )
    def.bank_health += 0.025 * (health_tgt - def.bank_health)

    if def.regime == .Banking_Notes || def.regime == .Fiat_Managed {
        max_lev := f64(1.8 + (0.9 if def.regime == .Fiat_Managed else 0.0)) * f64(1.0 + mana_bonus)
        tgt_credit := hoard_b * max_lev * f64(def.bank_health)
        // Ограничение: при панике сжигаем не больше имеющегося кредита
        delta := 0.02 * (tgt_credit - def.credit_supply)
        // Банковская паника (Bank Run) при резком падении здоровья банков
        p_run := curves.rate_to_prob(0.90 * curves.smooth5(0.42 - def.bank_health, 0.0, 0.35) * (1.0 - mana_bonus * 1.5), 1.0)
        if p_run > 0.0 && rand.float64(r) < f64(p_run) && def.credit_supply > 1.0 {
            delta = -def.credit_supply * 0.22
            out.last_event = .Bank_Run
            append(&cw.events, Currency_Event{day = cw.cur_day, curr_id = u16(c_idx), kind = .Bank_Run, fx_rate = def.fx_rate, amount = -delta})
        }
        out.credit_delta = delta
    } else if def.credit_supply > 0.0 {
        out.credit_delta = -min(def.credit_supply, max(0.1, def.credit_supply * 0.05))
    }

    // 4. Плавающий курс валюты (FX Rate к золотому эталону 1.0)
    res_cov := clamp(f32(bull_b / max(1.0, tot_sup * 0.15)), 0.0, 1.5)
    def.reserve_ratio = res_cov

    // Уравнение Фишера (MV = PY): избыточная масса относительно реального ВВП давит курс вниз
    gdp_anchor := clamp(f32((inp.gdp_real * 3.2) / max(1.0, tot_sup * 0.06)), 0.12, 2.50)

    backing := f32(1.0)
    switch def.regime {
    case .Metallic_Coin, .Debased_Coin:
        backing = 0.15 + 0.85 * def.purity * (0.65 + 0.35 * min(1.2, res_cov))
    case .Banking_Notes:
        backing = (0.30 * def.purity + 0.70 * def.bank_health) * (0.55 + 0.45 * gdp_anchor)
    case .Fiat_Managed:
        inst_trust := clamp(inp.credit_trust * 0.55 + inp.op_legit * 0.45, 0.10, 1.0)
        backing = gdp_anchor * (0.20 + 0.85 * inst_trust) * (1.0 - 0.30 * curves.smooth5(inp.fiscal_stress, 0.8, 2.0))
    }

    // Торговый баланс и статус резервной валюты
    trade_push := clamp(f32(def.trade_net_flow / max(1.0, inp.gdp_real * 0.6 + 10.0)), -0.25, 0.25)
    def.foreign_demand = cw.tmp_foreign[c_idx]
    res_priv := clamp(f32(def.foreign_demand / max(1.0, tot_sup)), 0.0, 0.30)

    tgt_fx := clamp(backing * (1.0 + trade_push + res_priv), 0.05, 3.80)
    def.fx_rate += 0.04 * (tgt_fx - def.fx_rate)

    daily_inf := (def.prev_fx_rate - def.fx_rate) / max(0.01, def.prev_fx_rate)
    def.inflation_rate = clamp(def.inflation_rate * 0.96 + daily_inf * 360.0 * 0.04, -0.50, 5.00)
    if def.inflation_rate > 0.60 && out.last_event == .None {
        out.last_event = .Hyperinflation
    }

    def.trade_net_flow = 0.0
    out.regime         = def.regime
    out.fx_rate        = def.fx_rate
    out.inflation_rate = def.inflation_rate
    out.bank_health    = def.bank_health
    out.currency_stress = clamp(curves.smooth5(0.70 - def.fx_rate, 0.0, 0.60) + curves.smooth5(def.inflation_rate, 0.10, 0.80), 0.0, 1.0)
}

// Шаг мультивалютного кошелька одной провинции: пересчёт ликвидности и валютное замещение (Грешем)
currency_step_province :: proc(cw: ^Currency_World, p_idx: int) {
    w := &cw.wallets[p_idx]
    dom_c := int(w.primary_curr)
    if dom_c >= MAX_CURRENCIES do return

    dom_fx := max(0.02, cw.currencies[dom_c].fx_rate)
    dom_val := (w.slots[0].circ + w.slots[0].hoard) * f64(dom_fx)

    tot_liq := w.bullion + w.slots[0].circ * f64(dom_fx)
    for_val := w.bullion

    best_for_c := u16(0xFFFF)
    best_for_fx := dom_fx * 1.15 // меняем, только если чужая заметно крепче!

    for k in 1 ..< MAX_PROV_SLOTS {
        cid := w.slots[k].currency_id
        if int(cid) >= MAX_CURRENCIES || !cw.currencies[cid].alive do continue
        fx := max(0.02, cw.currencies[cid].fx_rate)
        v  := (w.slots[k].circ + w.slots[k].hoard) * f64(fx)
        for_val += v
        tot_liq += w.slots[k].circ * f64(fx)

        if fx > best_for_fx {
            best_for_fx = fx
            best_for_c  = cid
        }
        // Закон Грешема: сильную валюту прячут в кубышку, если своя обесценивается
        if fx > dom_fx * 1.10 && w.slots[k].circ > 0.01 {
            hoard_mv := w.slots[k].circ * 0.04
            w.slots[k].circ  -= hoard_mv
            w.slots[k].hoard += hoard_mv
        }
    }

    w.effective_liquidity = tot_liq
    w.dollarization       = clamp(f32(for_val / max(1e-6, for_val + dom_val)), 0.0, 1.0)

    // Если местная валюта падает и в регионе/соседях есть твёрдая — часть кубышки уходит на обмен в твёрдую
    dom_inf := cw.currencies[dom_c].inflation_rate
    if best_for_c != 0xFFFF && (dom_inf > 0.12 || dom_fx < 0.72) && w.slots[0].hoard > 0.5 {
        swap_amt := min(w.slots[0].hoard * 0.05, w.slots[0].hoard)
        if swap_amt > 0.05 {
            append(&cw.fx_queues[dom_c], FX_Order{
                kind        = .Prov_Flight_Swap,
                from_curr   = w.primary_curr,
                to_curr     = best_for_c,
                prov_id     = u16(p_idx),
                amount_from = swap_amt,
            })
        }
    }
}