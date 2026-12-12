package religion

import "base:runtime"
import "core:math/rand"
import geo "../geo"

religion_world_init :: proc(rw: ^Religion_World, num_provs: int, seed := u64(777)) {
    rw^ = {}
    rw.num_provs = num_provs
    rw.prov_in   = make([]Religion_Prov_Input, num_provs)
    rw.prov_out  = make([]Religion_Prov_Output, num_provs)
    rw.events    = make([dynamic]Religion_Event, 0, 64)

    for s in 0 ..< geo.MAX_STATES {
        rw.state_rng[s] = runtime.default_random_generator(&rw.state_rng_state[s])
        rand.reset(seed + u64(s + 1) * 31337, rw.state_rng[s])
        rw.state_events[s] = make([dynamic]Religion_Event, 0, 8)
        for d in 0 ..< MAX_DEITIES {
            rw.state_favor[s][d] = 0.15
        }
    }
}

religion_world_destroy :: proc(rw: ^Religion_World) {
    delete(rw.prov_in)
    delete(rw.prov_out)
    delete(rw.events)
    for s in 0 ..< geo.MAX_STATES {
        delete(rw.state_events[s])
    }
}

religion_create_deity :: proc(rw: ^Religion_World, domains: Domain_Mask, temp: Deity_Temperament, init_power := f32(2.0)) -> u16 {
    if rw.deity_count >= MAX_DEITIES do return 0
    id := u16(rw.deity_count)
    rw.deity_count += 1
    rw.deities[id] = Deity{
        id             = id,
        alive          = true,
        domains        = domains,
        temperament    = temp,
        divine_power   = init_power,
        jealousy_level = 0.85 if temp == .Jealous else (0.55 if temp == .Wrathful else 0.20),
    }
    return id
}

religion_create_faith :: proc(
rw: ^Religion_World,
patron_deity: u16,
magic_stance: Magic_Doctrine,
orthodoxy, zeal, syncretism: f32,
is_heresy := false,
parent_rel := u16(0),
) -> u16 {
    if rw.rel_count >= MAX_RELIGIONS do return parent_rel
    id := u16(rw.rel_count)
    rw.rel_count += 1
    rw.religions[id] = Religion_Def{
        id            = id,
        alive         = true,
        is_heresy     = is_heresy,
        parent_rel_id = parent_rel,
        patron_deity  = patron_deity,
        magic_stance  = magic_stance,
        orthodoxy     = clamp(orthodoxy, 0.05, 0.98),
        zeal          = clamp(zeal, 0.05, 0.98),
        syncretism    = clamp(syncretism, 0.02, 0.98),
        clergy_greed  = 0.35,
    }
    return id
}

// Базовая генерация разнообразного фэнтези-пантеона и привязка стартовых религий к государствам
religion_init_pantheon_defaults :: proc(rw: ^Religion_World, gov_types: []geo.Government_Type) {
    d_sun   := religion_create_deity(rw, {.Sun_Light, .Law_Order},      .Jealous,  3.2)
    d_war   := religion_create_deity(rw, {.War, .Forge_Craft},          .Wrathful, 2.8)
    d_harv  := religion_create_deity(rw, {.Harvest_Nature, .Sun_Light}, .Merciful, 3.0)
    d_trade := religion_create_deity(rw, {.Trade_Wealth, .Law_Order},   .Detached, 2.4)
    d_arc   := religion_create_deity(rw, {.Arcane_Mystery},             .Detached, 2.6)
    d_death := religion_create_deity(rw, {.Death_Plague, .Arcane_Mystery}, .Wrathful, 2.2)

    r_solar := religion_create_faith(rw, d_sun,   .Anathema,   0.82, 0.78, 0.15)
    r_war   := religion_create_faith(rw, d_war,   .Regulated,  0.65, 0.75, 0.30)
    r_earth := religion_create_faith(rw, d_harv,  .Tolerated,  0.48, 0.40, 0.72)
    r_gold  := religion_create_faith(rw, d_trade, .Tolerated,  0.40, 0.35, 0.80)
    r_arc   := religion_create_faith(rw, d_arc,   .Sanctified, 0.55, 0.50, 0.65)
    r_ash   := religion_create_faith(rw, d_death, .Sanctified, 0.72, 0.62, 0.25)

    n := min(len(gov_types), geo.MAX_STATES)
    for s in 0 ..< n {
        rel := r_earth
        switch gov_types[s] {
        case .Theocracy:         rel = r_solar
        case .Magocracy:         rel = r_arc
        case .Merchant_Republic: rel = r_gold
        case .Military_Junta:    rel = r_war
        case .Absolute_Monarchy: rel = r_solar if (s % 2 == 0) else r_war
        case .Feudal_Monarchy:   rel = r_earth if (s % 3 != 0) else r_solar
        case .Noble_Oligarchy:   rel = r_ash   if (s % 4 == 0) else r_war
        }
        rw.state_in[s].state_religion = rel
        // Стартовый бонус благоволения к своему покровителю
        pat_d := rw.religions[rel].patron_deity
        rw.state_favor[s][pat_d] = 0.45
    }
}

// Динамическое порождение раскола / ереси (вызывается в 1 поток в post_step)
religion_spawn_schism :: proc(rw: ^Religion_World, parent_rel_id: u16, prov_id, state_id: u16) -> u16 {
    if int(parent_rel_id) >= rw.rel_count || rw.rel_count >= MAX_RELIGIONS do return parent_rel_id
    par := &rw.religions[parent_rel_id]
    r   := rw.state_rng[int(state_id) % geo.MAX_STATES]

    // Иногда раскольники остаются при том же Боге (реформация), иногда уходят к другому/забытому Богу
    new_deity := par.patron_deity
    if rw.deity_count > 1 && rand.float64(r) < 0.35 {
        new_deity = u16(int(rand.int31_max(i32(rw.deity_count), r)))
    }
    stance := par.magic_stance
    if rand.float64(r) < 0.30 {
        stance = .Tolerated if par.magic_stance == .Anathema else .Anathema
    }

    new_rel := religion_create_faith(
    rw,
    new_deity,
    stance,
    clamp(par.orthodoxy + f32(rand.float64(r) * 0.4 - 0.2), 0.2, 0.95),
    clamp(par.zeal + 0.18, 0.3, 0.98),
    clamp(par.syncretism - 0.15, 0.05, 0.85),
    true,
    parent_rel_id,
    )
    append(&rw.events, Religion_Event{
        day      = rw.cur_day,
        state_id = state_id,
        prov_id  = prov_id,
        deity_id = new_deity,
        rel_id   = new_rel,
        kind     = .Schism_Erupted,
    })
    return new_rel
}