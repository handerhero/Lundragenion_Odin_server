package country

import "base:runtime"
import "core:math"
import geo "../geo"

ECON_EPS               :: 1e-9
LOOT_TREASURY_FRACTION :: 0.02
MAX_DEBT_TRANCHES      :: 6
MAX_INTEL_ALERTS       :: 8

Institutional_Mode :: enum u8 {
    Normal,
    Kleptocracy,
    Totalitarian,
}

Estate :: enum u8 {
    Crown,
    High_Nobility,
    Clergy,
    Merchants,
    Military,
    Peasantry,
    Mages,
}
ESTATE_COUNT :: 7
Estate_Mask  :: bit_set[Estate; u8]

Ministry_Kind :: enum u8 {
    Fiscal,
    War,
    Commerce,
    Arcane,
    Faith,
}
MINISTRY_COUNT :: 5

Decision_Rule :: enum u8 {
    Monarch_Unilateral,
    Weighted_Median,
    Veto_Players,
    Council_Majority,
}

Institutional_Status :: enum u8 {
    Full,
    Contested,
    None,
}

Policy_Axis :: enum u8 {
    Tax_Extraction,
    Military_Budget,
    Mage_Autonomy,
    Trade_Tariffs,
    Enforcement,
}
POLICY_AXIS_COUNT :: 5

Inheritance_Law :: enum u8 {
    Primogeniture,
    Gavelkind,
    Crown_Escheat,
    Guild_Trust,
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

Estate_Dynamic :: struct {
    power_share:  f32,
    satisfaction: f32,
    grievance:    f32,
    mobilization: f32,
}

// Теневой аппарат ведомства (агрегат клерков/интендантов за пределами топ 1:100k)
Ministry_Shadow :: struct {
    staff_weight:       f32, // ненулевой вклад ведомства в согласование бюджета
    institutional_bias: f32, // сдвиг позиции (-1..+1)
    sabotage_drag:      f32, // торможение исполнения при невыплатах/коррупции (0..1)
}

Budget_Phase :: enum u8 {
    Idle,
    Convening, // сбор делегатов в конкретное место (assembly_prov)
    Voting,    // процедура торга и согласования
    Enacted,
    Deadlock,
}

Budget_Session :: struct {
    phase:               Budget_Phase,
    assembly_prov:       u16,
    days_until_next:     u16,
    phase_days_left:     u16,
    emergency_requested: bool,
    tax_auth_mult:       f32, // 0.6..1.35: санкционированная налоговая база
    mil_auth_mult:       f32, // 0.5..1.40: санкционированный военный бюджет
    last_support_ratio:  f32,
    concession_pressure: f32,
}

Debt_Tranche :: struct {
    active:          bool,
    lender_estate:   Estate,
    lender_state:    u16, // 0xFFFF = внутренний долг сословию/олигархам
    principal:       f64,
    interest_rate:   f32, // дневная/циклическая ставка
    days_remaining:  u16,
}

War_Prep_Phase :: enum u8 {
    None,
    Secret_Prep,    // кулуарная подготовка с узким кругом
    Council_Debate, // открытое согласование с верхами
    Mobilizing,     // сбор войск и обозов
    Ready,          // готовность к объявлению войны
    Aborted,
}

// Согласование подготовки к войне в верхах + риск утечки и обида обойдённых
War_Prep_Session :: struct {
    phase:             War_Prep_Phase,
    target_state:      u16,
    is_holy_war:       bool,
    secret_mode:       bool,
    days_elapsed:      u16,
    days_required:     u16,
    consulted_mask:    Estate_Mask, // с кем согласовывали войну
    approved_mask:     Estate_Mask, // кто поддержал
    approval_weight:   f32,
    secrecy:           f32,         // 0..1: падает при широком круге, коррупции и шпионаже
    leaked_to_target:  bool,
    leaked_internally: bool,
    snub_applied:      bool,        // применена ли обида обойдённых сословий
}

Espionage_State :: struct {
    spy_offense:   f32, // способность вскрывать чужие приготовления
    counter_intel: f32, // защита своих тайн
    infiltration:  f32, // степень проникновения чужих сетей (от Foreign_Patron / коррупции)
}

Intel_Alert :: struct {
    source_state: u16,
    target_state: u16,
    confidence:   f32,
    day_detected: int,
}

// Опосредованные бонусы/штрафы от Бога-покровителя религии (передаются из package religion/engine)
Deity_Indirect_Effect :: struct {
    patron_deity_id:  u16,
    divine_favor:     f32, // -1..+1 (от благоволения до гнева бога)
    weather_nudge:    f32, // мягкий уклон погоды/урожая
    holy_war_zeal:    f32, // снижение религиозной усталости и буст духа
    mana_tide_bias:   f32, // сдвиг фона маны
    heresy_pressure:  f32, // просачивание пророков при гневе бога
}

State_Apparatus :: struct {
    gov_type:            geo.Government_Type,
    decision_rule:       Decision_Rule,
    inheritance_law:     Inheritance_Law,
    inst_legit:          Institutional_Status,
    op_legit:            f32,

    estates:             [Estate]Estate_Dynamic,
    estate_war_fatigue:  [Estate]f32, // дифференцированная усталость от войны!
    policy:              [Policy_Axis]f32,
    mode:                Institutional_Mode,

    monetization:        f32,
    tech_era:            f32,
    winning_coalition_W: f32,

    arcane_inst:         f32,
    elites_pop:          f64,
    elite_overprod:      f64,
    psi:                 f64,
    last_w_real:         f64,
    regime_cooldown:     f32,

    credit_trust:        f32,
    default_cooldown:    f32,
    event_cooldowns:     [4]f32, // 0=голод, 1=кризис элит, 2=магия, 3=расцвет

    bureaucracy_eff:     f32,
    corruption:          f32,
    apparatus_upkeep:    f32,
    salary_deficit:      f32,
    fiscal_health:       f32,
    admin_strain:        f32, // перегрузка территории относительно пропускной способности

    ministries:          [Ministry_Kind]Ministry_Shadow,
    budget:              Budget_Session,
    debts:               [MAX_DEBT_TRANCHES]Debt_Tranche,
    war_prep:            War_Prep_Session,
    espionage:           Espionage_State,
}

REGIME_WINNING_W := [geo.GOV_TYPE_COUNT]f32{
    0.16, // Absolute_Monarchy
    0.35, // Feudal_Monarchy
    0.42, // Noble_Oligarchy
    0.65, // Merchant_Republic
    0.28, // Theocracy
    0.20, // Magocracy
    0.12, // Military_Junta
}

RAW_REGIME_AFFINITY := [geo.GOV_TYPE_COUNT][ESTATE_COUNT]f32{
    {1.00, 0.20, 0.12, 0.08, 0.22, 0.00, 0.04}, // Absolute_Monarchy
    {0.52, 0.85, 0.25, 0.10, 0.18, 0.04, 0.04}, // Feudal_Monarchy
    {0.10, 1.00, 0.15, 0.35, 0.15, 0.00, 0.04}, // Noble_Oligarchy
    {0.04, 0.12, 0.04, 1.00, 0.08, 0.35, 0.08}, // Merchant_Republic
    {0.12, 0.12, 1.00, 0.04, 0.16, 0.10, 0.00}, // Theocracy
    {0.06, 0.06, 0.00, 0.10, 0.12, 0.00, 1.00}, // Magocracy
    {0.10, 0.12, 0.04, 0.04, 1.00, 0.00, 0.06}, // Military_Junta
}

// Институциональная доля каждого сословия в праве согласования войны (сумма = 1.0)
REGIME_WAR_AUTH_SHARE := [geo.GOV_TYPE_COUNT][ESTATE_COUNT]f32{
    {0.55, 0.15, 0.05, 0.03, 0.20, 0.00, 0.02}, // Absolute_Monarchy
    {0.28, 0.45, 0.12, 0.03, 0.10, 0.00, 0.02}, // Feudal_Monarchy
    {0.05, 0.60, 0.05, 0.15, 0.12, 0.00, 0.03}, // Noble_Oligarchy
    {0.03, 0.12, 0.00, 0.55, 0.10, 0.15, 0.05}, // Merchant_Republic
    {0.10, 0.12, 0.58, 0.00, 0.16, 0.04, 0.00}, // Theocracy
    {0.10, 0.06, 0.00, 0.08, 0.14, 0.00, 0.62}, // Magocracy
    {0.14, 0.08, 0.00, 0.05, 0.68, 0.00, 0.05}, // Military_Junta
}

NORM_REGIME_AFFINITY: [geo.GOV_TYPE_COUNT][ESTATE_COUNT]f32

@(init)
init_norm_regime_affinity :: proc "contextless" () {
    for r in 0 ..< geo.GOV_TYPE_COUNT {
        sq := f32(0.0)
        for e in 0 ..< ESTATE_COUNT do sq += RAW_REGIME_AFFINITY[r][e] * RAW_REGIME_AFFINITY[r][e]
        inv := 1.0 / math.sqrt(max(f32(1e-6), sq))
        for e in 0 ..< ESTATE_COUNT {
            NORM_REGIME_AFFINITY[r][e] = RAW_REGIME_AFFINITY[r][e] * inv
        }
    }
}

Country_Event :: struct {
    day: int,
    msg: string,
}

// --- Контракты обмена (Data-слой связи с province / persona / army / religion) ---

Country_Province_Input :: struct {
    alive_provs:     int,
    capital_prov:    u16,
    population:      f64,
    land_cap:        f64,
    garrison:        f64,
    gdp_nominal:     f64,
    m_circ:          f64,
    m_hoard:         f64,
    local_treasury:  f64,
    mean_unrest:     f64,
    mean_crime:      f64,
    mean_w_real:     f64,
    mean_trust:      f64,
    mean_tech:       f64,
    mean_magic:      f64,
    rebel_pressure:  f64,
    mana_avg:        f64,
    trade_vol_day:   f64,
    policy_wish:     [POLICY_AXIS_COUNT]f64,
    estate_shares:   [ESTATE_COUNT]f64,

    // Потери и нагрузка от войн/армий по сословиям (опционально из package army)
    war_casualties:  [ESTATE_COUNT]f64,
    army_upkeep_req: f64,
}

Country_Persona_Input :: struct {
    has_court:         bool,
    policy_target:     [POLICY_AXIS_COUNT]f32,
    estate_power:      [ESTATE_COUNT]f32,
    estate_grievance:  [ESTATE_COUNT]f32,
    ruler_competence:  f32,
    military_command:  f32, // из persona (0 = не задано)
    arcane_power:      f32,
    winning_coalition: f32,
    klepto_ratio:      f32,
    court_intrigue:    f32, // 0..1: уровень интриг/контрразведки двора
    foreign_patron_fr: f32, // 0..1: доля купленных чужими державами советников
    attendance_ratio:  [ESTATE_COUNT]f32, // 0..1: сколько акторов физически доехало на сбор (если 0 -> фоллбэк на 1.0)
    treasury_delta:    f64,

    last_event:        Persona_Event_Kind,
    suggested_gov:     geo.Government_Type,
    suggested_mode:    Institutional_Mode,
    suggested_rule:    Decision_Rule,
    mode_changed:      bool,
    rule_changed:      bool,
    regime_backlash:   f32,
}

Country_Step_Output :: struct {
    gdp_day:              f64,
    tax_remitted_to_cent: f64, // изъятие из prov.local_treasury в treasury[s]
    money_to_provs_circ:  f64, // зарплаты аппарата + армия + проценты + раздачи -> в prov.m_circ
    mil_budget_paid:      f64, // сколько реально пошло на содержание армий/гарнизонов
    relief_spent:         f64, // сколько потрачено на смягчение голода/бунтов
    censorship_lvl:       u16, // 8.8 fixed-point для province
    center_proj_base:     f32, // базовая проекция силы центра (0.1..1.0) для провинций
    appeal_score:         f32, // интегральная привлекательность страны для элит и капитала
    rot_index:            f32,
    regime_changed:       bool,
    mode:                 Institutional_Mode,

    // Выходы согласования войны и обид обойдённых элит (для persona и army/diplomacy)
    war_prep_ready:       bool,
    war_prep_target:      u16,
    war_snub_grievance:   [ESTATE_COUNT]f32,
}

Country_World :: struct {
    state_alive:        [geo.MAX_STATES]bool,
    state_meta:         [geo.MAX_STATES]geo.State_Meta,
    state_color:        [geo.MAX_STATES][3]u8,
    state_serial:       int,

    apparatus:          [geo.MAX_STATES]State_Apparatus,

    // Суверенные финансы, метрики силы и внешние параметры
    treasury:           [geo.MAX_STATES]f64,
    coin_purity:        [geo.MAX_STATES]f64,
    crisis_score:       [geo.MAX_STATES]f64,
    power_score:        [geo.MAX_STATES]f64,
    aggression_bias:    [geo.MAX_STATES]f64,
    trade_focus:        [geo.MAX_STATES]f64,
    archmages:          [geo.MAX_STATES]f64,
    last_mil_pay_ratio: [geo.MAX_STATES]f64,
    trade_vol_state:    [geo.MAX_STATES]f64,

    // Климат и опосредованное божественное влияние
    lat:                [geo.MAX_STATES]f64,
    lon:                [geo.MAX_STATES]f64,
    base_temp_c:        [geo.MAX_STATES]f64,
    weather_anom:       [geo.MAX_STATES]f64,
    weather_temp:       [geo.MAX_STATES]f64,
    weather_rain:       [geo.MAX_STATES]f64,
    deity_in:           [geo.MAX_STATES]Deity_Indirect_Effect,

    // Контрактные буферы входа/выхода
    prov_in:            [geo.MAX_STATES]Country_Province_Input,
    pers_in:            [geo.MAX_STATES]Country_Persona_Input,
    step_out:           [geo.MAX_STATES]Country_Step_Output,
    at_war:             [geo.MAX_STATES]bool,
    is_holy_war:        [geo.MAX_STATES]bool,
    war_intensity:      [geo.MAX_STATES]f64,

    // Шпионские предупреждения о чужих военных приготовлениях
    intel_alerts:       [geo.MAX_STATES][MAX_INTEL_ALERTS]Intel_Alert,
    intel_alert_count:  [geo.MAX_STATES]u8,

    // Глобальный монетарный учёт и отладка
    base_CPI:           f64,
    price_level:        f64,
    tax_scale:          f64,
    total_minted:       f64,
    total_burned:       f64,
    m_initial:          f64,
    cur_day:            int,
    inv_repairs:        int,

    // Потокобезопасные события и ГСЧ по государствам
    events:             [dynamic]Country_Event,
    state_events:       [geo.MAX_STATES][dynamic]Country_Event,
    state_rng_state:    [geo.MAX_STATES]runtime.Default_Random_State,
    state_rng:          [geo.MAX_STATES]runtime.Random_Generator,
    rot_index:          [geo.MAX_STATES]f32,
}