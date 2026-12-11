package chronicle

chronicle_process_day :: proc(
cs:      ^Chronicle_State,
day:     int,
metrics: Day_Metrics,
briefs:  []State_Brief,
events:  []Sim_Event,
) {
    chronicle_record_day_metrics(cs, metrics)

    for i in 0 ..< len(events) {
        ev := events[i]
        chronicle_filter_and_log_event(cs, &ev, briefs)
    }

    if cs.cfg.live_console && day > 0 && (day - cs.last_digest_day >= cs.digest_period) {
        chronicle_flush_digest(cs, day, force = (day % 3600 == 0))
    }
}

chronicle_finalize :: proc(
cs:          ^Chronicle_State,
briefs:      []State_Brief,
total_provs: int,
inv_repairs: int,
elapsed_sec: f64,
) {
    last_day := len(cs.history.days) - 1
    if cs.cfg.live_console && last_day >= 0 {
        chronicle_flush_digest(cs, last_day, force = false)
    }
    _ = chronicle_save_log(cs)
    _ = chronicle_export_csv(cs)
    _ = chronicle_export_states_csv(cs)
    chronicle_print_summary(cs, briefs, total_provs, inv_repairs, elapsed_sec)
}