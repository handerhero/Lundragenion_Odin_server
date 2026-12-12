package world_sim

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import chronicle "chronicle"
import engine "engine"
import geo "geo"

detect_world_dir :: proc() -> string {
    for c in ([?]string{"world", "../world", "../../world"}) {
        if os.exists(fmt.tprintf("%s/segments.bin", c)) || os.exists(fmt.tprintf("%s/rivers.bin", c)) do return c
    }
    return "world"
}

main :: proc() {
    world_dir    := detect_world_dir()
    days         := 144000
    target_cells := geo.DEFAULT_TARGET_CELLS
    init_states  := geo.INITIAL_STATES
    n_threads    := 14

    if len(os.args) > 1 && os.args[1] != "-" do world_dir = os.args[1]
    if len(os.args) > 2 { if v, ok := strconv.parse_int(os.args[2]); ok do days = v }
    if len(os.args) > 3 { if v, ok := strconv.parse_int(os.args[3]); ok do target_cells = v }
    if len(os.args) > 4 { if v, ok := strconv.parse_int(os.args[4]); ok do init_states = v }

    desc, seg_ok, riv_ok := geo.world_desc_load_from_dir(world_dir)
    defer geo.world_desc_destroy(&desc)
    fmt.printf("Источник (%s): segments.bin=%v, rivers.bin=%v\n", world_dir, seg_ok, riv_ok)

    sim := new(engine.Planetary_Sim)
    defer free(sim)
    engine.sim_init(sim, &desc, seed = 42, target_cells = target_cells, num_init_states = init_states)
    defer engine.sim_destroy(sim)

    pool := engine.engine_pool_start(sim, n_threads)
    defer engine.engine_pool_stop(&pool)

    chr: chronicle.Chronicle_State
    chronicle.chronicle_init(&chr, chronicle.Chronicle_Config{
        total_days      = days,
        live_console    = true,
        write_full_text = true,
    })
    defer chronicle.chronicle_destroy(&chr)

    t0 := time.tick_now()
    last_out: engine.Day_Output

    for t in 0 ..< days {
        last_out = engine.sim_step_day(sim, &pool, t, .Crisis_S2_S1)

        // Передача POD-данных из engine в chronicle
        m_chr := transmute(chronicle.Day_Metrics)last_out.metrics
        b_chr := transmute([geo.MAX_STATES]chronicle.State_Brief)last_out.briefs
        e_chr := transmute([]chronicle.Sim_Event)last_out.events
        for &sn in last_out.state_snaps {
            chronicle.chronicle_record_state_snap(&chr, transmute(chronicle.State_Snap)sn)
        }
        chronicle.chronicle_process_day(&chr, t, m_chr, b_chr[:], e_chr)
        free_all(context.temp_allocator)
    }

    elapsed := time.duration_seconds(time.tick_since(t0))
    b_end   := transmute([geo.MAX_STATES]chronicle.State_Brief)last_out.briefs
    chronicle.chronicle_finalize(&chr, b_end[:], len(sim.geomap.provinces), sim.cw.inv_repairs, elapsed)
    geo.geo_export_bmp(&sim.geomap, &desc, sim.cw.state_color[:], "political_geography_era_end.bmp")
}