package persona

MAX_STATES         :: 96
ESTATE_COUNT       :: 7
POLICY_AXES        :: 5
EXP_COUNT          :: 5
MAX_ACTOR_LINKS    :: 16
MAX_HOLDINGS       :: 4
MAX_COUNTRY_EVENTS :: 8

ACTOR_DEAD  :: u8(0)
ACTOR_ALIVE :: u8(1)
ACTOR_DYING :: u8(2) // мёртв в параллельном шаге, ожидает раздела наследства в flush

Exp_Kind :: enum u8 {
    Admin,    // управление, фискал, эффективность распилов
    Military, // командование, опора на армию и гарнизоны
    Commerce, // торговля, межгос. инвестиции, бегство капитала
    Intrigue, // тайная полиция, заговоры, шантаж, чистки
    Arcane,   // магическое мастерство и долголетие
}

Institutional_Mode :: enum u8 {
    Normal,
    Kleptocracy,
    Totalitarian,
}

Inheritance_Law :: enum u8 {
    Primogeniture, // 85% основному наследнику/родичу, 15% в местное обращение
    Gavelkind,     // 75% делится поровну между живыми родичами/династией, 25% в местное обращение
    Crown_Escheat, // 50% в казну короны, 35% родичам (если есть, иначе +20% казне), остаток в обращение
    Guild_Trust,   // 45% сословному/гильдейскому кругу, 30% родичам, 25% в обращение
}

Agenda_Kind :: enum u8 {
    Preserve_Status,  // удержание власти и баланса
    Usurp_Throne,     // прицел на трон / реванш
    Accumulate_Trade, // расширение межгосударственного капитала
    Reform_Realm,     // мирное давление на смену Decision_Rule / законов
    Zeal_Crusade,     // идеологическая экспансия и давление на умы
    Arcane_Ascension, // накопление магии, долголетие и поиск могущества
    Separatist_Dream, // выведение региона из-под центра
}

Trait_Flag :: enum u64 {
    Outlier_Genius,
    War_Hero,
    Kinslayer,
    Oathbreaker,
    Exiled,
    Debt_Ridden,
    Patron_Builder,
    Immortal_Seeker,
    Heretic,
    Ruthless,
}
Trait_Flags :: bit_set[Trait_Flag; u64]

// Межгосударственный актив барыг и олигархов (100% входит в закон сохранения денег!)
Holding :: struct {
    country_id: u16,
    prov_id:    u16,
    amount:     f64,
}

Persona :: struct {
    id:                   u32,
    gen:                  u16,
    state_id:             u16,
    home_prov_id:         u16,
    patron_country:       u16,

    dynasty_id:           u16,
    culture_id:           u16,
    religion_id:          u16,
    species_id:           u8,
    _pad_id:              u8,

    liege:                Actor_Ref,
    plot_leader:          Actor_Ref,

    own_power:            f32,
    subtree_power:        f32,
    prestige:             f32, // слава/авторитет (0..255+)
    infamy:               f32, // тирания/вероломство (отпугивает союзников)
    wealth:               f64, // ликвидный личный капитал
    holdings:             [MAX_HOLDINGS]Holding, // капитал, размазанный по межгос. региону

    estate:               Estate_Kind,
    role:                 Actor_Role,
    agenda:               Agenda_Kind,
    age:                  u8,
    max_lifespan:         u8,  // базовый потолок жизни (зависит от species и Arcane)
    health:               u8,

    loyalty_to_liege:     i8,
    loyalty_to_sovereign: i8,
    ambition:             u8,
    intrigue:             u8,
    honor:                u8,
    competence:           u8,
    charisma:             u8,  // 0..255: харизма и популяризация масс
    corrupt_lvl:          u8,  // 0..255: >= 110 = активный клептократ
    fear:                 u8,
    risk_appetite:        u8,  // 0..255: осторожный <-> безрассудный
    alive:                u8,  // 0=dead, 1=alive, 2=dying(pending estate settlement)

    on_council:           bool,
    is_plotting:          bool,
    exp:                  [EXP_COUNT]u8,
    personal_bias:        [POLICY_AXES]i8,
    traits:               Trait_Flags,

    links:                [MAX_ACTOR_LINKS]Actor_Link,
}

Cross_Action_Kind :: enum u8 {
    Spawn_Replacement,
    Ascend_Actor,       // восходящий поток (без печати денег из воздуха!)
    Demote_Actor,       // нисходящий поток (маргинализация с честным возвратом капитала)
    Settle_Death_Estate,// безопасная посмертная реализация наследства и активов в 1 поток
    Flee_To_Country,    // бегство олигарха/таланта (с учётом имеющихся зарубежных активов)
    Embezzle_Treasury,  // распил казны в личный wealth
    Purge_Confiscate,   // тоталитарная чистка и конфискация
    Deploy_Holding,     // размещение капитала барыги/олигарха в соседнем регионе
    Repatriate_Holding, // возврат капитала из гниющей/враждебной страны
    Seize_Holding,      // конфискация чужих зарубежных активов во время войны/тоталитаризма
    Invest_Province,    // вливание капитала в развитие своей провинции
    Bribe_Transfer,     // подкуп / покупка лояльности / вербовка агента
    Assassinate_Actor,  // внутреннее или внешнее политическое убийство
}

Cross_Action :: struct {
    kind:       Cross_Action_Kind,
    actor:      Actor_Ref,
    target:     Actor_Ref,
    country_id: u16,
    prov_id:    u16,
    amount:     f64,
    packed_u32: u32,
}

Country_Appeal :: struct {
    alive:        bool,
    capital_prov: u16,
    appeal_score: f32,
    rot_index:    f32,
}

Prov_Actor_View :: struct {
    owner_state: u16,
    region_id:   u16, // опционально (0 = фоллбэк на межстрановую привлекательность)
    culture_id:  u16,
    religion_id: u16,
    power_score: f32,
    value_score: f32, // ценность региона (ВВП + ресурсы + развитие)
    repression:  f32, // уровень репрессий центра против региона
    center_proj: f32, // проекция силы центра (0.05..1.0)
    unrest:      f32,
    dev_level:   f32,
    policy_wish: [POLICY_AXES]f32,
    news_alert:  bool,
    is_capital:  bool,
}

Country_To_Persona :: struct {
    alive:            bool,
    gov_type:         Gov_Kind,
    mode:             Institutional_Mode,
    decision_rule:    Decision_Rule,
    inheritance_law:  Inheritance_Law, // закон о наследстве (по умолчанию Primogeniture)
    at_war:           bool,
    has_war_enemy:    bool,
    war_enemy_state:  u16,
    region_id:        u16, // макрорегион страны (0 = фоллбэк)
    primary_culture:  u16,
    primary_religion: u16,
    current_policy:   [POLICY_AXES]f32,
    legitimacy:       f32,
    psi:              f32,
    rot_index:        f32, // 0..1: индекс гниения государства
    mean_w_real:      f32,
    mean_unrest:      f32,
    treasury:         f64,
    price_level:      f64,
    pop_total:        f64,
    klepto_ratio:     f32,
}

Persona_Event_Kind :: enum u8 {
    None,
    Coup_Success,
    Coup_Failed,
    Viceroy_Revolt,
    Sovereign_Killed,
    Sovereign_Died,
    Totalitarian_Takeover,
    Oligarch_Fled,
    Constitutional_Reform,
    Foreign_Asset_Seized,
    Province_Invested,
}

Persona_Event :: struct {
    kind:        Persona_Event_Kind,
    origin_prov: u16,
    dest_state:  u16,
    actor:       Actor_Ref,
    amount:      f64,
}

Persona_To_Country :: struct {
    policy_target:     [POLICY_AXES]f32,
    estate_power:      [ESTATE_COUNT]f32,
    estate_grievance:  [ESTATE_COUNT]f32,
    ruler_competence:  f32,
    military_command:  f32, // вклад полководцев и Military exp
    arcane_power:      f32, // вклад магов и Arcane exp
    winning_coalition: f32,
    klepto_ratio:      f32,
    treasury_delta:    f64,

    last_event:        Persona_Event_Kind,
    event_origin_prov: u16,
    dest_country_id:   u16,
    suggested_gov:     Gov_Kind,
    suggested_mode:    Institutional_Mode,
    suggested_rule:    Decision_Rule,
    mode_changed:      bool,
    rule_changed:      bool,
    regime_backlash:   f32,
    rebel_leader:      Actor_Ref,

    // Полный буфер событий страны за тик (чтобы события не затирали друг друга)
    events:            [MAX_COUNTRY_EVENTS]Persona_Event,
    event_count:       u8,
}

Persona_World :: struct {
    actors:              [dynamic]Persona,
    free_slots:          [dynamic]u16,
    next_id:             u32,
    next_dynasty_id:     u16,

    countries:           [MAX_STATES]Country_Scale_State,
    appeals:             [MAX_STATES]Country_Appeal,

    roster_buf:          [dynamic]u16,
    state_offset:        [MAX_STATES]int,
    state_count:         [MAX_STATES]int,

    // Предрасчитанные в 1 поток торговые хабы и среднее развитие стран (для O(1) гонки-безопасного чтения)
    trade_hub_prov:      [MAX_STATES]u16,
    country_mean_dev:    [MAX_STATES]f32,
    country_prov_count:  [MAX_STATES]int,

    cross_queues:        [MAX_STATES][dynamic]Cross_Action,
    money_to_prov_circ:  []f64,
    treasury_delta_out:  [MAX_STATES]f64,
    minted_wealth_total: f64, // аудит стартовой эмиссии (init_country)

    prov_views:          []Prov_Actor_View,
    inputs:              [MAX_STATES]Country_To_Persona,
    outputs:             [MAX_STATES]Persona_To_Country,
}

Actor_Ref :: struct {
    idx: u16,
    gen: u16,
}

INVALID_ACTOR :: Actor_Ref{0xFFFF, 0}

Estate_Kind :: enum u8 {
    Crown_Admin,
    High_Nobility,
    Clergy,
    Merchants,
    Military,
    Peasantry,
    Mages,
}

Actor_Role :: enum u8 {
    Governor,
    Viceroy,
    Minister,
    General,
    Archmage,
    High_Priest,
    Guildmaster,
    Heir,
    Sovereign,
    Pretender,
}

Link_Flag :: enum u8 {
    Kin,            // родство / брак (не вытесняется)
    Feud,           // кровная вражда (не вытесняется)
    Ally,
    Rival,
    Blackmail,
    Foreign_Patron, // тайный покровитель из другой страны
}
Link_Flags :: bit_set[Link_Flag; u8]

Actor_Link :: struct {
    target:   Actor_Ref,
    opinion:  i8,
    flags:    Link_Flags,
    strength: u8,
    _pad:     u8,
}

Policy_Axis :: enum u8 {
    Tax_Extraction,
    Military_Budget,
    Mage_Autonomy,
    Trade_Tariffs,
    Enforcement,
}

Decision_Rule :: enum u8 {
    Monarch_Unilateral,
    Weighted_Median,
    Veto_Players,
    Council_Majority,
}

Gov_Kind :: enum u8 {
    Absolute_Monarchy,
    Feudal_Monarchy,
    Noble_Oligarchy,
    Merchant_Republic,
    Theocracy,
    Magocracy,
    Military_Junta,
}

Country_Scale_State :: struct {
    sovereign: Actor_Ref,
    heir:      Actor_Ref,
    rng_state: u64,
    active:    bool,
}