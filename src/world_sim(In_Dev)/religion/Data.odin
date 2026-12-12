package religion

import "base:runtime"
import geo "../geo"

MAX_DEITIES    :: 32
MAX_RELIGIONS  :: 64
MAX_REL_EVENTS :: 64

Deity_Domain :: enum u8 {
    War,
    Harvest_Nature,
    Trade_Wealth,
    Arcane_Mystery,
    Law_Order,
    Death_Plague,
    Sun_Light,
    Forge_Craft,
}
Domain_Mask :: bit_set[Deity_Domain; u16]

Deity_Temperament :: enum u8 {
    Jealous,  // требует монополии, толкает к нетерпимости и крестовым походам
    Merciful, // смягчает голод/бунт, прощает ошибки
    Wrathful, // остро реагирует на клятвопреступление, ересь и грабёж храмов
    Detached, // равнодушен к бытовой морали, ценит ритуалы, знание и жертвы
}

Magic_Doctrine :: enum u8 {
    Sanctified, // магия считается даром Бога (поддержка магов)
    Tolerated,  // нейтральное отношение
    Regulated,  // разрешена только под надзором клира
    Anathema,   // магия — грех и ересь (охота на ведьм, бегство магов)
}

Deity :: struct {
    id:             u16,
    alive:          bool,
    domains:        Domain_Mask,
    temperament:    Deity_Temperament,

    divine_power:   f32, // накопленная метафизическая сила (0..10+)
    believer_pop:   f64, // суммарная паства по миру
    ritual_inflow:  f64, // вклад от десятины, храмов и жертв/потерь за тик
    jealousy_level: f32, // 0..1: сила отторжения конкурирующих культов
}

Religion_Def :: struct {
    id:            u16,
    alive:         bool,
    is_heresy:     bool,
    parent_rel_id: u16,
    patron_deity:  u16,

    magic_stance:  Magic_Doctrine,
    orthodoxy:     f32, // 0..1: строгость догмы (выше -> устойчивее, но выше риск раскола при гниении)
    zeal:          f32, // 0..1: миссионерский напор и фанатизм
    syncretism:    f32, // 0..1: терпимость к меньшинствам
    clergy_greed:  f32, // 0..1: склонность клира к политическим амбициям
}

// Вход по государству (заполняется в engine из country / persona)
Religion_State_Input :: struct {
    alive:           bool,
    state_religion:  u16,
    gov_type:        geo.Government_Type,
    is_theocracy:    bool,
    is_totalitarian: bool,
    at_war:          bool,
    is_holy_war:     bool,
    rot_index:       f32, // из country
    clergy_power:    f32,
    clergy_grievance:f32,
    mage_autonomy:   f32,
    ruler_infamy:    f32, // из persona (клятвопреступление злит богов Law_Order/Wrathful!)
    war_casualties:  f64, // подпитка богов War / Death_Plague
    temple_funding:  f64, // вложения в храмы/духовенство
    tolerance_lvl:   f32, // 0..1: терпимость государства к меньшинствам
}

// Выход по государству (1:1 стыкуется с country.Deity_Indirect_Effect + триггеры для persona/army!)
Religion_State_Output :: struct {
    patron_deity_id:   u16,
    divine_favor:      f32, // -1..+1: от гнева Бога до благоволения
    weather_nudge:     f32, // -0.5..+0.5: уклон климата/урожая (Harvest/Sun/Wrath)
    holy_war_zeal:     f32, // 0..1: мораль и фанатизм в army/country
    mana_tide_bias:    f32, // -0.5..+0.5: сдвиг фона маны (Arcane/Death)
    trade_blessing:    f32, // 0..0.3: доверие к сделкам и кредиту (Trade_Wealth/Law)
    heresy_pressure:   f32, // 0..1: внутреннее брожение и удар по легитимности
    witch_hunt_drive:  f32, // 0..1: давление клира на изгнание/погромы магов
    prophet_spawn_prob:f32, // 0..0.2: шанс рождения пророка/ересиарха в persona
}

// Вход по провинции (из province)
Religion_Prov_Input :: struct {
    owner_state:    u16,
    main_rel:       u16,
    minority_rel:   u16,
    minority_share: f32,
    population:     f32,
    unrest:         f32,
    disease:        f32,
    devastation:    f32,
    magic_progress: f32,
}

// Выход по провинции (обратно в province)
Religion_Prov_Output :: struct {
    conversion_delta:   f32, // скорость ассимиляции minority_share к main_rel (или роста меньшинства)
    plague_nudge:       f32, // мягкий сдвиг риска болезни (Death_Plague при гневе/бедствиях)
    unrest_nudge:       f32, // религиозная напряжённость
    heresy_sparked:     bool,
    new_heresy_rel_id:  u16,
}

Religion_Event_Kind :: enum u8 {
    None,
    Deity_Wrath,
    Deity_Blessing,
    Schism_Erupted,
    Witch_Hunt_Wave,
    Prophet_Risen,
}

Religion_Event :: struct {
    day:      int,
    state_id: u16,
    prov_id:  u16,
    deity_id: u16,
    rel_id:   u16,
    kind:     Religion_Event_Kind,
}

Religion_World :: struct {
    cur_day:       int,
    deities:       [MAX_DEITIES]Deity,
    religions:     [MAX_RELIGIONS]Religion_Def,
    deity_count:   int,
    rel_count:     int,

    // Матрица благоволения Богов к государствам [state][deity] (строка state мутируется только своим потоком)
    state_favor:   [geo.MAX_STATES][MAX_DEITIES]f32,

    state_in:      [geo.MAX_STATES]Religion_State_Input,
    state_out:     [geo.MAX_STATES]Religion_State_Output,

    num_provs:     int,
    prov_in:       []Religion_Prov_Input,
    prov_out:      []Religion_Prov_Output,

    // Аккумуляторы паствы/ритуалов (обновляются в pre_step)
    tmp_deity_pop:  [MAX_DEITIES]f64,
    tmp_deity_rit:  [MAX_DEITIES]f64,

    // Потокобезопасные каналы событий
    state_rng_state: [geo.MAX_STATES]runtime.Default_Random_State,
    state_rng:       [geo.MAX_STATES]runtime.Random_Generator,
    state_events:    [geo.MAX_STATES][dynamic]Religion_Event,
    events:          [dynamic]Religion_Event,
}