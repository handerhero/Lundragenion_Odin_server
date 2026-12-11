package currency

import "base:runtime"
import geo "../geo"

MAX_CURRENCIES :: geo.MAX_STATES
MAX_PROV_SLOTS :: 4 // слот 0 = суверенная валюта владельца провинции; 1..3 = ходовые чужие валюты

Monetary_Regime :: enum u8 {
    Metallic_Coin, // полноценная металлическая монета (ограничена рудниками)
    Debased_Coin,  // порченая монета (включён закон Грешема и рыночный дисконт)
    Banking_Notes, // дробное резервирование, векселя и кредит (усиливается магией в Магократии!)
    Fiat_Managed,  // фиат (требует высокой плотности населения, тех-эры, бюрократии и доверия)
}

Currency_Event_Kind :: enum u8 {
    None,
    Regime_Changed,
    Bank_Run,
    Currency_Crisis,
    Hyperinflation,
    Currency_Stabilized,
}

Currency_Slot :: struct {
    currency_id: u16,
    _pad:        u16,
    circ:        f64, // в активном обращении
    hoard:       f64, // в кубышках / банковских депозитах
}

// Кошелёк провинции: до 4 валют в одновременном обороте + физические слитки
Prov_Wallet :: struct {
    owner_state:         u16,
    primary_curr:        u16,
    slots:               [MAX_PROV_SLOTS]Currency_Slot,
    bullion:             f64, // физический запас золота/серебра (якорь мира)
    local_treasury_curr: u16,
    local_treasury_amt:  f64,

    // Расчётные показатели за день
    effective_liquidity: f64, // суммарная покупательная способность в мировом золотом эквиваленте
    dollarization:       f32, // 0..1: доля ликвидности, ушедшая в чужие валюты и слитки
}

Currency_Def :: struct {
    id:               u16,
    issuer_state:     u16,
    alive:            bool,
    regime:           Monetary_Regime,

    purity:           f32, // 0.1..1.0: металлическое содержание (для монет)
    fx_rate:          f32, // плавающий курс к базовому эталону ценности (1.0 = эталон)
    prev_fx_rate:     f32,
    inflation_rate:   f32, // скорость обесценивания курса

    reserve_ratio:    f32, // покрытие резервами
    bank_health:      f32, // 0..1: устойчивость банковской системы
    mana_vault_bonus: f32, // 0..0.30: усиление банкинга кристаллами маны и арканой в Магократии!

    credit_supply:    f64, // созданные банками кредитные деньги в обороте
    trade_net_flow:   f64, // сальдо внешней торговли в этой валюте за шаг
    foreign_demand:   f64, // сколько чужих провинций/олигархов держат эту валюту

    // Клиринговый резерв менял и центробанка (для 0.0 cons_err при обмене!)
    fx_pool_reserve:  f64,

    // Повалютный аудит закона сохранения
    m_initial:        f64,
    total_minted:     f64,
    total_burned:     f64,
    total_credit_net: f64,
}

FX_Order_Kind :: enum u8 {
    Prov_Flight_Swap, // бегство населения/купцов провинции из слабой валюты в твёрдую
    Actor_Convert,    // конвертация капитала олигарха/персоны
    Treasury_Swap,    // обмен валюты казной государства
}

FX_Order :: struct {
    kind:        FX_Order_Kind,
    from_curr:   u16,
    to_curr:     u16,
    prov_id:     u16,
    actor_idx:   u16,
    actor_gen:   u16,
    amount_from: f64,
}

Currency_State_Input :: struct {
    alive:               bool,
    gov_type:            geo.Government_Type,
    is_totalitarian:     bool,
    tech_era:            f32,
    pop_total:           f64,
    area_km2_total:      f64,
    gdp_real:            f64,
    bureaucracy_eff:     f32,
    credit_trust:        f32,
    op_legit:            f32,
    at_war:              bool,
    merchants_share:     f32,
    mana_crystal_avail:  f32, // средние запасы кристаллов маны на душу (для банкинга Магократии)
    arcane_inst:         f32,
    purity_target:       f32, // проба от country
    fiscal_stress:       f32,
    treasury_amt:        f64, // казна страны (в её суверенной валюте)
}

Currency_State_Output :: struct {
    regime:             Monetary_Regime,
    fx_rate:            f32,
    inflation_rate:     f32,
    bank_health:        f32,
    credit_delta:       f64, // >0 кредит создан в экономику, <0 сгорел при панике
    dollarization_avg:  f32,
    currency_stress:    f32,
    last_event:         Currency_Event_Kind,
}

Currency_Event :: struct {
    day:      int,
    curr_id:  u16,
    kind:     Currency_Event_Kind,
    fx_rate:  f32,
    amount:   f64,
}

Currency_World :: struct {
    cur_day:     int,
    currencies:  [MAX_CURRENCIES]Currency_Def,
    num_provs:   int,
    wallets:     []Prov_Wallet,

    state_in:    [MAX_CURRENCIES]Currency_State_Input,
    state_out:   [MAX_CURRENCIES]Currency_State_Output,

    // Потокобезопасные очереди заявок на обмен валют по странам (сливаются в 1 поток)
    fx_queues:   [MAX_CURRENCIES][dynamic]FX_Order,

    // Агрегаты за шаг (собираются в pre_step)
    tmp_supply:  [MAX_CURRENCIES]f64,
    tmp_hoard:   [MAX_CURRENCIES]f64,
    tmp_foreign: [MAX_CURRENCIES]f64,
    tmp_bullion: [MAX_CURRENCIES]f64,

    // Ошибки сохранения на каждую валюту и суммарно
    cons_err_per_curr: [MAX_CURRENCIES]f64,
    max_cons_err:      f64,

    state_rng_state: [MAX_CURRENCIES]runtime.Default_Random_State,
    state_rng:       [MAX_CURRENCIES]runtime.Random_Generator,
    events:          [dynamic]Currency_Event,
}