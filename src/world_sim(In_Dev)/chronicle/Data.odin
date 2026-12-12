package chronicle

import "core:strings"
import geo "../geo"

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

// 36 байт, 100% POD — движок плодит события без fmt.aprintf и аллокаций
Sim_Event :: struct {
    day:          u32,
    kind:         Event_Kind,
    reason:       War_Reason,
    old_gov:      geo.Government_Type,
    new_gov:      geo.Government_Type,
    actor_state:  i16, // -1 если глобальное
    target_state: i16,
    prov_id:      i32,
    actor_ref_id: u32,
    val_a:        f32,
    val_b:        f32,
    val_c:        f32,
    extra_int:    i32,
}
#assert(size_of(Sim_Event) <= 40)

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

Sim_History :: struct {
    days:        [dynamic]Day_Metrics,
    state_snaps: [dynamic]State_Snap,
}

Timeline_Event_Point :: struct {
    day:     int,
    prio:    int,
    marker:  string,
    summary: string,
}

Log_Tag_Idx :: enum {
    Regime,
    Famine,
    Elite,
    Default,
    Magic,
    Prosperity,
    Plague,
    Earthquake,
    Oligarch,
    WarSnub,
}

Chronicle_Digest :: struct {
    famines:            [dynamic]string,
    elite_crises:       [dynamic]string,
    defaults:           [dynamic]string,
    magic_events:       [dynamic]string,
    prosperities:       [dynamic]string,
    front_notes:        [dynamic]string,
    plagues:            [dynamic]string,
    quakes:             [dynamic]string,
    oligarchs_fled:     [dynamic]string,
    war_snubs:          [dynamic]string,
    minor_wars_started: int,
    minor_peaces:       int,
    suppressed_count:   int,
    alliances_formed:   int,
    preps_deterred:     int,
    ally_calls:         int,
    aid_sent:           int,
}

Chronicle_Config :: struct {
    total_days:      int,
    live_console:    bool,
    write_full_text: bool,
    log_path:        string,
    csv_world_path:  string,
    csv_states_path: string,
}

Chronicle_State :: struct {
    cfg:                 Chronicle_Config,
    history:             Sim_History,
    digest:              Chronicle_Digest,
    chronicle_sb:        strings.Builder,
    timeline_points:     [dynamic]Timeline_Event_Point,
    event_counts:        [len(Event_Kind)]int,

    digest_period:       int,
    last_digest_day:     int,
    last_state_tag_day:  [geo.MAX_STATES][len(Log_Tag_Idx)]int,
    last_digest_tag_day: [geo.MAX_STATES][len(Log_Tag_Idx)]int,
}