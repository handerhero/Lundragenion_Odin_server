package army

import "base:runtime"
import geo "../geo"

ARMY_ESTATE_COUNT :: 7 // совпадает с country.Estate (0=Crown, 1=High_Nobility, 2=Clergy, 3=Merchants, 4=Military, 5=Peasantry, 6=Mages)

ARMY_DEAD   :: u8(0)
ARMY_ALIVE  :: u8(1)
ARMY_ROUTED :: u8(2) // бежит после поражения до безопасной провинции

// Поколенческая ссылка на актора (совместима по формату с persona.Actor_Ref)
Army_Actor_Ref :: struct {
    idx: u16,
    gen: u16,
}

INVALID_ARMY_ACTOR :: Army_Actor_Ref{0xFFFF, 0}

Army_Ref :: struct {
    idx: u16,
    gen: u16,
}

INVALID_ARMY :: Army_Ref{0xFFFF, 0}

Army_Order :: enum u8 {
    Hold,             // стоянка / перегруппировка
    March,            // движение к target_prov_id
    Siege,            // осада крепости в текущей провинции
    Suppress,         // подавление мятежей и охрана порядка
    Raid_Forage,      // грабёж и принудительная фуражировка
    Retreat,          // отступление после разгрома
    March_On_Capital, // мятеж полководца ("переход Рубикона")
}

// Боевая точка на карте с внутренним вектором состояния и привязанными акторами
Army_Unit :: struct {
    id:                   u32,
    gen:                  u16,
    owner_state:          u16,
    alive:                u8,
    is_mercenary:         bool,
    mutinous:             bool,
    _pad0:                u8,

    // Положение и логистика
    prov_id:              u16,
    target_prov_id:       u16,
    next_hop_prov:        u16,
    home_base_prov:       u16,
    march_progress:       f32, // 0..1 до перехода в next_hop_prov
    env_supply:           f32, // 0..1 доступность обозов с тыла (считается BFS в pre_step)
    retreat_cooldown:     u16,

    order:                Army_Order,

    // Привязанные личности (из persona через engine)
    commander:            Army_Actor_Ref,
    mage_attach:          Army_Actor_Ref,
    commander_skill:      f32, // 0.5..1.5
    commander_charisma:   f32, // 0..1
    mage_skill:           f32, // 0..1.5
    commander_loyalty:    i8,  // -127..127 лояльность полководца суверену

    // Внутреннее состояние лояльности и оплаты
    loyalty_to_commander: i8,  // -127..127 (личная преданность командиру)
    loyalty_to_state:     i8,  // -127..127 (верность короне)
    unpaid_days:          u16,

    // Вектор внутреннего состояния (0..1)
    supply:               f32,
    morale:               f32,
    cohesion:             f32,
    fatigue:              f32,
    veterancy:            f32,

    // Состав отряда (численность по родам)
    levies:               f64, // ополчение (.Peasantry)
    regulars:             f64, // профессионалы (.Military)
    knights:              f64, // тяжёлая знать (.High_Nobility)
    siege_train:          f64, // осадные машины и сапёры
    mercenaries:          f64, // наёмники (.Military)
    battle_mages:         f64, // боевые маги (.Mages)

    // Бухгалтерия наград/грабежа и дневных потерь
    loot_buffer:          f64,
    daily_upkeep:         f64,
    day_casualties:       [ARMY_ESTATE_COUNT]f64,
}

// Состояние осады конкретной провинции (нельзя взять крепость за пару дней)
Siege_State :: struct {
    active:          bool,
    attacker_state:  u16,
    days_elapsed:    u16,
    breach_progress: f32, // 0..1
    disease_level:   f32, // 0..1 (удар по осаждающим в долгих осадах/зимой)
}

// Вход из province (заполняется engine или тестовой заглушкой)
Army_Prov_View :: struct {
    owner_state:      u16,
    controller_state: u16, // может отличаться от owner_state при оккупации
    move_cost:        f32, // 1.0 равнина, 2.5 горы, 2.0 болота
    road_level:       f32, // 0..1+ (ускоряет марш и обоз)
    weather_penalty:  f32, // 0..1 (зима / распутица)
    fort_level:       f32, // 0..5+ (уровень крепостных стен и барьеров)
    fort_integrity:   f32, // 0..1 (текущая целостность укреплений)
    garrison:         f64, // локальный гарнизон крепости
    local_supply_cap: f64, // сколько фуража выдерживает провинция в день
    m_circ_avail:     f64, // доступные для грабежа деньги в обращении
    mana_avail:       f32,
    defense_terrain:  f32, // 0..1 (бонус рельефа защитнику)
}

// Воздействие всех находящихся в провинции отрядов (обратно в province/engine)
Army_Prov_Impact :: struct {
    forage_drain:       f64,
    loot_requested:     f64, // просимый грабёж (engine клампит по m_circ и гарантирует 0.0 cons_err)
    dev_damage:         f32,
    unrest_delta:       f32,
    repression_power:   f32,
    mana_drain:         f32,

    // Изменения осад и оккупации
    fort_integrity_new: f32,
    garrison_new:       f64,
    new_controller:     u16,
    controller_changed: bool,
    siege_active:       bool,
    battle_happened:    bool,
}

Army_State_Input :: struct {
    alive:        bool,
    capital_prov: u16,
    pay_ratio:    f32, // 0..1: какую долю жалования смогла заплатить страна (country.last_mil_pay_ratio)
    magic_mult:   f32, // множитель боевой магии строя
    holy_zeal:    f32, // опосредованный бонус от Бога в священной войне
    tech_era:     f32,
}

Army_State_Output :: struct {
    active_armies:        int,
    active_manpower:      f64,
    upkeep_required:      f64,
    loot_captured:        f64,
    casualties_by_estate: [ARMY_ESTATE_COUNT]f64, // прямо в country.Country_Province_Input.war_casualties!
    war_score_delta:      f32,
    mutiny_count:         int,
    mutiny_leader:        Army_Actor_Ref,
}

Army_Event_Kind :: enum u8 {
    None,
    Battle_Won,
    Battle_Lost,
    Siege_Won,
    Army_Routed,
    Army_Starving,
    Mutiny_Started,
    Mercenary_Deserted,
    Province_Looted,
}

Army_Event :: struct {
    day:      int,
    state_id: u16,
    prov_id:  u16,
    kind:     Army_Event_Kind,
    army_ref: Army_Ref,
    actor:    Army_Actor_Ref,
    amount:   f64,
}

Army_World :: struct {
    units:            [dynamic]Army_Unit,
    free_slots:       [dynamic]u16,
    next_id:          u32,
    cur_day:          int,

    // Граф смежности провинций (CSR — не зависит от внутренней структуры geoologial/province!)
    num_provs:        int,
    prov_adj_offset:  [dynamic]int,
    prov_adj_count:   [dynamic]int,
    prov_adj_list:    [dynamic]u16,
    prov_adj_cost:    [dynamic]f32,

    prov_views:       []Army_Prov_View,
    prov_sieges:      []Siege_State,
    prov_impacts:     []Army_Prov_Impact,

    // Пространственный индекс армий по провинциям (пересобирается за O(U) перед боями)
    prov_army_buf:    [dynamic]u16,
    prov_army_offset: []int,
    prov_army_count:  []int,

    // Скрэтч-буферы для BFS снабжения и поиска пути (1 копия на мир!)
    scratch_supply:   []f32,
    scratch_parent:   []u16,
    scratch_queue:    [dynamic]u16,

    // Дипломатические матрицы состояния (O(1) проверка вражды/союза)
    war_matrix:       [geo.MAX_STATES][geo.MAX_STATES]bool,
    allied_matrix:    [geo.MAX_STATES][geo.MAX_STATES]bool,

    inputs:           [geo.MAX_STATES]Army_State_Input,
    outputs:          [geo.MAX_STATES]Army_State_Output,

    state_rng_state:  [geo.MAX_STATES]runtime.Default_Random_State,
    state_rng:        [geo.MAX_STATES]runtime.Random_Generator,

    events:           [dynamic]Army_Event,
}