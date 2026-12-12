package chronicle

import "core:fmt"
import "core:os"
import "core:strings"
import geo "../geo"

@(private)
brief_safe :: proc(briefs: []State_Brief, sid: i16) -> State_Brief {
    if sid >= 0 && int(sid) < len(briefs) && len(briefs[sid].code) > 0 {
        return briefs[sid]
    }
    return State_Brief{code = "?", name = "Неизвестно"}
}

war_reason_label :: proc(r: War_Reason) -> string {
    switch r {
    case .Border_Dispute: return "ПОГРАНИЧНЫЙ СПОР"
    case .Overpopulation: return "ПЕРЕНАСЕЛЕНИЕ"
    case .Loot:           return "ДОБЫЧА"
    case .Trade_Tariffs:  return "ТОРГОВЛЯ"
    case .Revanchism:     return "РЕВАНШИЗМ"
    case .Ideology:       return "ИДЕОЛОГИЯ"
    case .Intervention:   return "ИНТЕРВЕНЦИЯ"
    case .Power_Crisis:   return "КРИЗИС ВЛАСТИ"
    case .Independence:   return "ВОЙНА ЗА НЕЗАВИСИМОСТЬ"
    case .Ally_Duty:      return "СОЮЗНЫЙ ДОЛГ"
    }
    return "СПОР"
}

event_priority :: proc(k: Event_Kind) -> int {
    switch k {
    case .State_Annexed:                      return 9
    case .Secession, .Viceroy_Revolt, .Totalitarian_Takeover: return 8
    case .Coup_Success, .Regime_Change, .Constitutional_Reform: return 7
    case .Sovereign_Killed, .Army_Mutiny, .Schism: return 6
    case .Capital_Fallen, .Capital_Liberated: return 5
    case .Bank_Default, .Economic_Shock, .Earthquake, .Plague: return 4
    case .Elite_Crisis, .Magic_Rise, .Oligarch_Fled: return 3
    case .Famine, .War_Council_Snub:          return 2
    case .War_Declared, .Prosperity:          return 1
    case .None, .Peace_Treaty, .Front_Update, .Coup_Failed,
    .Alliance_Formed, .War_Deterred, .War_Subsidies, .Mobilization:
        return 0
    }
    return 0
}

event_marker :: proc(k: Event_Kind) -> string {
    switch k {
    case .State_Annexed:                      return "X"
    case .Secession, .Viceroy_Revolt:         return "+"
    case .Totalitarian_Takeover:              return "T"
    case .Coup_Success, .Regime_Change:       return "*"
    case .Constitutional_Reform:              return "R"
    case .Sovereign_Killed:                   return "K"
    case .Schism:                             return "S"
    case .Army_Mutiny, .Capital_Fallen, .Capital_Liberated, .Economic_Shock: return "!"
    case .Bank_Default:                       return "$"
    case .Earthquake:                         return "Q"
    case .Plague:                             return "P"
    case .Oligarch_Fled:                      return "O"
    case .Elite_Crisis:                       return "E"
    case .Magic_Rise:                         return "M"
    case .Famine:                             return "F"
    case .War_Declared:                       return "w"
    case .Prosperity:                         return "G"
    case .None, .Peace_Treaty, .Front_Update, .Coup_Failed,
    .Alliance_Formed, .War_Deterred, .War_Subsidies, .Mobilization, .War_Council_Snub:
        return "."
    }
    return "."
}

truncate_utf8 :: proc(s: string, max_runes: int) -> string {
    cnt := 0
    for _, byte_idx in s {
        if cnt == max_runes do return s[:byte_idx]
        cnt += 1
    }
    return s
}

chronicle_format_event :: proc(ev: ^Sim_Event, briefs: []State_Brief) -> string {
    a := brief_safe(briefs, ev.actor_state)
    b := brief_safe(briefs, ev.target_state)

    switch ev.kind {
    case .War_Declared:
        return fmt.tprintf(
        "[АГРЕССИЯ: %s] %s [%s, %v, %d пров., нас. %.0fk] -> %s [%s, %v, %d пров., нас. %.0fk] | Силы: %.2fx | Казна: %.0f/%.0f",
        war_reason_label(ev.reason), a.name, a.code, a.gov_type, a.provs, a.pop_k,
        b.name, b.code, b.gov_type, b.provs, b.pop_k, ev.val_a, a.treasury, b.treasury,
        )
    case .Peace_Treaty:
        if ev.val_a > 0 || ev.val_b > 0 {
            return fmt.tprintf(
            "[МИР] %s [%s] vs %s [%s] (%d дн., повод: %s) | %s +%d пров., %s +%d пров.; грабёж %.1f",
            a.name, a.code, b.name, b.code, ev.extra_int, war_reason_label(ev.reason),
            a.code, int(ev.val_a), b.code, int(ev.val_b), ev.val_c,
            )
        }
        return fmt.tprintf(
        "[МИР] Белый мир %s [%s] vs %s [%s] (%d дн., повод: %s) | Границы сохранены; грабёж %.1f",
        a.name, a.code, b.name, b.code, ev.extra_int, war_reason_label(ev.reason), ev.val_c,
        )
    case .Front_Update:
        return fmt.tprintf(
        "[ФРОНТ] Наступление %s на %s: +%d пров. за мес. (всего занято %d, рубеж #%d)",
        a.code, b.code, ev.extra_int, int(ev.val_a), ev.prov_id,
        )
    case .Capital_Fallen:
        return fmt.tprintf(
        "[ПАДЕНИЕ СТОЛИЦЫ] %s [%s] занял столицу %s [%s] (пров. #%d)! Разграблено %.1f из казны, бесп.: %.0f%%",
        a.name, a.code, b.name, b.code, ev.prov_id, ev.val_a, b.unrest_pct,
        )
    case .Capital_Liberated:
        return fmt.tprintf(
        "[ОСВОБОЖДЕНИЕ СТОЛИЦЫ] %s [%s] отбил столицу (пров. #%d) у %s [%s]! Легитимность: %.0f%%",
        a.name, a.code, ev.prov_id, b.name, b.code, a.legit_pct,
        )
    case .State_Annexed:
        return fmt.tprintf(
        "[ГИБЕЛЬ ДЕРЖАВЫ] %s [%s, %v] пала и поглощена %s [%s]! Передано: нас. %.1fk, казна %.1f",
        a.name, a.code, a.gov_type, b.name, b.code, ev.val_a, ev.val_b,
        )
    case .Secession:
        return fmt.tprintf(
        "[СЕПАРАТИЗМ] От %s [%s] откололась %s [%s] (%v): %d пров., нас. %.1fk, столица #%d | PSI=%.2f",
        a.name, a.code, b.name, b.code, b.gov_type, ev.extra_int, ev.val_a, ev.prov_id, a.psi,
        )
    case .Viceroy_Revolt:
        return fmt.tprintf(
        "[МЯТЕЖ НАМЕСТНИКА] В %s [%s] вице-король #%d поднял провинции (пров. #%d, PSI=%.2f)",
        a.name, a.code, ev.actor_ref_id, ev.prov_id, a.psi,
        )
    case .Coup_Success:
        return fmt.tprintf(
        "[ПЕРЕВОРОТ] %s [%s]: деятель #%d сменил власть (%v -> %v, пров. #%d, backlash=%.2f)",
        a.name, a.code, ev.actor_ref_id, ev.old_gov, ev.new_gov, ev.prov_id, ev.val_a,
        )
    case .Coup_Failed:
        return fmt.tprintf("[ЗАГОВОР ПОДАВЛЕН] %s [%s]: репрессии при дворе (пров. #%d)", a.code, a.name, ev.prov_id)
    case .Sovereign_Killed:
        return fmt.tprintf("[ЦАРЕУБИЙСТВО] В %s [%s] убит правитель (убийца #%d, пров. #%d)", a.name, a.code, ev.actor_ref_id, ev.prov_id)
    case .Totalitarian_Takeover:
        return fmt.tprintf(
        "[ТОТАЛИТАРИЗМ] В %s [%s] клептократ #%d с опорой на армию захватил абсолютную диктатуру (пров. #%d)",
        a.name, a.code, ev.actor_ref_id, ev.prov_id,
        )
    case .Oligarch_Fled:
        return fmt.tprintf(
        "[БЕГСТВО КАПИТАЛА] Из %s [%s] бежал олигарх #%d в %s [%s] (из пров. #%d)",
        a.name, a.code, ev.actor_ref_id, b.name, b.code, ev.prov_id,
        )
    case .Constitutional_Reform:
        return fmt.tprintf(
        "[РЕФОРМА] В %s [%s] элиты вынудили трон к конституционным ограничениям (пров. #%d)",
        a.name, a.code, ev.prov_id,
        )
    case .Earthquake:
        return fmt.tprintf(
        "[ЗЕМЛЕТРЯСЕНИЕ] Подземный толчок в %s [%s] (пров. #%d): разрушения и обновление жил",
        a.name, a.code, ev.prov_id,
        )
    case .Plague:
        return fmt.tprintf(
        "[ЭПИДЕМИЯ] В %s [%s] вспышка мора (пров. #%d)",
        a.name, a.code, ev.prov_id,
        )
    case .Schism:
        return fmt.tprintf(
        "[РАСКОЛ ВЕРЫ] В %s [%s] вспыхнула новая ересь #%d (пров. #%d)",
        a.name, a.code, ev.extra_int, ev.prov_id,
        )
    case .Army_Mutiny:
        return fmt.tprintf(
        "[МЯТЕЖ АРМИИ] В %s [%s] корпус во главе с #%d отказался подчиняться (пров. #%d)!",
        a.name, a.code, ev.actor_ref_id, ev.prov_id,
        )
    case .War_Council_Snub:
        return fmt.tprintf(
        "[ОБХОД СОВЕТА] В %s [%s] сословие #%d возмущено тайной подготовкой к войне (шок=%.2f)",
        a.name, a.code, ev.extra_int, ev.val_a,
        )
    case .Regime_Change:
        return fmt.tprintf(
        "[РЕЖИМ] %s [%s]: %v -> %v (PSI=%.2f) | [%d пров., нас. %.1fk, w=%.2f]",
        a.code, a.name, ev.old_gov, ev.new_gov, a.psi, a.provs, a.pop_k, a.w_real,
        )
    case .Bank_Default:
        return fmt.tprintf(
        "[ДЕФОЛТ] Казна %s [%s] объявила дефолт (долг=%.1fx, доверие -> %.0f%%)",
        a.code, a.name, ev.val_a, ev.val_b * 100.0,
        )
    case .Famine:
        return fmt.tprintf("[ГОЛОД] В %s [%s] продовольственный кризис (w=%.2f, бесп. %.0f%%)", a.code, a.name, ev.val_a, a.unrest_pct)
    case .Elite_Crisis:
        return fmt.tprintf("[КРИЗИС ЭЛИТ] В %s [%s] перепроизводство знати (e_over=%.2f, PSI=%.2f)", a.code, a.name, ev.val_a, ev.val_b)
    case .Magic_Rise:
        return fmt.tprintf("[МАГИЯ] Орден магов в %s [%s] набрал вес (сила=%.1f%%, автономия=%.0f%%)", a.code, a.name, ev.val_a * 100.0, ev.val_b * 100.0)
    case .Prosperity:
        return fmt.tprintf("[РАСЦВЕТ] В %s [%s] золотой век (w=%.2f, легитимность=%.0f%%)", a.code, a.name, ev.val_a, a.legit_pct)
    case .Alliance_Formed:
        return fmt.tprintf("[СОЮЗ] %s [%s] и %s [%s] заключили оборонительный союз (отн. %+.2f)", a.code, a.name, b.code, b.name, ev.val_a)
    case .War_Deterred:
        return fmt.tprintf("[СДЕРЖИВАНИЕ] %s [%s] отменил вторжение в %s [%s] (союзники=%.2fx)", a.code, a.name, b.code, b.name, ev.val_a)
    case .War_Subsidies:
        return fmt.tprintf("[СУБСИДИИ] %s [%s] выделил %.1f казны в поддержку %s [%s]", a.code, a.name, ev.val_a, b.code, b.name)
    case .Mobilization:
        return fmt.tprintf("[МОБИЛИЗАЦИЯ] %s [%s] стягивает войска к %s [%s] (повод: %s, сил: %.2fx)", a.code, a.name, b.code, b.name, war_reason_label(ev.reason), ev.val_a)
    case .Economic_Shock:
        return fmt.tprintf("[ШОК] Поражение %s [%s]: потеряно %.1f казны (80%%), чистота %.2f, PSI=%.2f", a.name, a.code, ev.val_a, a.coin_purity, a.psi)
    case .None:
        return ""
    }
    return ""
}

@(private)
join_slice_tmp :: proc(items: []string, max_show: int) -> string {
    if len(items) == 0 do return ""
    sb := strings.builder_make(context.temp_allocator)
    n := min(len(items), max_show)
    for i in 0 ..< n {
        if i > 0 do strings.write_string(&sb, ", ")
        strings.write_string(&sb, items[i])
    }
    if len(items) > max_show {
        fmt.sbprintf(&sb, " и ещё %d", len(items) - max_show)
    }
    return strings.to_string(sb)
}

chronicle_filter_and_log_event :: proc(cs: ^Chronicle_State, ev: ^Sim_Event, briefs: []State_Brief) {
    if ev.kind == .None do return
    cs.event_counts[int(ev.kind)] += 1

    day := int(ev.day)
    s   := int(ev.actor_state)
    a   := brief_safe(briefs, ev.actor_state)
    b   := brief_safe(briefs, ev.target_state)

    prio := event_priority(ev.kind)
    if prio > 0 {
        msg := chronicle_format_event(ev, briefs)
        append(&cs.timeline_points, Timeline_Event_Point{
            day     = day,
            prio    = prio,
            marker  = event_marker(ev.kind),
            summary = strings.clone(truncate_utf8(msg, 64)),
        })
        if cs.cfg.write_full_text {
            fmt.sbprintf(&cs.chronicle_sb, "[Год %6.2f | Дн.%6d] %s\n", f64(day) / 360.0, day, msg)
        }
    } else if cs.cfg.write_full_text {
        msg := chronicle_format_event(ev, briefs)
        fmt.sbprintf(&cs.chronicle_sb, "[Год %6.2f | Дн.%6d] %s\n", f64(day) / 360.0, day, msg)
    }

    if !cs.cfg.live_console do return

    // Tier 1: судьбоносные события сразу в консоль
    switch ev.kind {
    case .Economic_Shock, .State_Annexed, .Secession, .Capital_Fallen, .Capital_Liberated,
    .Coup_Success, .Viceroy_Revolt, .Sovereign_Killed,
    .Totalitarian_Takeover, .Constitutional_Reform, .Army_Mutiny, .Schism:
        fmt.printf("  [Год %5.1f | Дн.%5d] %s\n", f64(day) / 360.0, day, chronicle_format_event(ev, briefs))
        return

    case .Regime_Change:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_state_tag_day[s][Log_Tag_Idx.Regime] >= 180 {
            if s >= 0 && s < geo.MAX_STATES do cs.last_state_tag_day[s][Log_Tag_Idx.Regime] = day
            fmt.printf("  [Год %5.1f | Дн.%5d] %s\n", f64(day) / 360.0, day, chronicle_format_event(ev, briefs))
        } else {
            cs.digest.suppressed_count += 1
        }
        return

    case .War_Declared:
        is_major := cs.cfg.total_days <= 3600 || b.provs >= 5
        if is_major {
            fmt.printf("  [Год %5.1f | Дн.%5d] %s\n", f64(day) / 360.0, day, chronicle_format_event(ev, briefs))
        } else {
            cs.digest.minor_wars_started += 1
        }
        return

    case .Peace_Treaty:
        changed := ev.val_a > 0 || ev.val_b > 0
        if cs.cfg.total_days <= 3600 || changed || ev.extra_int >= 30 {
            fmt.printf("  [Год %5.1f | Дн.%5d] %s\n", f64(day) / 360.0, day, chronicle_format_event(ev, briefs))
        } else {
            cs.digest.minor_peaces += 1
        }
        return

    // Tier 2: группируемые в периодический дайджест события
    case .Front_Update:
        if len(cs.digest.front_notes) < 6 {
            txt := fmt.tprintf("%s->%s (+%d)", a.code, b.code, ev.extra_int)
            append(&cs.digest.front_notes, strings.clone(txt))
        }
    case .Famine:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Famine] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Famine] = day
            append(&cs.digest.famines, strings.clone(fmt.tprintf("%s (w=%.2f)", a.code, ev.val_a)))
        } else do cs.digest.suppressed_count += 1
    case .Elite_Crisis:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Elite] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Elite] = day
            append(&cs.digest.elite_crises, strings.clone(fmt.tprintf("%s (e=%.2f, PSI=%.2f)", a.code, ev.val_a, ev.val_b)))
        } else do cs.digest.suppressed_count += 1
    case .Bank_Default:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Default] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Default] = day
            append(&cs.digest.defaults, strings.clone(fmt.tprintf("%s (дов.=%.2f)", a.code, ev.val_b)))
        } else do cs.digest.suppressed_count += 1
    case .Magic_Rise:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Magic] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Magic] = day
            append(&cs.digest.magic_events, strings.clone(fmt.tprintf("%s (маг=%.0f%%)", a.code, ev.val_a * 100.0)))
        } else do cs.digest.suppressed_count += 1
    case .Prosperity:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Prosperity] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Prosperity] = day
            append(&cs.digest.prosperities, strings.clone(fmt.tprintf("%s (%v)", a.code, a.gov_type)))
        } else do cs.digest.suppressed_count += 1
    case .Plague:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Plague] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Plague] = day
            append(&cs.digest.plagues, strings.clone(fmt.tprintf("%s (#%d)", a.code, ev.prov_id)))
        } else do cs.digest.suppressed_count += 1
    case .Earthquake:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Earthquake] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Earthquake] = day
            append(&cs.digest.quakes, strings.clone(fmt.tprintf("%s (#%d)", a.code, ev.prov_id)))
        } else do cs.digest.suppressed_count += 1
    case .Oligarch_Fled:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.Oligarch] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.Oligarch] = day
            append(&cs.digest.oligarchs_fled, strings.clone(fmt.tprintf("%s->%s", a.code, b.code)))
        } else do cs.digest.suppressed_count += 1
    case .War_Council_Snub:
        if s < 0 || s >= geo.MAX_STATES || day - cs.last_digest_tag_day[s][Log_Tag_Idx.WarSnub] >= cs.digest_period {
            if s >= 0 && s < geo.MAX_STATES do cs.last_digest_tag_day[s][Log_Tag_Idx.WarSnub] = day
            append(&cs.digest.war_snubs, strings.clone(fmt.tprintf("%s (%.2f)", a.code, ev.val_a)))
        } else do cs.digest.suppressed_count += 1
    case .Alliance_Formed:
        cs.digest.alliances_formed += 1
    case .War_Deterred:
        cs.digest.preps_deterred += 1
    case .War_Subsidies:
        cs.digest.aid_sent += 1
    case .Mobilization, .Coup_Failed, .None:
    }
}

chronicle_flush_digest :: proc(cs: ^Chronicle_State, day: int, force := false) {
    d := &cs.digest
    has_items := len(d.famines) > 0 || len(d.elite_crises) > 0 || len(d.defaults) > 0 ||
    len(d.magic_events) > 0 || len(d.prosperities) > 0 || len(d.front_notes) > 0 ||
    len(d.plagues) > 0 || len(d.quakes) > 0 || len(d.oligarchs_fled) > 0 ||
    len(d.war_snubs) > 0 || d.minor_wars_started > 0 || d.minor_peaces > 0
    if !has_items && !force do return
    if len(cs.history.days) == 0 do return

    last := &cs.history.days[len(cs.history.days) - 1]
    fmt.printf(
    "\n  [Сводка | Год %5.1f | Дн.%5d] Держав: %d | Войн: %d | CPI: %.1f | GDP: %.0f | Торговля: %.1f/дн | Прест.: %.1f%%\n",
    f64(day) / 360.0, day, last.alive_states, last.wars_active,
    last.global_CPI, last.global_GDP, last.global_trade, last.global_crime,
    )
    if len(d.famines) > 0        do fmt.printf("    • Голод (%d): %s\n", len(d.famines), join_slice_tmp(d.famines[:], 6))
    if len(d.plagues) > 0        do fmt.printf("    • Эпидемии (%d): %s\n", len(d.plagues), join_slice_tmp(d.plagues[:], 6))
    if len(d.quakes) > 0         do fmt.printf("    • Землетрясения (%d): %s\n", len(d.quakes), join_slice_tmp(d.quakes[:], 6))
    if len(d.elite_crises) > 0   do fmt.printf("    • Кризис элит (%d): %s\n", len(d.elite_crises), join_slice_tmp(d.elite_crises[:], 6))
    if len(d.oligarchs_fled) > 0 do fmt.printf("    • Бегство капитала (%d): %s\n", len(d.oligarchs_fled), join_slice_tmp(d.oligarchs_fled[:], 6))
    if len(d.war_snubs) > 0      do fmt.printf("    • Обиды военного совета (%d): %s\n", len(d.war_snubs), join_slice_tmp(d.war_snubs[:], 6))
    if len(d.defaults) > 0       do fmt.printf("    • Дефолты (%d): %s\n", len(d.defaults), join_slice_tmp(d.defaults[:], 6))
    if len(d.magic_events) > 0   do fmt.printf("    • Магия/прорывы (%d): %s\n", len(d.magic_events), join_slice_tmp(d.magic_events[:], 6))
    if len(d.prosperities) > 0   do fmt.printf("    • Расцвет (%d): %s\n", len(d.prosperities), join_slice_tmp(d.prosperities[:], 6))
    if d.minor_wars_started > 0 || d.minor_peaces > 0 {
        fmt.printf("    • Локальные конфликты: начато %d малых войн, перемирий %d\n", d.minor_wars_started, d.minor_peaces)
    }
    if len(d.front_notes) > 0 do fmt.printf("    • Активные фронты: %s\n", join_slice_tmp(d.front_notes[:], 4))
    if d.suppressed_count > 0 do fmt.printf("    • (Повторов скрыто: %d; архив -> %s)\n", d.suppressed_count, cs.cfg.log_path)
    if d.alliances_formed > 0 || d.preps_deterred > 0 || d.aid_sent > 0 {
        fmt.printf("    • Дипломатия: союзов=%d, сдержано угроз=%d, субсидий=%d\n",
        d.alliances_formed, d.preps_deterred, d.aid_sent)
    }

    chronicle_clear_digest(d)
    cs.last_digest_day = day
}

chronicle_save_log :: proc(cs: ^Chronicle_State) -> bool {
    if !cs.cfg.write_full_text do return true
    data := transmute([]u8)strings.to_string(cs.chronicle_sb)
    if err := os.write_entire_file(cs.cfg.log_path, data); err != nil {
        fmt.eprintln("[chronicle] не удалось сохранить хронику:", cs.cfg.log_path, err)
        return false
    }
    return true
}

chronicle_export_csv :: proc(cs: ^Chronicle_State) -> bool {
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)

    strings.write_string(&sb, "day,global_CPI,global_GDP,global_trade,global_crime,global_addiction,S2_CPI,S2_legit,S2_crime,S1_crime,S1_caravans,wars_active,alliances_active,alive_states,cons_err,global_pop,mean_w_real,mean_elite_over,mean_PSI,max_PSI,mean_unrest,mean_legit,mean_tech,hegemon_power_pct,top3_power_pct,hegemon_provs_pct,hegemon_code,hegemon_gov,provs_monarchy,provs_republic,provs_junta,provs_theocracy,provs_magocracy\n")
    for &m in cs.history.days {
        fmt.sbprintf(
        &sb,
        "%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.2f,%d,%d,%d,%.3e,%.2f,%.4f,%.4f,%.4f,%.4f,%.3f,%.3f,%.4f,%.3f,%.3f,%.3f,%s,%v,%.3f,%.3f,%.3f,%.3f,%.3f\n",
        m.day, m.global_CPI, m.global_GDP, m.global_trade,
        m.global_crime, m.global_addiction,
        m.S2_CPI, m.S2_legit, m.S2_crime, m.S1_crime, m.S1_caravans,
        m.wars_active, m.alliances_active, m.alive_states, m.cons_err,
        m.global_pop, m.mean_w_real, m.mean_elite_over,
        m.mean_PSI, m.max_PSI, m.mean_unrest, m.mean_legit, m.mean_tech,
        m.hegemon_power_pct, m.top3_power_pct, m.hegemon_provs_pct,
        m.hegemon_code, m.hegemon_gov,
        m.provs_monarchy, m.provs_republic, m.provs_junta,
        m.provs_theocracy, m.provs_magocracy,
        )
    }
    data := transmute([]u8)strings.to_string(sb)
    if err := os.write_entire_file(cs.cfg.csv_world_path, data); err != nil {
        fmt.eprintln("[chronicle] не удалось записать CSV:", cs.cfg.csv_world_path, err)
        return false
    }
    return true
}

chronicle_export_states_csv :: proc(cs: ^Chronicle_State) -> bool {
    sb := strings.builder_make()
    defer strings.builder_destroy(&sb)

    strings.write_string(&sb, "day,state_id,code,name,gov_type,provs,pop,gdp,power,treasury,w_real,elite_over,psi,unrest,legit,crime,tech_era,arcane,at_war\n")
    for &sn in cs.history.state_snaps {
        fmt.sbprintf(
        &sb,
        "%d,%d,%s,\"%s\",%v,%d,%.2f,%.2f,%.2f,%.2f,%.4f,%.4f,%.4f,%.2f,%.2f,%.2f,%.4f,%.4f,%d\n",
        sn.day, sn.state_id, sn.code, sn.name, sn.gov_type,
        sn.provs, sn.pop, sn.gdp, sn.power, sn.treasury,
        sn.w_real, sn.elite_over, sn.psi, sn.unrest, sn.legit, sn.crime,
        sn.tech_era, sn.arcane, sn.at_war,
        )
    }
    data := transmute([]u8)strings.to_string(sb)
    if err := os.write_entire_file(cs.cfg.csv_states_path, data); err != nil {
        fmt.eprintln("[chronicle] не удалось записать CSV держав:", cs.cfg.csv_states_path, err)
        return false
    }
    return true
}

chronicle_print_timeline :: proc(cs: ^Chronicle_State, elapsed_sec: f64) {
    n_days := len(cs.history.days)
    if n_days == 0 do return

    buckets := min(20, max(1, n_days))
    max_wars := 1
    for &m in cs.history.days do if m.wars_active > max_wars do max_wars = m.wars_active

    fmt.println("\n====================================================================================================")
    fmt.println("ШКАЛА ХОДА ВРЕМЕНИ (по эпохам):")
    fmt.println("====================================================================================================")

    markers   := make([]string, buckets)
    headlines := make([]string, buckets)
    best_prio := make([]int, buckets)
    defer delete(markers); defer delete(headlines); defer delete(best_prio)

    for b in 0 ..< buckets {
        markers[b] = "."
        headlines[b] = "спокойное развитие"
        best_prio[b] = -1
    }

    for &tp in cs.timeline_points {
        b := clamp((tp.day * buckets) / n_days, 0, buckets - 1)
        if tp.prio > best_prio[b] {
            best_prio[b] = tp.prio
            markers[b]   = tp.marker
            headlines[b] = tp.summary
        }
    }

    fmt.print("  Лента:  0г |")
    for b in 0 ..< buckets {
        m := markers[b]
        if m == "." {
            d0 := (b * n_days) / buckets
            d1 := ((b + 1) * n_days) / buckets
            w_sum := 0
            for d in d0 ..< d1 do w_sum += cs.history.days[d].wars_active
            if w_sum > (d1 - d0) * max(1, max_wars / 2) do m = "w"
        }
        fmt.printf(" %s |", m)
    }
    fmt.printf(" %.0fг\n", f64(n_days) / 360.0)
    fmt.println("  Маркеры: [X]=гибель [+]=сепарат./мятеж [T]=тоталитар. [*]=режим/переворот [R]=реформа [K]=убийство [S]=раскол")
    fmt.println("           [!]=столица/шок/бунт [$]=дефолт [Q]=землетр. [P]=чума [O]=бегство элит [M]=магия [E]=элиты [w]=войны [.]=ровно")
    fmt.println("----------------------------------------------------------------------------------------------------")
    fmt.println("  Эпоха (Годы)   | Держ | Войны |   CPI |    GDP | Накал войн | Главное событие эпохи")
    fmt.println("----------------------------------------------------------------------------------------------------")

    for b in 0 ..< buckets {
        d0 := (b * n_days) / buckets
        d1 := max(d0 + 1, ((b + 1) * n_days) / buckets)
        cnt := f64(d1 - d0)

        cpi_avg, gdp_avg, war_avg := 0.0, 0.0, 0.0
        for d in d0 ..< d1 {
            cpi_avg += cs.history.days[d].global_CPI
            gdp_avg += cs.history.days[d].global_GDP
            war_avg += f64(cs.history.days[d].wars_active)
        }
        cpi_avg /= cnt
        gdp_avg /= cnt
        war_avg /= cnt
        alive_end := cs.history.days[d1 - 1].alive_states

        bar_len := clamp(int((war_avg / f64(max_wars)) * 10.0 + 0.49), 0, 10)
        bar_buf: [10]u8
        for k in 0 ..< 10 do bar_buf[k] = '#' if k < bar_len else '-'
        hl := truncate_utf8(headlines[b], 58)

        fmt.printf("  %5.1f ..%6.1f |  %3d |  %4.1f | %5.1f | %6.0f | %s | %s\n",
        f64(d0) / 360.0, f64(d1) / 360.0, alive_end, war_avg, cpi_avg, gdp_avg, string(bar_buf[:]), hl)
    }

    days_per_sec := f64(n_days) / max(1e-6, elapsed_sec)
    fmt.println("====================================================================================================")
    fmt.printf("Итог прогона: %.3f сек | %d дней (%.1f лет) | %.0f дн/сек (%.1f лет/сек)\n",
    elapsed_sec, n_days, f64(n_days) / 360.0, days_per_sec, days_per_sec / 360.0)
}

chronicle_print_summary :: proc(cs: ^Chronicle_State, briefs: []State_Brief, total_provs, inv_repairs: int, elapsed_sec: f64) {
    max_err := 0.0
    for &m in cs.history.days do if m.cons_err > max_err do max_err = m.cons_err

    n := len(cs.history.days)
    alive_end := cs.history.days[n - 1].alive_states if n > 0 else 0

    fmt.printf("\nСтатистика симуляции: провинций=%d | живых держав=%d | max cons_err=%.3e | inv_repairs=%d\n",
    total_provs, alive_end, max_err, inv_repairs)
    fmt.printf(
    "События: Войн=%d Мир=%d Стол=%d Гиб=%d Сеп=%d Реж=%d Перев=%d Мятеж=%d Тотал=%d Реф=%d Деф=%d\n",
    cs.event_counts[int(Event_Kind.War_Declared)],
    cs.event_counts[int(Event_Kind.Peace_Treaty)],
    cs.event_counts[int(Event_Kind.Capital_Fallen)],
    cs.event_counts[int(Event_Kind.State_Annexed)],
    cs.event_counts[int(Event_Kind.Secession)],
    cs.event_counts[int(Event_Kind.Regime_Change)],
    cs.event_counts[int(Event_Kind.Coup_Success)],
    cs.event_counts[int(Event_Kind.Viceroy_Revolt)],
    cs.event_counts[int(Event_Kind.Totalitarian_Takeover)],
    cs.event_counts[int(Event_Kind.Constitutional_Reform)],
    cs.event_counts[int(Event_Kind.Bank_Default)],
    )
    fmt.printf(
    "Мир/Элита: Бегство=%d Арм.мятеж=%d Раскол=%d Землетр=%d Чума=%d Гол=%d Элит=%d Маг=%d Расц=%d\n",
    cs.event_counts[int(Event_Kind.Oligarch_Fled)],
    cs.event_counts[int(Event_Kind.Army_Mutiny)],
    cs.event_counts[int(Event_Kind.Schism)],
    cs.event_counts[int(Event_Kind.Earthquake)],
    cs.event_counts[int(Event_Kind.Plague)],
    cs.event_counts[int(Event_Kind.Famine)],
    cs.event_counts[int(Event_Kind.Elite_Crisis)],
    cs.event_counts[int(Event_Kind.Magic_Rise)],
    cs.event_counts[int(Event_Kind.Prosperity)],
    )

    fmt.println("\nИтоговое состояние живых держав:")
    fmt.println("Код  | Строй              | Пров | Насел.k | e_over | PSI  | Казна")
    for s in 0 ..< min(geo.MAX_STATES, len(briefs)) {
        b := &briefs[s]
        if !b.alive do continue
        fmt.printf("%-4s | %-18v | %4d | %7.1f | %6.2f | %4.2f | %9.1f\n",
        b.code, b.gov_type, b.provs, b.pop_k, b.elite_over, b.psi, b.treasury)
    }

    chronicle_print_timeline(cs, elapsed_sec)
}