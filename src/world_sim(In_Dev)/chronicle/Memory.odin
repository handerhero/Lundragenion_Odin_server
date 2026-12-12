package chronicle

import "core:strings"
import geo "../geo"

chronicle_init :: proc(cs: ^Chronicle_State, cfg: Chronicle_Config) {
    cs^ = {}
    cs.cfg = cfg
    if cs.cfg.log_path == ""        do cs.cfg.log_path        = "sim_chronicle.log"
    if cs.cfg.csv_world_path == ""  do cs.cfg.csv_world_path  = "planet_sim.csv"
    if cs.cfg.csv_states_path == "" do cs.cfg.csv_states_path = "planet_states.csv"

    if cfg.write_full_text {
        cs.chronicle_sb = strings.builder_make()
        strings.write_string(&cs.chronicle_sb, "=== ПОЛНАЯ ХРОНИКА СИМУЛЯЦИИ ===\n")
    }

    T := cfg.total_days
    if T <= 1800 do cs.digest_period = 90
    else if T <= 18000 do cs.digest_period = 360
    else do cs.digest_period = 1080

    for s in 0 ..< geo.MAX_STATES {
        for k in 0 ..< len(Log_Tag_Idx) {
            cs.last_state_tag_day[s][k]  = -100_000
            cs.last_digest_tag_day[s][k] = -100_000
        }
    }
}

chronicle_clear_digest :: proc(d: ^Chronicle_Digest) {
    for x in d.famines        do delete(x)
    for x in d.elite_crises   do delete(x)
    for x in d.defaults       do delete(x)
    for x in d.magic_events   do delete(x)
    for x in d.prosperities   do delete(x)
    for x in d.front_notes    do delete(x)
    for x in d.plagues        do delete(x)
    for x in d.quakes         do delete(x)
    for x in d.oligarchs_fled do delete(x)
    for x in d.war_snubs      do delete(x)

    clear(&d.famines)
    clear(&d.elite_crises)
    clear(&d.defaults)
    clear(&d.magic_events)
    clear(&d.prosperities)
    clear(&d.front_notes)
    clear(&d.plagues)
    clear(&d.quakes)
    clear(&d.oligarchs_fled)
    clear(&d.war_snubs)

    d.minor_wars_started = 0
    d.minor_peaces       = 0
    d.suppressed_count   = 0
    d.alliances_formed   = 0
    d.preps_deterred     = 0
    d.ally_calls         = 0
    d.aid_sent           = 0
}

chronicle_destroy :: proc(cs: ^Chronicle_State) {
    if cs.cfg.write_full_text {
        strings.builder_destroy(&cs.chronicle_sb)
    }
    chronicle_clear_digest(&cs.digest)
    delete(cs.digest.famines)
    delete(cs.digest.elite_crises)
    delete(cs.digest.defaults)
    delete(cs.digest.magic_events)
    delete(cs.digest.prosperities)
    delete(cs.digest.front_notes)
    delete(cs.digest.plagues)
    delete(cs.digest.quakes)
    delete(cs.digest.oligarchs_fled)
    delete(cs.digest.war_snubs)

    for &m in cs.history.days do delete(m.hegemon_code)
    delete(cs.history.days)

    for &sn in cs.history.state_snaps {
        delete(sn.code)
        delete(sn.name)
    }
    delete(cs.history.state_snaps)

    for &tp in cs.timeline_points do delete(tp.summary)
    delete(cs.timeline_points)
}

chronicle_record_day_metrics :: proc(cs: ^Chronicle_State, m: Day_Metrics) {
    copy_m := m
    copy_m.hegemon_code = strings.clone(m.hegemon_code)
    append(&cs.history.days, copy_m)
}

chronicle_record_state_snap :: proc(cs: ^Chronicle_State, sn: State_Snap) {
    copy_s := sn
    copy_s.code = strings.clone(sn.code)
    copy_s.name = strings.clone(sn.name)
    append(&cs.history.state_snaps, copy_s)
}