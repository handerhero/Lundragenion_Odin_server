package country

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:math/rand"
import geo "../geo"

is_bad :: #force_inline proc(x: f64) -> bool {
    return math.is_nan(x) || math.is_inf(x)
}

sdiv :: #force_inline proc(a, b, fallback: f64) -> f64 {
    if abs(b) < ECON_EPS do return fallback
    r := a / b
    if is_bad(r) do return fallback
    return r
}

sclamp :: #force_inline proc(x, lo, hi, fallback: f64) -> f64 {
    if is_bad(x) do return fallback
    return min(max(x, lo), hi)
}

sigmoid :: proc(x: f64) -> f64 {
    if math.is_nan(x) do return 0.5
    xc := sclamp(x, -40.0, 40.0, 0.0)
    if xc >= 0 do return 1.0 / (1.0 + math.exp(-xc))
    e := math.exp(xc)
    return e / (1.0 + e)
}

regime_magic_mult :: #force_inline proc(gov: geo.Government_Type) -> f64 {
    switch gov {
    case .Magocracy:         return 1.65
    case .Merchant_Republic: return 0.90
    case .Absolute_Monarchy: return 0.85
    case .Feudal_Monarchy, .Noble_Oligarchy, .Military_Junta: return 0.75
    case .Theocracy:         return 0.15
    }
    return 0.75
}

country_fix :: proc(x: ^f64, lo, hi, fallback: f64) -> int {
    if is_bad(x^) || x^ < lo || x^ > hi {
        x^ = sclamp(x^, lo, hi, fallback)
        return 1
    }
    return 0
}

country_guard_state :: proc(cw: ^Country_World, s: int) {
    if !cw.state_alive[s] do return
    n := 0
    n += country_fix(&cw.treasury[s],    0.0, 1e15, 0.0)
    n += country_fix(&cw.coin_purity[s], 0.05, 1.0, 0.5)
    n += country_fix(&cw.power_score[s], 0.0, 1e12, 0.0)
    if n > 0 do intrinsics.atomic_add(&cw.inv_repairs, n)
}

add_event :: proc(cw: ^Country_World, day: int, format: string, args: ..any) {
    msg := fmt.aprintf(format, ..args)
    append(&cw.events, Country_Event{day = day, msg = msg})
}

add_event_state :: proc(cw: ^Country_World, s: int, format: string, args: ..any) {
    msg := fmt.aprintf(format, ..args)
    append(&cw.state_events[s], Country_Event{day = cw.cur_day, msg = msg})
}

@(private)
effective_war_auth_share :: proc(app: ^State_Apparatus, e: Estate) -> f32 {
    base := REGIME_WAR_AUTH_SHARE[int(app.gov_type)][int(e)]
    if app.mode == .Totalitarian {
        return 0.75 if e == .Crown else base * 0.35
    }
    if app.decision_rule == .Veto_Players || app.decision_rule == .Council_Majority {
        if e == .Crown do return base * 0.65
        return base + app.estates[e].power_share * 0.25
    }
    return base
}

@(private)
step_budget_session :: proc(cw: ^Country_World, s: int, pop_total, pl: f64, fiscal_stress: f64) {
    app := &cw.apparatus[s]
    pin := &cw.prov_in[s]
    prs := &cw.pers_in[s]
    out := &cw.step_out[s]
    b   := &app.budget

    // Если столица сменилась и нет перенесённой сессии — привязываем к столице
    if b.assembly_prov == 0 && pin.capital_prov != 0 {
        b.assembly_prov = pin.capital_prov
    }

    // Расплата по действующим долговым траншам (100% возврат денег в обращение)
    for &dt in app.debts {
        if !dt.active do continue
        interest := dt.principal * f64(dt.interest_rate)
        paid_i   := min(max(0.0, cw.treasury[s] * 0.25), interest)
        cw.treasury[s]          -= paid_i
        out.money_to_provs_circ += paid_i
        if paid_i < interest * 0.90 {
            app.credit_trust = max(0.08, app.credit_trust - 0.005)
            app.estates[dt.lender_estate].grievance = min(1.0, app.estates[dt.lender_estate].grievance + 0.012)
        }
        if dt.days_remaining > 0 {
            dt.days_remaining -= 1
        } else {
        // Погашение тела долга
            repay := min(max(0.0, cw.treasury[s] * 0.45), dt.principal)
            cw.treasury[s]          -= repay
            out.money_to_provs_circ += repay
            dt.principal            -= repay
            if dt.principal <= 0.05 {
                dt.active = false
            } else {
            // Просрочка: рост ставок и гнева кредиторов
                dt.interest_rate = min(0.025, dt.interest_rate * 1.20)
                app.credit_trust = max(0.05, app.credit_trust - 0.03)
                app.estates[dt.lender_estate].grievance = min(1.0, app.estates[dt.lender_estate].grievance + 0.05)
            }
        }
    }

    // Обновление теневых министерств (от коррупции и недоплаты растёт саботаж)
    for m in Ministry_Kind {
        app.ministries[m].sabotage_drag = clamp(app.corruption * 0.65 + (1.0 - f32(app.credit_trust)) * 0.25, 0.0, 0.75)
    }

    switch b.phase {
    case .Idle, .Enacted, .Deadlock:
        if b.emergency_requested || b.days_until_next == 0 {
            b.emergency_requested = false
            b.phase           = .Convening
            b.phase_days_left = 7
            b.assembly_prov   = pin.capital_prov
        } else {
            b.days_until_next -= 1
        }

    case .Convening:
        if b.phase_days_left > 0 {
            b.phase_days_left -= 1
        } else {
            b.phase = .Voting
        }

    case .Voting:
    // Собираем голос присутствующих элит + вес теневых министерств (клерков)
        shadow_sum, shadow_agree := f32(0.0), f32(0.0)
        for m in Ministry_Kind {
            sh := &app.ministries[m]
            w  := sh.staff_weight * (1.0 - sh.sabotage_drag * 0.6)
            shadow_sum += w
            // При кризисе/войне ведомства чуть сговорчивее, но Фискал/Торговля давят при долгах
            stance := 0.55 + sh.institutional_bias * 0.25 - f32(fiscal_stress) * 0.15
            if cw.at_war[s] && m == .War do stance += 0.25
            if stance >= 0.45 do shadow_agree += w
        }

        elite_sum, elite_agree := f32(0.0), f32(0.0)
        for e in Estate {
            att := prs.attendance_ratio[int(e)] if (prs.has_court && prs.attendance_ratio[int(e)] > 0.01) else f32(1.0)
            ew := app.estates[e].power_share * att
            elite_sum += ew
            sat := app.estates[e].satisfaction - app.estate_war_fatigue[e] * 0.35
            if e == .Crown || sat >= 0.48 do elite_agree += ew
        }

        tot_w := max(0.01, shadow_sum + elite_sum * 1.6)
        sup_ratio := (shadow_agree + elite_agree * 1.6) / tot_w
        b.last_support_ratio = sup_ratio

        req := f32(0.32)
        if app.decision_rule == .Veto_Players || app.decision_rule == .Council_Majority do req = 0.52
        else if app.decision_rule == .Weighted_Median do req = 0.46

        if sup_ratio >= req {
            b.phase         = .Enacted
            b.tax_auth_mult = clamp(0.95 + 0.35 * sup_ratio + (0.15 if cw.at_war[s] else 0.0), 0.70, 1.35)
            b.mil_auth_mult = clamp(0.85 + 0.45 * sup_ratio + (0.20 if cw.at_war[s] else 0.0), 0.65, 1.40)

            // Если казне не хватает денег — санкционированный выпуск нового долгового транша
            if fiscal_stress > 0.65 && app.credit_trust > 0.25 {
                for &dt in app.debts {
                    if !dt.active {
                        loan := pop_total * 1.8 * pl * f64(app.credit_trust)
                        if loan > 1.0 {
                            dt = Debt_Tranche{
                                active         = true,
                                lender_estate  = .Merchants,
                                lender_state   = 0xFFFF,
                                principal      = loan,
                                interest_rate  = 0.0025 + 0.004 * (1.0 - app.credit_trust),
                                days_remaining = 180,
                            }
                            cw.treasury[s] += loan
                            cw.total_minted += loan // внешний/кредитный приток для аудита эмиссии
                            // Торг: купцы в обмен на кредит требуют снизить тарифы
                            app.policy[.Trade_Tariffs] = max(0.01, app.policy[.Trade_Tariffs] - 0.015)
                        }
                        break
                    }
                }
            }
        } else {
        // Тупик согласования! Попытка уступки или заморозка бюджета
            b.concession_pressure += 0.25
            if app.decision_rule == .Monarch_Unilateral && b.concession_pressure > 0.75 && app.estates[.Merchants].power_share + app.estates[.High_Nobility].power_share > 0.45 {
                app.decision_rule = .Veto_Players
                b.concession_pressure = 0.0
                add_event_state(cw, s, "[БЮДЖЕТ: ХАРТИЯ] %s уступил сословиям право вето ради утверждения налогов!", cw.state_meta[s].code)
            }
            b.phase         = .Deadlock
            b.tax_auth_mult = 0.72
            b.mil_auth_mult = 0.75
            app.op_legit    = max(0.10, app.op_legit - 0.04)
        }
        b.days_until_next = 90
    }
}

@(private)
step_war_prep :: proc(cw: ^Country_World, s: int) {
    app := &cw.apparatus[s]
    prs := &cw.pers_in[s]
    out := &cw.step_out[s]
    wp  := &app.war_prep

    if wp.phase == .None || wp.phase == .Aborted do return
    if !cw.state_alive[int(wp.target_state)] {
        wp.phase = .Aborted
        return
    }

    wp.days_elapsed += 1

    // Пересчёт поддержки согласованных сословий
    app_w := f32(0.0)
    cons_w := f32(0.0)
    for e in Estate {
        sh := effective_war_auth_share(app, e)
        if e in wp.consulted_mask {
            cons_w += sh
            sat := app.estates[e].satisfaction - app.estate_war_fatigue[e] * 0.45
            if e == .Crown || sat > 0.44 || (wp.is_holy_war && e == .Clergy) || e == .Military {
                wp.approved_mask += {e}
                app_w += sh
            }
        }
    }
    wp.approval_weight = app_w

    // Ежедневное падение скрытности (коррупция и чужие агенты ускоряют утечку!)
    leak_drift := 0.004 + app.corruption * 0.025 + (prs.foreign_patron_fr * 0.04 if prs.has_court else 0.0)
    if !wp.secret_mode do leak_drift *= 3.0
    wp.secrecy = max(0.02, wp.secrecy - leak_drift)

    // Если тайна просочилась внутри страны (или подготовка стала открытой / завершена), обойдённые обижаются!
    if !wp.snub_applied && (wp.leaked_internally || !wp.secret_mode || wp.days_elapsed >= wp.days_required) {
        wp.snub_applied = true
        tot_snub := f32(0.0)
        for e in Estate {
            if e in wp.consulted_mask do continue
            sh := effective_war_auth_share(app, e)
            if sh <= 0.01 do continue
            // Обида строго пропорциональна институциональной доле в процессе!
            snub := clamp(sh * (0.95 if wp.secret_mode else 0.55), 0.0, 0.70)
            app.estates[e].grievance    = min(1.0, app.estates[e].grievance + snub)
            app.estates[e].mobilization = min(1.0, app.estates[e].mobilization + snub * 0.75)
            out.war_snub_grievance[int(e)] = snub
            tot_snub += snub
        }
        if tot_snub > 0.12 {
            app.op_legit = max(0.10, app.op_legit - tot_snub * 0.18)
            add_event_state(cw, s, "[ВОЙНА: ОБХОД СОВЕТА] В %s вскрылась подготовка войны без согласия ключевых сословий (шок=%.2f)!",
            cw.state_meta[s].code, tot_snub)
        }
    }

    if wp.phase == .Secret_Prep || wp.phase == .Council_Debate {
        if wp.days_elapsed >= max(u16(4), wp.days_required / 2) {
            if app.decision_rule != .Monarch_Unilateral && cons_w > 0.1 && (app_w / cons_w) < 0.45 && app.mode != .Totalitarian {
            // Совет/Парламент заблокировал объявление войны!
                wp.phase = .Aborted
                app.estates[.Military].grievance = min(1.0, app.estates[.Military].grievance + 0.08)
                add_event_state(cw, s, "[ВОЙНА ОТКЛОНЕНА] Верхи %s заблокировали подготовку войны против %s!",
                cw.state_meta[s].code, cw.state_meta[int(wp.target_state)].code)
                return
            }
            wp.phase = .Mobilizing
        }
    } else if wp.phase == .Mobilizing {
        if wp.days_elapsed >= wp.days_required {
            wp.phase            = .Ready
            out.war_prep_ready  = true
            out.war_prep_target = wp.target_state
        }
    } else if wp.phase == .Ready {
        out.war_prep_ready  = true
        out.war_prep_target = wp.target_state
    }
}

country_step_state :: proc(cw: ^Country_World, s: int) {
    cw.step_out[s] = {}
    if !cw.state_alive[s] do return
    country_guard_state(cw, s)

    app   := &cw.apparatus[s]
    pin   := &cw.prov_in[s]
    prs   := &cw.pers_in[s]
    out   := &cw.step_out[s]
    deity := &cw.deity_in[s]

    pop_total    := max(0.5, pin.population)
    land_cap_tot := max(0.5, pin.land_cap)
    w_real       := max(0.3, pin.mean_w_real)
    app.last_w_real = w_real
    out.gdp_day     = pin.gdp_nominal

    for k in 0 ..< 4 {
        if app.event_cooldowns[k] > 0 do app.event_cooldowns[k] = max(0.0, app.event_cooldowns[k] - 1.0)
    }
    if app.regime_cooldown > 0  do app.regime_cooldown  = max(0.0, app.regime_cooldown - 1.0)
    if app.default_cooldown > 0 do app.default_cooldown = max(0.0, app.default_cooldown - 1.0)

    // 1. Синхронизация сословий и политических событий из persona
    if prs.has_court {
        app.winning_coalition_W = clamp(prs.winning_coalition, 0.08, 0.95)
        for e in Estate {
            ei := int(e)
            app.estates[e].power_share  = clamp(prs.estate_power[ei], 0.01, 0.90)
            app.estates[e].grievance    = clamp(max(prs.estate_grievance[ei], app.estates[e].grievance * 0.985), 0.0, 1.0)
            app.estates[e].satisfaction = clamp(1.0 - app.estates[e].grievance, 0.02, 0.98)
            app.estates[e].mobilization = clamp(app.estates[e].grievance * (0.4 + 0.6 * f32(min(1.5, app.psi))), 0.0, 1.0)
        }

        if prs.mode_changed {
            app.mode = prs.suggested_mode
            app.regime_cooldown = 1200.0
            add_event_state(cw, s, "[РЕЖИМ ИНСТИТУТОВ] %s перешёл в %v!", cw.state_meta[s].code, app.mode)
        }
        if prs.rule_changed {
            app.decision_rule = prs.suggested_rule
            add_event_state(cw, s, "[КОНСТИТУЦИЯ] В %s принята форма согласования %v", cw.state_meta[s].code, app.decision_rule)
        }
        if prs.last_event == .Coup_Success && prs.suggested_gov != app.gov_type {
            app.op_legit = max(0.20, app.op_legit * (1.0 - 0.55 * prs.regime_backlash))
            if prs.regime_backlash < 0.45 {
                old_gov := app.gov_type
                app.gov_type            = prs.suggested_gov
                app.decision_rule       = regime_default_rule(prs.suggested_gov)
                app.inheritance_law     = regime_default_inheritance(prs.suggested_gov)
                app.winning_coalition_W = REGIME_WINNING_W[int(prs.suggested_gov)]
                out.regime_changed      = true
                add_event_state(cw, s, "[РЕЖИМ: ПЕРЕВОРОТ] %s: %v -> %v (backlash=%.2f)",
                cw.state_meta[s].code, old_gov, app.gov_type, prs.regime_backlash)
            }
        }
    } else {
        for e in Estate {
            app.estates[e].power_share = clamp(f32(pin.estate_shares[int(e)]), 0.01, 0.90)
        }
    }

    W_cur       := f64(app.winning_coalition_W)
    mag_m       := regime_magic_mult(app.gov_type)
    at_war_f    := 1.0 if cw.at_war[s] else 0.0
    mon         := f64(app.monetization)
    pl          := max(0.15, cw.price_level)
    trade_ratio := clamp(cw.trade_vol_state[s] / max(1.0, pop_total * 0.08), 0.0, 1.5)

    // 2. Дифференцированная усталость от войны по слоям населения
    if cw.at_war[s] {
        w_int := f32(clamp(cw.war_intensity[s], 0.1, 2.5))
        cas_norm := f32(0.0)
        for e in Estate do cas_norm += f32(pin.war_casualties[int(e)])
        cas_norm = clamp(cas_norm / f32(max(1.0, pop_total * 0.01)), 0.0, 1.0)

        // Крестьяне: потери, цены и реквизиции
        app.estate_war_fatigue[.Peasantry] = min(1.0, app.estate_war_fatigue[.Peasantry] + 0.0018 * w_int + 0.012 * cas_norm + f32(max(0.0, 0.95 - w_real)) * 0.003)
        // Торговцы: срыв торговли и долги (короткая война может давать военный профит)
        trade_hurt := max(f32(0.0), 0.80 - f32(trade_ratio))
        app.estate_war_fatigue[.Merchants] = clamp(app.estate_war_fatigue[.Merchants] + 0.0022 * trade_hurt * w_int - (0.0005 if trade_ratio > 0.85 else 0.0), 0.0, 1.0)
        // Знать: потери знати и напряжённость
        nob_cas := f32(pin.war_casualties[int(Estate.High_Nobility)]) / f32(max(1.0, app.elites_pop * 0.05))
        app.estate_war_fatigue[.High_Nobility] = min(1.0, app.estate_war_fatigue[.High_Nobility] + 0.0010 * w_int + 0.015 * clamp(nob_cas, 0.0, 0.5))
        // Армия: почти не устаёт пока платят, взрывается от невыплат!
        unpaid_mil := f32(max(0.0, 1.0 - cw.last_mil_pay_ratio[s]))
        app.estate_war_fatigue[.Military] = min(1.0, app.estate_war_fatigue[.Military] + 0.0004 * w_int + 0.012 * unpaid_mil)
        // Духовенство: священная война почти не даёт усталости (кроме гнева Бога)
        holy_damp := f32(0.25) if cw.is_holy_war[s] else f32(1.15)
        app.estate_war_fatigue[.Clergy] = min(1.0, app.estate_war_fatigue[.Clergy] + 0.0008 * w_int * holy_damp - deity.holy_war_zeal * 0.0006)
        // Маги: выгорание маны
        mana_stress := f32(max(0.0, 0.45 - pin.mana_avg))
        app.estate_war_fatigue[.Mages] = min(1.0, app.estate_war_fatigue[.Mages] + 0.0009 * w_int + 0.003 * mana_stress)
    } else {
        for e in Estate {
            app.estate_war_fatigue[e] = max(0.0, app.estate_war_fatigue[e] - 0.0025)
        }
    }

    // 3. Профили строев, технологическая эра и перепроизводство элит
    tech_reg_rate, tax_reg_eff, unr_damp, elite_rent_bias, bur_reg_bonus := 1.0, 1.0, 1.0, 1.0, 0.0
    switch app.gov_type {
    case .Absolute_Monarchy: tech_reg_rate = 1.15; tax_reg_eff = 1.15; unr_damp = 0.95; elite_rent_bias = 1.05; bur_reg_bonus = +0.12
    case .Feudal_Monarchy:   tech_reg_rate = 0.80; tax_reg_eff = 0.85; unr_damp = 1.05; elite_rent_bias = 1.12; bur_reg_bonus = -0.05
    case .Noble_Oligarchy:   tech_reg_rate = 0.90; tax_reg_eff = 0.80; unr_damp = 0.90; elite_rent_bias = 1.28; bur_reg_bonus = -0.08
    case .Merchant_Republic: tech_reg_rate = 1.45; tax_reg_eff = 1.05; unr_damp = 1.08; elite_rent_bias = 0.88; bur_reg_bonus = +0.06
    case .Theocracy:         tech_reg_rate = 0.68; tax_reg_eff = 0.95; unr_damp = 1.32; elite_rent_bias = 0.92; bur_reg_bonus = +0.02
    case .Magocracy:         tech_reg_rate = 1.10; tax_reg_eff = 0.95; unr_damp = 0.88; elite_rent_bias = 1.18; bur_reg_bonus = +0.04
    case .Military_Junta:    tech_reg_rate = 0.72; tax_reg_eff = 0.90; unr_damp = 1.12; elite_rent_bias = 0.98; bur_reg_bonus = -0.04
    }
    if app.mode == .Totalitarian do tech_reg_rate *= 0.75

    // Опосредованный эффект Бога на климат и погоду
    cw.weather_temp[s] = cw.base_temp_c[s] + cw.weather_anom[s]
    cw.weather_rain[s] = clamp(1.0 + f64(deity.weather_nudge) * 0.15, 0.4, 1.8)

    tech_drift := 0.0000045 * tech_reg_rate * (0.45 + 0.55 * mon) * (0.55 + 0.45 * trade_ratio) *
    (0.5 + 0.5 * f64(app.op_legit)) * max(0.1, 1.0 - 0.8 * pin.mean_unrest - 0.15 * at_war_f) -
    0.0000020 * max(0.0, pin.mean_unrest - 0.38)
    app.tech_era = clamp(app.tech_era + f32(tech_drift), 0.72, 1.85)

    arc_mult_prs := f64(prs.arcane_power) if (prs.has_court && prs.arcane_power > 0.01) else 1.0
    arc_pow := (pin.mana_avg + f64(deity.mana_tide_bias) * 0.25) * (0.25 + 0.85 * f64(app.arcane_inst)) * (1.0 + 0.35 * cw.archmages[s]) * mag_m * arc_mult_prs
    urban_cap := (0.35 * land_cap_tot + 0.65 * pop_total * 0.55) * (0.75 + 0.25 * trade_ratio)
    E_cap := max(0.5, urban_cap * (0.024 + 0.006 * f64(app.bureaucracy_eff) + 0.004 * W_cur) *
    (0.55 + 0.45 * f64(app.op_legit)) * math.pow(f64(app.tech_era), 0.65) * (1.0 + 0.12 * math.tanh(arc_pow)))

    elite_upward := (0.000028 * elite_rent_bias + 0.000080 * clamp(1.04 - w_real, 0.0, 0.40)) * max(0.10, 1.0 - 1.5 * pin.mean_unrest)
    elite_cull   := 0.000022 + 0.00075 * math.pow(max(0.0, pin.mean_unrest - 0.25), 1.15) + 0.000045 * cw.war_intensity[s]
    app.elites_pop = clamp(app.elites_pop * math.exp(elite_upward - elite_cull), pop_total * 0.010, max(1.0, pop_total * 0.18))
    app.elite_overprod = app.elites_pop / E_cap

    // Административная перегрузка территории (для center_proj на окраинах)
    admin_cap := max(1.0, 12.0 * f32(app.tech_era) * (0.5 + app.bureaucracy_eff) * (1.0 + 0.3 * app.arcane_inst))
    app.admin_strain = clamp(f32(pin.alive_provs) / admin_cap, 0.05, 2.0)

    // 4. Фискальный клиринг, таможня, бюджетная сессия, порча монеты и военный бюджет
    klepto_skim_drag := 1.0 - 0.35 * f64(prs.klepto_ratio if prs.has_court else 0.0)
    remit_rate := clamp((0.15 + 0.45 * f64(app.bureaucracy_eff) * f64(app.op_legit)) * f64(app.budget.tax_auth_mult) * klepto_skim_drag, 0.05, 0.72)
    remit_amt  := max(0.0, pin.local_treasury * remit_rate)
    // Таможенные сборы (зависимость от Trade_Tariffs и объёма торговли, реально собираются с торгового оборота при сохранении баланса)
    tariff_drag := f64(app.policy[.Trade_Tariffs]) * clamp(cw.trade_vol_state[s] * 0.015, 0.0, 0.25 * pin.local_treasury)
    remit_tot   := min(pin.local_treasury, remit_amt + tariff_drag)
    out.tax_remitted_to_cent = remit_tot
    cw.treasury[s] += remit_tot

    if prs.treasury_delta < 0.0 {
        bribe := min(max(0.0, cw.treasury[s]), -prs.treasury_delta)
        cw.treasury[s]          -= bribe
        out.money_to_provs_circ += bribe
    }

    // Расходы на гражданский аппарат + армию (по Military_Budget и army_upkeep_req) + хлебные субсидии
    enf_cost := pop_total * f64(app.policy[.Enforcement]) * 0.02 * pl * 0.02
    arc_cost := pop_total * f64(app.policy[.Mage_Autonomy]) * (0.025 + 0.040 * cw.archmages[s]) * (1.2 if app.gov_type == .Magocracy else 0.8) * pl * 0.02
    elt_cost := app.elites_pop * 1.1 * pl * 0.02
    req_civ  := pop_total * 0.040 * pl * 0.02 + enf_cost + arc_cost + elt_cost
    app.apparatus_upkeep = f32(req_civ)

    req_mil := pin.army_upkeep_req
    if req_mil <= 0.0 {
        req_mil = (pin.garrison * (0.35 + 0.45 * mon) * 0.04 + pop_total * f64(app.policy[.Military_Budget]) * 0.03 * pl * 0.02) * f64(app.budget.mil_auth_mult)
    }

    req_relief := 0.0
    if w_real < 0.90 && cw.treasury[s] > req_civ * 2.0 {
        req_relief = min(cw.treasury[s] * 0.08, pop_total * (0.92 - w_real) * 0.05 * pl)
    }

    req_tot := req_civ + req_mil + req_relief
    avail   := max(0.0, cw.treasury[s] * 0.65)
    paid_tot := min(avail, req_tot)
    cw.treasury[s]          -= paid_tot
    out.money_to_provs_circ += paid_tot

    // Пропорциональная аллокация выплат (при войне армия в приоритете)
    mil_share := (req_mil * (1.25 if cw.at_war[s] else 1.0)) / max(1e-6, req_civ + req_mil * (1.25 if cw.at_war[s] else 1.0) + req_relief)
    paid_mil  := min(req_mil, paid_tot * mil_share)
    paid_civ  := min(req_civ, (paid_tot - paid_mil) * (req_civ / max(1e-6, req_civ + req_relief)))
    paid_rel  := max(0.0, paid_tot - paid_mil - paid_civ)

    out.mil_budget_paid      = paid_mil
    out.relief_spent         = paid_rel
    cw.last_mil_pay_ratio[s] = clamp(sdiv(paid_mil, max(1e-6, req_mil), 1.0), 0.0, 1.0)

    // Сброс избытка казны обратно в экономику
    if cw.treasury[s] > pop_total * 12.0 * pl {
        surplus := (cw.treasury[s] - pop_total * 12.0 * pl) * 0.05
        cw.treasury[s]          -= surplus
        out.money_to_provs_circ += surplus
    }

    credit_cap    := pop_total * 24.0 * pl * f64(app.credit_trust)
    pay_ratio_civ := clamp(sdiv(paid_civ, max(1e-6, req_civ), 1.0), 0.0, 1.0)
    if paid_civ >= req_civ * 0.99 {
        app.salary_deficit = max(0.0, app.salary_deficit - f32(paid_civ * 0.14 + 0.5))
        if app.salary_deficit < f32(credit_cap * 0.20) {
            app.credit_trust = min(1.0, app.credit_trust + 0.00035)
        }
    } else {
        unpaid := req_civ - paid_civ
        if f64(app.salary_deficit) < credit_cap {
            app.salary_deficit = min(f32(credit_cap), app.salary_deficit + f32(unpaid))
        } else {
            app.bureaucracy_eff = max(0.18, app.bureaucracy_eff - f32(0.012 * (1.0 - pay_ratio_civ)))
        }
    }

    debt_ref      := max(1.0, pop_total * 18.0 * pl)
    debt_ratio    := f64(app.salary_deficit) / debt_ref
    fiscal_stress := clamp(debt_ratio * 2.2 + (1.0 - pay_ratio_civ) * 1.2 + (1.0 - f64(app.credit_trust)) * 0.5, 0.0, 2.5)

    // Живая порча монеты (Debasement) при остром дефиците и падении казны
    if fiscal_stress > 1.35 && cw.treasury[s] < req_tot * 2.0 && cw.coin_purity[s] > 0.25 {
        if rand.float64(cw.state_rng[s]) < 0.04 {
            debase := min(0.08, cw.coin_purity[s] - 0.20)
            cw.coin_purity[s] -= debase
            seigniorage := pop_total * debase * 3.5 * pl
            cw.treasury[s]  += seigniorage
            cw.total_minted += seigniorage
            app.credit_trust = max(0.10, app.credit_trust - f32(debase * 0.65))
            app.estates[.Merchants].grievance = min(1.0, app.estates[.Merchants].grievance + f32(debase * 0.8))
            add_event_state(cw, s, "[ПОРЧА МОНЕТЫ] Казна %s снизила пробу монеты до %.0f%% ради сеньоража (+%.1f)!",
            cw.state_meta[s].code, cw.coin_purity[s] * 100.0, seigniorage)
        }
    }

    // Шаг Бюджетного собрания и Согласования войны
    step_budget_session(cw, s, pop_total, pl, fiscal_stress)
    step_war_prep(cw, s)

    tax_yield    := max(0.04, (w_real - 0.74) * 2.2) * tax_reg_eff * f64(app.bureaucracy_eff) * (1.0 - 0.45 * pin.mean_unrest)
    state_burden := 0.28 + 0.45 * app.elite_overprod + 0.40 * pin.mean_unrest + 0.25 * fiscal_stress
    app.fiscal_health = clamp(app.fiscal_health + f32(0.0025 * (tax_yield / state_burden - f64(app.fiscal_health))), 0.10, 1.50)

    eff_limit := 0.55 + 0.70 * f64(app.credit_trust)
    if app.default_cooldown <= 0.0 && debt_ratio > eff_limit {
        p_def := clamp((debt_ratio - eff_limit) * 0.03, 0.0, 0.08)
        if rand.float64(cw.state_rng[s]) < p_def {
            old_trust := app.credit_trust
            app.salary_deficit  *= 0.25
            app.credit_trust     = max(0.08, app.credit_trust * 0.30)
            app.default_cooldown = 1080.0
            app.op_legit         = max(0.15, app.op_legit - 0.22)
            add_event_state(cw, s, "[ДЕФОЛТ] Казна %s объявила дефолт (долг=%.1fx, доверие %.0f%% -> %.0f%%)!",
            cw.state_meta[s].code, debt_ratio, old_trust * 100.0, app.credit_trust * 100.0)
        }
    }

    // 5. Бюрократия, коррупция, гниение (rot_index / Institutional_Mode), шпионаж и PSI
    ruler_comp := f64(prs.ruler_competence) if prs.has_court else 1.0
    corr_tgt := clamp(0.04 + 0.35 * pin.mean_crime + 0.22 * fiscal_stress + 0.20 * (1.0 - W_cur) * (1.0 - f64(app.bureaucracy_eff)), 0.02, 0.80)
    app.corruption += f32(0.015 * (corr_tgt - f64(app.corruption)))

    rot_tgt := clamp(app.corruption * 0.48 + (prs.klepto_ratio * 0.35 if prs.has_court else 0.0) +
    (1.0 - app.credit_trust) * 0.22 + (1.0 - app.op_legit) * 0.20 - max(f32(0.0), f32(ruler_comp) - 1.0) * 0.25, 0.0, 1.0)
    cw.rot_index[s] += 0.01 * (rot_tgt - cw.rot_index[s])

    if app.mode == .Normal && cw.rot_index[s] > 0.48 && app.regime_cooldown <= 0.0 {
        app.mode = .Kleptocracy
        app.regime_cooldown = 900.0
        add_event_state(cw, s, "[ГНИЕНИЕ] Аппарат %s скатился в клептократию (rot=%.2f)", cw.state_meta[s].code, cw.rot_index[s])
    } else if app.mode == .Kleptocracy && cw.rot_index[s] < 0.26 && ruler_comp > 1.05 {
        app.mode = .Normal
        add_event_state(cw, s, "[ОЗДОРОВЛЕНИЕ] Реформы в %s вывели державу из клептократии!", cw.state_meta[s].code)
    }

    bur_tgt := clamp((0.40 + 0.30 * mon + 0.14 * W_cur + bur_reg_bonus - 0.25 * fiscal_stress - 0.25 * f64(app.corruption)) * (0.65 + 0.35 * ruler_comp), 0.20, 0.95)
    app.bureaucracy_eff += f32(0.01 * (bur_tgt - f64(app.bureaucracy_eff)))

    // Шпионаж и контрразведка
    court_int := prs.court_intrigue if prs.has_court else 0.35
    app.espionage.spy_offense   = clamp(0.15 + 0.45 * court_int + 0.25 * app.bureaucracy_eff + 0.15 * app.policy[.Enforcement], 0.05, 1.0)
    app.espionage.counter_intel = clamp(0.15 + 0.40 * court_int + 0.25 * app.policy[.Enforcement] - 0.20 * app.corruption, 0.05, 1.0)
    app.espionage.infiltration  = clamp(app.corruption * 0.40 + (prs.foreign_patron_fr * 0.60 if prs.has_court else 0.0), 0.0, 1.0)

    divine_legit := clamp(deity.divine_favor * 0.12 - deity.heresy_pressure * 0.15, -0.20, 0.15)
    op_tgt := clamp(pin.mean_trust * (1.0 - 0.45 * pin.mean_unrest) * (1.0 - 0.25 * pin.mean_crime) *
    (1.0 - 0.25 * max(0.0, app.elite_overprod - 1.0)) + f64(divine_legit), 0.05, 1.0)
    app.op_legit += f32(0.02 * (op_tgt - f64(app.op_legit)))

    inst_stress := fiscal_stress * 1.1 + pin.mean_unrest * 1.4
    app.inst_legit = .None if inst_stress > 2.2 else (.Contested if inst_stress > 0.9 else .Full)
    exec_friction := f32(1.0) if app.inst_legit == .Full else (f32(0.65) if app.inst_legit == .Contested else f32(0.25))

    mmp     := clamp((1.0 / max(0.4, w_real)) - 0.72, 0.03, 1.50) + 0.25 * pin.mean_unrest
    emp     := clamp(app.elite_overprod - 0.65, 0.03, 2.20)
    sfd     := clamp(1.15 - f64(app.fiscal_health) + 0.35 * fiscal_stress + 0.40 * (1.0 - cw.last_mil_pay_ratio[s]), 0.05, 1.50)
    psi_raw := (mmp * emp * sfd * 3.4) / unr_damp
    app.psi  = clamp((psi_raw / (1.0 + psi_raw)) * 0.75 + pin.rebel_pressure * 0.25, 0.0, 0.99)

    size_inertia := math.pow(max(0.4, pop_total / 140.0), 0.48)
    arch_eff     := cw.archmages[s] / math.pow(max(0.4, pop_total / 140.0), 0.45)
    inst_arc_tgt := clamp(0.03 + 0.35 * arch_eff * (0.3 + 0.7 * f64(app.policy[.Mage_Autonomy])) * mag_m +
    0.22 * pin.mana_avg * f64(app.policy[.Mage_Autonomy]) * mag_m, 0.02, 1.35)
    app.arcane_inst += f32((0.00060 / size_inertia) * (inst_arc_tgt - f64(app.arcane_inst)))

    // 6. Политика
    for ax in Policy_Axis {
        axi := int(ax)
        tgt := prs.policy_target[axi] if prs.has_court else f32(pin.policy_wish[axi])
        if ax == .Tax_Extraction {
            tgt = clamp(tgt + f32(0.04 * fiscal_stress - 0.03 * W_cur), 0.04, 0.25)
        } else if ax == .Mage_Autonomy && arch_eff > 0.1 {
            tgt = clamp(tgt + f32(0.08 * arch_eff), 0.04, 0.90)
        }
        app.policy[ax] += 0.004 * exec_friction * (tgt - app.policy[ax])
    }

    cens_f := clamp(0.10 + 0.45 * f64(app.policy[.Enforcement]) +
    (0.20 if app.gov_type == .Theocracy || app.gov_type == .Absolute_Monarchy else 0.0) +
    (0.28 if app.mode == .Totalitarian else 0.0), 0.05, 0.95)
    out.censorship_lvl   = u16(cens_f * 256.0)
    out.mode             = app.mode
    out.rot_index        = cw.rot_index[s]
    out.center_proj_base = clamp(app.bureaucracy_eff * (1.15 - app.admin_strain * 0.35) + app.arcane_inst * 0.20, 0.10, 1.0)
    out.appeal_score     = clamp(f32(w_real - 0.6) * 0.8 + app.op_legit * 0.5 - cw.rot_index[s] * 0.7 - (0.35 if app.mode == .Totalitarian else 0.0), -0.5, 1.5)

    // 6б. Починенные вехи событий
    if cw.cur_day > 360 {
        if app.event_cooldowns[0] <= 0.0 && w_real < 0.87 {
            app.event_cooldowns[0] = 1440.0
            add_event_state(cw, s, "[ГОЛОД] В %s острый продовольственный кризис (уровень жизни=%.2f)!", cw.state_meta[s].code, w_real)
        }
        if app.event_cooldowns[1] <= 0.0 && app.elite_overprod > 1.32 && app.psi > 0.35 {
            app.event_cooldowns[1] = 2160.0
            add_event_state(cw, s, "[КРИЗИС ЭЛИТ] В %s перепроизводство знати и фракционная вражда (e_over=%.2f, PSI=%.2f)",
            cw.state_meta[s].code, app.elite_overprod, app.psi)
        }
        if app.event_cooldowns[2] <= 0.0 && app.gov_type != .Magocracy && (app.estates[.Mages].power_share > 0.14 || app.arcane_inst > 0.30) && cw.archmages[s] >= 1.0 {
            app.event_cooldowns[2] = 3600.0
            add_event_state(cw, s, "[МАГИЯ] Орден магов в %s набрал политический вес (%.1f%%, автономия=%.0f%%)",
            cw.state_meta[s].code, app.estates[.Mages].power_share * 100.0, app.policy[.Mage_Autonomy] * 100.0)
        }
        if app.event_cooldowns[3] <= 0.0 && w_real > 1.06 && app.op_legit > 0.84 && !cw.at_war[s] && pin.mean_unrest < 0.12 && app.psi < 0.12 {
            app.event_cooldowns[3] = 5400.0
            add_event_state(cw, s, "[РАСЦВЕТ] В %s наступил золотой период (w=%.2f, легитимность=%.0f%%)",
            cw.state_meta[s].code, w_real, app.op_legit * 100.0)
        }
    }

    // 7. Эволюционная смена строя
    if !out.regime_changed && app.regime_cooldown <= 0.0 {
        r_cur := int(app.gov_type)
        scores: [geo.GOV_TYPE_COUNT]f64
        for r in 0 ..< geo.GOV_TYPE_COUNT {
            sc := 0.0
            for e in Estate {
                sc += math.pow(f64(app.estates[e].power_share), 1.30) * f64(NORM_REGIME_AFFINITY[r][int(e)])
            }
            scores[r] = sc
        }
        scores[int(geo.Government_Type.Magocracy)]         += 0.10 * max(0.0, arch_eff - 1.0) + 0.10 * f64(app.arcane_inst) - (0.45 if cw.archmages[s] < 0.5 else 0.0)
        scores[int(geo.Government_Type.Merchant_Republic)] += 0.10 * mon + 0.10 * cw.trade_focus[s]
        scores[int(geo.Government_Type.Military_Junta)]    += 0.10 * at_war_f + 0.14 * pin.mean_crime - 0.08 * (1.0 - at_war_f) * (1.0 - pin.mean_crime)
        scores[int(geo.Government_Type.Theocracy)]         += 0.14 * pin.mean_unrest + 0.14 * max(0.0, 1.0 - w_real)
        scores[int(geo.Government_Type.Absolute_Monarchy)] += 0.16 * f64(app.bureaucracy_eff)
        scores[int(geo.Government_Type.Feudal_Monarchy)]   += 0.05 * (1.0 - mon) + 0.04 * (1.0 - f64(app.bureaucracy_eff))
        scores[int(geo.Government_Type.Noble_Oligarchy)]   += 0.10 * (1.0 - f64(app.bureaucracy_eff)) * (1.0 - at_war_f)

        best_r := r_cur
        for r in 0 ..< geo.GOV_TYPE_COUNT {
            if scores[r] > scores[best_r] do best_r = r
        }
        if best_r != r_cur {
            margin   := (scores[best_r] - scores[r_cur]) / (scores[r_cur] + 0.1)
            pressure := app.psi + 0.35 * max(0.0, margin - 0.55)
            if pressure > 0.25 && margin > 0.14 {
                p_trans := max(0.0, (sigmoid(9.0 * (pressure - 0.44)) - sigmoid(-1.7)) * (0.008 / size_inertia))
                if rand.float64(cw.state_rng[s]) < p_trans {
                    old_gov := app.gov_type
                    new_gov := geo.Government_Type(best_r)
                    app.gov_type            = new_gov
                    app.decision_rule       = regime_default_rule(new_gov)
                    app.inheritance_law     = regime_default_inheritance(new_gov)
                    app.winning_coalition_W = REGIME_WINNING_W[best_r]
                    app.regime_cooldown     = f32(2000.0 * size_inertia)
                    app.elites_pop          = max(pop_total * 0.015, app.elites_pop * 0.84)
                    app.salary_deficit     *= 0.35
                    out.regime_changed      = true
                    add_event_state(cw, s, "[РЕЖИМ] %s: %v -> %v (PSI=%.2f)", cw.state_meta[s].code, old_gov, new_gov, app.psi)
                }
            }
        }
    }

    // 8. Итоговые индексы кризиса и военной мощи (с учётом military_command и святынь)
    mil_cmd := f64(prs.military_command) if (prs.has_court && prs.military_command > 0.01) else 1.0
    mil_regime_mult := 1.25 if app.gov_type == .Military_Junta else (1.15 if app.gov_type == .Theocracy else (0.88 if app.gov_type == .Merchant_Republic else 1.0))
    arc_mil := cw.archmages[s] * (8.0 + 12.0 * f64(app.arcane_inst)) * mag_m * arc_mult_prs

    cw.crisis_score[s] = 0.45 * (1.0 - f64(app.op_legit)) + 0.35 * pin.mean_unrest + 0.20 * pin.mean_crime
    cw.power_score[s]  = (pin.garrison * mil_regime_mult * mil_cmd + arc_mil) * (0.4 + 0.6 * f64(app.op_legit)) * f64(app.tech_era) * (1.0 + f64(deity.holy_war_zeal) * 0.15)
    country_guard_state(cw, s)
}