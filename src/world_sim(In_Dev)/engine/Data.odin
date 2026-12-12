package engine

import "base:runtime"
import "core:sync"
import "core:thread"
import army "../army"
import country "../country"
import geo "../geo"
import persona "../persona"
import province "../province"
import religion "../religion"

Scenario_Kind :: enum {
    Crisis_S2_S1,
    Baseline,
}

Event_Kind :: enum u8 {
    None,
    War_Declared,
    Peace_Treaty,
    Front_Update,
    Capital_Fallen,
    Capital_Liberated,
    State_Annexed,
    Secession,
    Regime_Change,
    Coup_Success,
    Coup_Failed,
    Viceroy_Revolt,
    Sovereign_Killed,
    Bank_Default,
    Famine,
    Elite_Crisis,
    Magic_Rise,
    Prosperity,
    Alliance_Formed,
    War_Deterred,
    War_Subsidies,
    Mobilization,
    Economic_Shock,
    Totalitarian_Takeover,
    Oligarch_Fled,
    Constitutional_Reform,
    Earthquake,
    Plague,
    Schism,
    Army_Mutiny,
    War_Council_Snub,
}

War_Reason :: enum u8 {
    Border_Dispute,
    Overpopulation,
    Loot,
    Trade_Tariffs,
    Revanchism,
    Ideology,
    Intervention,
    Power_Crisis,
    Independence,
    Ally_Duty,
}

Sim_Event :: struct {
    day:          u32,
    kind:         Event_Kind,
    reason:       War_Reason,
    old_gov:      geo.Government_Type,
    new_gov:      geo.Government_Type,
    actor_state:  i16,
    target_state: i16,
    prov_id:      i32,
    actor_ref_id: u32,
    val_a:        f32,
    val_b:        f32,
    val_c:        f32,
    extra_int:    i32,
}

State_Brief :: struct {
    alive:        bool,
    code:         string,
    name:         string,
    gov_type:     geo.Government_Type,
    biome:        geo.Biome,
    provs:        int,
    pop_k:        f64,
    treasury:     f64,
    unrest_pct:   f64,
    legit_pct:    f64,
    w_real:       f64,
    elite_over:   f64,
    psi:          f64,
    credit_trust: f64,
    tech_era:     f32,
    arcane_inst:  f32,
    archmages:    f64,
    coin_purity:  f64,
    tariffs_pct:  f64,
}

Day_Metrics :: struct {
    day:               int,
    global_CPI:        f64,
    global_GDP:        f64,
    global_trade:      f64,
    global_crime:      f64,
    global_addiction:  f64,
    S2_CPI:            f64,
    S2_legit:          f64,
    S2_crime:          f64,
    S1_crime:          f64,
    S1_caravans:       f64,
    wars_active:       int,
    alliances_active:  int,
    alive_states:      int,
    cons_err:          f64,
    global_pop:        f64,
    mean_w_real:       f64,
    mean_elite_over:   f64,
    mean_PSI:          f64,
    max_PSI:           f64,
    mean_unrest:       f64,
    mean_legit:        f64,
    mean_tech:         f64,
    hegemon_power_pct: f64,
    top3_power_pct:    f64,
    hegemon_provs_pct: f64,
    hegemon_code:      string,
    hegemon_gov:       geo.Government_Type,
    provs_monarchy:    f64,
    provs_republic:    f64,
    provs_junta:       f64,
    provs_theocracy:   f64,
    provs_magocracy:   f64,
}

State_Snap :: struct {
    day:        int,
    state_id:   int,
    code:       string,
    name:       string,
    gov_type:   geo.Government_Type,
    provs:      int,
    pop:        f64,
    gdp:        f64,
    power:      f64,
    treasury:   f64,
    w_real:     f64,
    elite_over: f64,
    psi:        f64,
    unrest:     f64,
    legit:      f64,
    crime:      f64,
    tech_era:   f32,
    arcane:     f32,
    at_war:     int,
}

Day_Output :: struct {
    metrics:     Day_Metrics,
    briefs:      [geo.MAX_STATES]State_Brief,
    events:      []Sim_Event,
    state_snaps: []State_Snap,
}

Sim_Snapshot :: struct {
    pg_season_t:      [256]f32,
    pg_rain_t:        [256]f32,
    pg_crime_s:       [256]f32,
    pg_mana_s:        [256]f32,

    prev_ev_cd:       [geo.MAX_STATES][4]f32,
    prev_def_cd:      [geo.MAX_STATES]f32,
    prev_gov:         [geo.MAX_STATES]geo.Government_Type,
    prev_reg_cd:      [geo.MAX_STATES]f32,

    reg_rain:         [geo.MAX_PLAYER_REGS]f32,
    reg_temp:         [geo.MAX_PLAYER_REGS]f32,
    reg_crime:        [geo.MAX_PLAYER_REGS]f32,
    reg_tax:          [geo.MAX_PLAYER_REGS]f32,
    reg_trust:        [geo.MAX_PLAYER_REGS]f32,
    reg_archmages:    [geo.MAX_PLAYER_REGS]f32,
    reg_enforce:      [geo.MAX_PLAYER_REGS]f32,
}

Planetary_Sim :: struct {
    rng_state:           runtime.Default_Random_State,
    rng:                 runtime.Random_Generator,
    world_desc:          ^geo.World_Desc,
    world_coupled:       bool,

    // 6 независимых модулей под управлением engine
    pgrid:               ^geo.Planet_Grid,
    regions:             [geo.MAX_PLAYER_REGS]^geo.Player_Region,
    num_regions:         int,
    geomap:              geo.Geo_Map,

    prov:                province.Province_World,
    cw:                  country.Country_World,
    pers:                persona.Persona_World,
    aw:                  army.Army_World,
    rw:                  religion.Religion_World,

    // Геополитика и войны между державами
    diplo:               [geo.MAX_STATES][geo.MAX_STATES]i8,
    war_aggressor:       [geo.MAX_STATES][geo.MAX_STATES]bool,
    war_days:            [geo.MAX_STATES][geo.MAX_STATES]int,
    truce_timer:         [geo.MAX_STATES][geo.MAX_STATES]int,
    affinity:            [geo.MAX_STATES][geo.MAX_STATES]f64,

    pg_fert_avg:         [geo.MAX_STATES]f64,
    pg_bandit_avg:       [geo.MAX_STATES]f64,
    pg_mana_avg:         [geo.MAX_STATES]f64,

    war_front_gains:     [geo.MAX_STATES][geo.MAX_STATES]int,
    war_front_last_prov: [geo.MAX_STATES][geo.MAX_STATES]u32,
    war_loot_total:      [geo.MAX_STATES][geo.MAX_STATES]f64,
    war_cap_fallen:      [geo.MAX_STATES][geo.MAX_STATES]bool,
    war_reason:          [geo.MAX_STATES][geo.MAX_STATES]War_Reason,

    war_prep_reason:     [geo.MAX_STATES][geo.MAX_STATES]War_Reason,
    aid_cooldown:        [geo.MAX_STATES][geo.MAX_STATES]int,

    recovery_until:      [geo.MAX_STATES]int,
    state_cap_prov:      [geo.MAX_STATES]u16,

    // Базовый аудит сохранения денег планеты (province + country + persona + army)
    total_m_initial:     f64,

    // Выходные буферы текущего дня
    day_events:          [dynamic]Sim_Event,
    day_snaps:           [dynamic]State_Snap,
    day_briefs:          [geo.MAX_STATES]State_Brief,
    snap:                Sim_Snapshot,
}

Engine_Shared :: struct {
    sim:       ^Planetary_Sim,
    day:       u32,
    quakes:    []bool,
    plagues:   []bool,
    bar_start: sync.Barrier,
    bar_mid:   sync.Barrier,
    bar_end:   sync.Barrier,
    accums:    [geo.MAX_STATES]geo.State_Grid_Accum,
    stop:      bool,
}

Engine_Worker :: struct {
    tid:       int,
    n_threads: int,
    sh:        ^Engine_Shared,
}

Engine_Pool :: struct {
    sh:      ^Engine_Shared,
    workers: []Engine_Worker,
    threads: []^thread.Thread,
}