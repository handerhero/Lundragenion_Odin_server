package religion

import "core:math"
import "core:math/rand"
import geo "../geo"

// Эволюция силы одного Бога по накопленной пастве, храмам и жертвам
religion_step_deity :: proc(rw: ^Religion_World, d_idx: int) {
    d := &rw.deities[d_idx]
    if !d.alive do return

    d.believer_pop  = rw.tmp_deity_pop[d_idx]
    d.ritual_inflow = rw.tmp_deity_rit[d_idx]

    // Логарифмический потолок от населения + ритуальный приток (чтобы миллионы верующих и жертвы реально питали силу)
    faith_base := f32(math.ln(1.0 + max(0.0, d.believer_pop) * 0.05)) * 0.65
    rit_boost  := f32(math.ln(1.0 + max(0.0, d.ritual_inflow) * 0.25)) * 0.45
    tgt_power  := clamp(0.4 + faith_base + rit_boost, 0.2, 12.0)

    d.divine_power += 0.015 * (tgt_power - d.divine_power)
}

// Расчёт благоволения Бога к государству и всех опосредованных модификаторов (потокобезопасно для s)
religion_step_state :: proc(rw: ^Religion_World, s: int) {
    inp := &rw.state_in[s]
    out := &rw.state_out[s]
    out^ = {}
    if !inp.alive || int(inp.state_religion) >= rw.rel_count do return

    rel := &rw.religions[inp.state_religion]
    if !rel.alive do return
    d_idx := int(rel.patron_deity)
    if d_idx < 0 || d_idx >= rw.deity_count do return
    d := &rw.deities[d_idx]

    out.patron_deity_id = rel.patron_deity

    // 1. Что радует или гневит покровителя?
    favor_tgt := f32(0.15)
    favor_tgt += clamp(f32(inp.temple_funding) * 0.02, 0.0, 0.25)
    favor_tgt += inp.clergy_power * 0.35
    if inp.is_theocracy do favor_tgt += 0.20
    if inp.is_holy_war  do favor_tgt += 0.25

    // Конфликт с доктриной магии
    if rel.magic_stance == .Anathema && inp.mage_autonomy > 0.35 {
        favor_tgt -= (inp.mage_autonomy - 0.30) * 0.85
    } else if rel.magic_stance == .Sanctified && inp.mage_autonomy < 0.25 {
        favor_tgt -= (0.30 - inp.mage_autonomy) * 0.60
    }

    // Доменная мораль и темперамент
    if .Law_Order in d.domains || d.temperament == .Wrathful {
        favor_tgt -= clamp(inp.ruler_infamy * 0.015, 0.0, 0.55)
        favor_tgt -= inp.rot_index * 0.35
    }
    if d.temperament == .Jealous {
        favor_tgt -= inp.tolerance_lvl * 0.35
    }
    if inp.is_totalitarian && !inp.is_theocracy {
        favor_tgt -= 0.25 // тоталитарное обожествление вождя раздражает жрецов и богов
    }
    favor_tgt = clamp(favor_tgt - inp.clergy_grievance * 0.40, -1.0, 1.0)

    prev_fav := rw.state_favor[s][d_idx]
    cur_fav  := clamp(prev_fav + 0.015 * (favor_tgt - prev_fav), -1.0, 1.0)
    rw.state_favor[s][d_idx] = cur_fav
    out.divine_favor = cur_fav

    // Сила опосредованного влияния зависит от divine_power Бога
    pow_scale := clamp(d.divine_power * 0.22, 0.15, 1.50)

    // 2. Опосредованные каналы доменов (никакой прямой телепортации армий!)
    if .Harvest_Nature in d.domains || .Sun_Light in d.domains {
        out.weather_nudge += cur_fav * 0.32 * pow_scale
    }
    if d.temperament == .Wrathful && cur_fav < -0.25 {
        out.weather_nudge += cur_fav * 0.25 * pow_scale // гневное небо, неурожаи/бури
    }
    out.weather_nudge = clamp(out.weather_nudge, -0.50, 0.50)

    if .War in d.domains || .Sun_Light in d.domains {
        if inp.at_war {
            zeal_b := max(f32(0.0), cur_fav) * (0.40 + 0.45 * rel.zeal) * pow_scale
            if inp.is_holy_war do zeal_b *= 1.4
            out.holy_war_zeal = clamp(zeal_b, 0.0, 1.0)
        }
    }

    if .Arcane_Mystery in d.domains || .Death_Plague in d.domains {
        out.mana_tide_bias = clamp(cur_fav * 0.30 * pow_scale, -0.45, 0.45)
    }

    if .Trade_Wealth in d.domains || .Law_Order in d.domains {
        if cur_fav > 0.0 do out.trade_blessing = clamp(cur_fav * 0.20 * pow_scale, 0.0, 0.30)
    }

    // 3. Охота на ведьм, ереси и рождение пророков в persona
    if rel.magic_stance == .Anathema && inp.mage_autonomy > 0.25 {
        out.witch_hunt_drive = clamp((inp.mage_autonomy - 0.20) * rel.zeal * (0.5 + inp.clergy_power), 0.0, 1.0)
    }

    wrath := max(f32(0.0), -cur_fav)
    out.heresy_pressure = clamp(wrath * 0.55 + inp.rot_index * rel.orthodoxy * 0.45 - inp.tolerance_lvl * 0.15, 0.0, 1.0)
    if out.heresy_pressure > 0.25 {
        out.prophet_spawn_prob = clamp((out.heresy_pressure - 0.20) * 0.18 * (0.5 + rel.zeal), 0.0, 0.20)
    }

    // Редкие события смены настроения Бога
    if prev_fav >= -0.35 && cur_fav < -0.35 {
        append(&rw.state_events[s], Religion_Event{
            day = rw.cur_day, state_id = u16(s), deity_id = u16(d_idx),
            rel_id = inp.state_religion, kind = .Deity_Wrath,
        })
    } else if prev_fav < 0.65 && cur_fav >= 0.65 {
        append(&rw.state_events[s], Religion_Event{
            day = rw.cur_day, state_id = u16(s), deity_id = u16(d_idx),
            rel_id = inp.state_religion, kind = .Deity_Blessing,
        })
    }
}

// Шаг религии в конкретной провинции: миссионерство и искра раскола
religion_step_province :: proc(rw: ^Religion_World, p_idx: int) {
    pi := &rw.prov_in[p_idx]
    po := &rw.prov_out[p_idx]
    po^ = {}

    st := int(pi.owner_state)
    if st < 0 || st >= geo.MAX_STATES || !rw.state_in[st].alive do return
    if int(pi.main_rel) >= rw.rel_count do return

    rel := &rw.religions[pi.main_rel]
    if !rel.alive do return
    st_out := &rw.state_out[st]
    st_in  := &rw.state_in[st]

    // 1. Миссионерское обращение меньшинств (или конфликт при несовпадении с гос. религией)
    if pi.minority_share > 0.005 {
        if pi.main_rel == st_in.state_religion {
            conv_rate := 0.0008 * rel.zeal * (1.2 - st_in.tolerance_lvl * 0.8) * (1.0 - rel.syncretism * 0.5)
            po.conversion_delta = -min(pi.minority_share, conv_rate)
        } else if pi.minority_rel == st_in.state_religion {
        // Гос. религия растёт за счёт местной
            st_rel := &rw.religions[st_in.state_religion]
            po.conversion_delta = +0.0010 * st_rel.zeal * (1.1 - st_in.tolerance_lvl * 0.6)
        }
    }

    // 2. Опосредованное влияние домена Death_Plague / гнева на локальный климат и бунты
    d := &rw.deities[rel.patron_deity]
    if (.Death_Plague in d.domains || d.temperament == .Wrathful) && st_out.divine_favor < -0.25 {
        po.plague_nudge = (-st_out.divine_favor - 0.25) * 0.004
    }
    if pi.main_rel != st_in.state_religion {
        po.unrest_nudge = 0.004 * (1.0 - st_in.tolerance_lvl) * rel.zeal
    }

    // 3. Проверка искры ереси / раскола (при гниении, бедствиях, гневе Бога и высокой догматичности)
    schism_drive := st_out.heresy_pressure * 0.5 + pi.unrest * 0.3 + pi.devastation * 0.2
    if schism_drive > 0.45 && rel.orthodoxy > 0.45 && pi.population > 3.0 {
        p_spark := (schism_drive - 0.42) * 0.0004
        if rand.float64(rw.state_rng[st]) < f64(p_spark) {
            po.heresy_sparked = true
        }
    }
}