package province

MAX_STATES       :: 96
GOODS_COUNT      :: 10
STRATA_COUNT     :: 7
INFRA_KINDS      :: 6
POLICY_AXES      :: 5
NEWS_WHEEL_SLOTS :: 64
MAX_ACTIVE_NEWS  :: 128

FIXED_SHIFT :: 8
FIXED_ONE   :: u16(1 << FIXED_SHIFT) // 256 = 1.0 в формате 8.8 fixed-point
FIXED_MAX   :: u16(65535)

ECON_EPS :: 1e-9

Good_Kind :: enum u8 {
    Food,          // 0: зерно, скот, рыба (фураж армий и питание населения)
    Metal,         // 1: железо и медь (инструменты k_tools, крепости, оружие)
    Reagents,      // 2: травы, алхимия, медицина (подавление болезней и мора)
    Timber,        // 3: лес (стройка, крепи для глубоких шахт, обогрев)
    Fuel_Coal,     // 4: уголь, нефть, энергия (плавка металла, насосы глубоких шахт)
    Luxury,        // 5: пряности, шёлк, самоцветы (довольство знати и купцов)
    Mana_Crystal,  // 6: кристаллы маны (башни магов, ретрансляторы, боевые маги)
    Livestock,     // 7: кони и тягловый скот (проводимость дорог и тяжёлые отряды)
    Gold_Bullion,  // 8: золото (чеканка монеты в казну, доверие к монете)
    Sulfur_Powder, // 9: сера и порох (глубинное взрывное дело, осадная мощь и форты)
}

Stratum_Kind :: enum u8 {
    Crown_Admin,
    High_Nobility,
    Clergy,
    Merchants,
    Military,
    Peasantry,
    Mages,
}

Infra_Kind :: enum u8 {
    Roads,       // скорость товаров, миграции и новостей
    Ports,       // морская торговля и снабжение
    Granaries,   // сохранность еды и демпфер голода
    Academies,   // рост tech_progress и literacy
    Mage_Towers, // дальние магические каналы связи и защита от климата
    Forts,       // стены и укрепления провинции
}

Policy_Axis :: enum u8 {
    Tax_Extraction,
    Military_Budget,
    Mage_Autonomy,
    Trade_Tariffs,
    Enforcement,
}

Province_Flag :: enum u32 {
    Capital,
    Coastal,
    Mountain_Pass,
    Fortified,
    Encircled,
    Mage_Enclave,
    Trade_Hub,
    Famine_Shock,
}

News_Kind :: enum u8 {
    Regime_Coup,
    War_Declared,
    Capital_Fallen,
    Famine_Panic,
    Magic_Breakthrough,
    Tax_Hike,
    Peace_Treaty,
    Earthquake_Quake,
    Plague_Outbreak,
}

Biome_Kind :: enum u8 {
    Coast,
    Desert,
    Forest,
    Plains,
    Mountain,
    Tundra,
}

// Входные параметры геологии и среды (заполняются из geoologial / Planet_Grid)
Env_Input :: struct {
    elev_m:       f32,
    roughness:    f32,
    tectonic:     f32,
    humidity:     f32,
    karst:        f32,
    river_irrig:  f32,
    lat_deg:      f32,
    temp_c:       f32,
    rain_mult:    f32,
    mana_field:   f32,
    war_pressure: f32,

    // Детальные слои из planet_geo.bin (L2/L3)
    magmatism:    f32,
    sediment:     f32,
    soil_fert:    f32,
    iron_rich:    f32,
    copper_rich:  f32,
    gold_rich:    f32,
    coal_rich:    f32,
    oil_rich:     f32,
    sulfur_rich:  f32,
    uranium_rich: f32,
    geothermal:   f32,
    toxic_gas:    f32,

    coastal:      bool,
    biome:        Biome_Kind,
}

// Директивы государства + внешние входы за тик (из country, army, religion, persona)
State_Directives :: struct {
    tax_rate:           f32,
    mil_budget:         f32,
    mage_autonomy:      f32,
    tariffs:            f32,
    enforcement:        f32,
    tech_era:           f32,
    coin_purity:        f32,
    state_legit:        f32,
    arcane_inst:        f32,
    corruption:         f32,
    monetization:       f32,
    center_proj_base:   f32, // базовая проекция центра (из country)
    remit_rate:         f32, // доля local_treasury, пересылаемая в центр
    mil_pay_ratio:      f32,
    price_level:        f64,
    at_war:             bool,
    censorship_lvl:     u16, // 8.8 fixed
    deity_weather_bias: f32,
    deity_mana_bias:    f32,
    social_support:     f32,
}

// Поступающее в конкретную провинцию воздействие армий и вложений олигархов
Prov_External_Input :: struct {
    forage_drain:     f64, // еда, съеденная армиями на месте
    loot_requested:   f64, // запрос грабежа из m_circ (реальный съём вернётся в loot_granted)
    invest_inflow:    f64, // вливания в экономику/инфраструктуру от олигархов/казны
    relief_inflow:    f64, // хлебные/антикризисные вливания центра
    repression_power: f32, // силовое подавление от армий
    mana_drain:       f32, // расход маны боевыми магами
    dev_damage:       f32,
    unrest_delta:     f32,
    fort_integrity:   f32, // если >= 0 — обновление от осад в army
    has_fort_update:  bool,
    siege_active:     bool,
}

Prov_External_Output :: struct {
    loot_granted:     f64, // сколько реально снято с m_circ (0.0 cons_err)
    remitted_to_cent: f64, // сколько передано в country.treasury
    gold_minted:      f64, // отчеканено из Gold_Bullion (учтено в total_minted)
    value_score:      f32, // для persona.Prov_Actor_View
    center_proj:      f32, // итоговая проекция силы центра в этой точке
    repression:       f32,
    news_alert:       bool,
}

Stratum_State :: struct {
    pop_share:    f32,
    wealth_share: f32,
    satisfaction: f32,
    radicalism:   f32,
    progress:     u16,
    _pad:         u16,
}

// Компактный POD (< 1024 байт при 10 товарах, лимит < 4096)
Province_State :: struct {
// --- Деньги и капитал (строго сохраняемые f64) ---
    m_circ:         f64,
    m_hoard:        f64,
    local_treasury: f64,
    k_tools:        f64,
    rng_state:      u64,

    // --- География, население, порядок, здоровье и война ---
    area_km2:       f32,
    population:     f32,
    land_cap:       f32,
    garrison:       f32,
    fort_integrity: f32, // 0..1 целостность стен (ломается в осадах и землетрясениях)
    unrest:         f32,
    crime:          f32,
    disease:        f32, // 0..1 уровень эпидемий/мора
    coin_trust:     f32,
    control:        f32,
    devastation:    f32,
    separatism:     f32,
    supply_ratio:   f32,
    w_real_local:   f32,
    rebel_pressure: f32,
    war_support:    f32,
    repression_cur: f32,
    center_proj:    f32,
    value_score:    f32,
    flags:          bit_set[Province_Flag; u32],

    // --- Ресурсы, двухслойное истощение (5% верх / глубокая добыча) и цены ---
    res_potential:  [GOODS_COUNT]f32,
    res_total_cap:  [GOODS_COUNT]f32, // огромный резерв под площадь провинции
    res_extracted:  [GOODS_COUNT]f32, // выработано с начала времён (откатывается редкими землетрясениями)
    stock:          [GOODS_COUNT]f32,
    price:          [GOODS_COUNT]f32,
    prod_base:      [GOODS_COUNT]f32,
    prod_last:      [GOODS_COUNT]f32,
    cons_last:      [GOODS_COUNT]f32,

    // --- Политический запрос региона снизу вверх ---
    policy_wish:    [POLICY_AXES]f32,

    // --- Социальные страты ---
    strata:         [STRATA_COUNT]Stratum_State,

    // --- Векторные описания прогресса, религии/культуры и проводимости (8.8 fixed) ---
    id:               u16,
    region_id:        u16,
    owner_state_id:   u16,
    occupier_id:      i16,
    culture_id:       u16,
    minority_culture: u16,
    religion_id:      u16,
    minority_rel:     u16,
    minority_share:   f32, // 0..0.5 доля меньшинств (для расколов/миграции)
    religious_zeal:   f32,

    dev_level:        u16,
    tech_progress:    u16,
    magic_progress:   u16,
    literacy:         u16,
    censorship:       u16,
    signal_speed:     u16,
    signal_fidelity:  u16,

    infra:            [INFRA_KINDS]u16,
    res_discovered:   [GOODS_COUNT]u16,

    news_alert_ticks: u8, // >0, если в регион дошла свежая волна News_Wheel
    biome:            Biome_Kind,
    _reserved:        [2]u8,
}

#assert(size_of(Province_State) < 4096)

Edge_Kind :: enum u8 {
    Land,
    Mountain_Pass,
    Sea_Lane,
    Magic_Relay,
}

Province_Edge :: struct {
    u, v:      u16,
    dist_km:   f32,
    base_cap:  f32,
    integrity: f32,
    kind:      Edge_Kind,
    active:    bool,
}

News_Hop :: struct {
    news_slot:     u16,
    target_prov:   u16,
    perceived_mag: i16,
    reliability:   u8,
    via_magic:     bool,
}

News_Event :: struct {
    active:      bool,
    kind:        News_Kind,
    origin_prov: u16,
    origin_stat: u16,
    true_mag:    i16,
    start_tick:  u32,
    best_rel:    []u8,
}

News_Wheel :: struct {
    cur_tick: u32,
    events:   [MAX_ACTIVE_NEWS]News_Event,
    buckets:  [NEWS_WHEEL_SLOTS][dynamic]News_Hop,
}

Country_Aggregate :: struct {
    alive_provs:     int,
    capital_prov:    u16,
    population:      f64,
    land_cap:        f64,
    garrison:        f64,
    gdp_nominal:     f64,
    m_circ:          f64,
    m_hoard:         f64,
    local_treasury:  f64,
    remitted_to_cent:f64,
    mean_unrest:     f64,
    mean_crime:      f64,
    mean_w_real:     f64,
    mean_trust:      f64,
    mean_tech:       f64,
    mean_magic:      f64,
    mana_avg:        f64,
    rebel_pressure:  f64,
    policy_wish:     [POLICY_AXES]f64,
    estate_shares:   [STRATA_COUNT]f64,
}

Province_World :: struct {
    states:       []Province_State,
    envs:         []Env_Input,
    ext_in:       []Prov_External_Input,
    ext_out:      []Prov_External_Output,
    edges:        [dynamic]Province_Edge,
    adj:          [][dynamic]u32,
    news:         News_Wheel,

    directives:   [MAX_STATES]State_Directives,
    state_alive:  [MAX_STATES]bool,
    diplo:        [MAX_STATES][MAX_STATES]i8,

    m_initial:    f64,
    total_minted: f64,
    total_burned: f64,
    inv_repairs:  int,
}