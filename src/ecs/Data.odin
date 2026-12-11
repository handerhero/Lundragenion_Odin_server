package ecs

import ct "../contracts"

Entity               :: ct.Entity
Entity_Stats         :: ct.Entity_Stats
DEFAULT_ENTITY_STATS :: ct.DEFAULT_ENTITY_STATS

Position_component :: struct {
    x, y, z, w: [4]i64,
}

Velocity_component :: struct {
    x, y, z, w: [4]f64,
}

AABB_component :: struct {
    x, y, z, w: [4]i64,
}

Flags_component :: struct {
    v: [4]u32,
}

Stats_component :: struct {
    hp, max_hp:           [4]f32,
    stamina, max_stamina: [4]f32,
    hunger, max_hunger:   [4]f32,
    oxygen, max_oxygen:   [4]f32,
    level:                [4]u16,
    xp:                   [4]u32,
}

// 4-лейновый AoSoA для чистой Материи (пуля, стрела, лодка) и кэша Тела
Materia_component :: struct {
    mass, density, rigidity, elasticity, form_factor, mana_conduct: [4]f32,
}

Soma_component :: struct {
    avg_rigidity, avg_mana_cond:                       [4]f32,
    vital_sum, manip_sum, loco_sum, perc_sum, cost:    [4]f32,
    hands:                                             [4]u8,
    soul_id:                                           [4]ct.Soul_Id, // INVALID_SOUL, если тело пустое/труп
}

Morphology_component :: struct {
    v: [4]ct.Body_Morphology,
}

// Непространственный пул Душ (без Position и AABB!)
Soul_Pool :: struct {
    dense:        [dynamic]ct.Soul_Record,
    sparse:       map[ct.Soul_Id]u32,
    next_soul_id: u32,
}

World :: struct {
    dense:          [dynamic]Entity,
    sparse:         map[Entity]u32,
    positions:      [dynamic]Position_component,
    velocities:     [dynamic]Velocity_component,
    aabbs:          [dynamic]AABB_component,
    flags:          [dynamic]Flags_component, // Хранит ct.Entity_Kind_Mask
    stats:          [dynamic]Stats_component,
    materias:       [dynamic]Materia_component,
    somas:          [dynamic]Soma_component,
    morphologies:   [dynamic]Morphology_component,
    souls:          Soul_Pool,
    next_entity_id: u32,
}

// Эталонные пресеты Материи и Частей тела (@rodata)
MAT_LEAD_BULLET :: ct.Materia_Vec{mass = 0.015, density = 11.3, rigidity = 6.5, elasticity = 0.2, form_factor = 3.5, mana_conduct = 0.25}
MAT_OAK_BOAT    :: ct.Materia_Vec{mass = 160.0, density = 0.30, rigidity = 2.5, elasticity = 0.8, form_factor = 0.8, mana_conduct = 0.40}

PART_PIG_TORSO  :: ct.Body_Part{kind = .Torso,       vital = 0.9, loco = 0.2, neural_cost = 0.3, materia = {mass = 58, density = 0.96, rigidity = 1.3, elasticity = 0.7, form_factor = 0.7, mana_conduct = 0.5}}
PART_PIG_HOOF   :: ct.Body_Part{kind = .Locomotor,   vital = 0.15,loco = 0.85,neural_cost = 0.3, materia = {mass = 4,  density = 1.15, rigidity = 2.2, elasticity = 0.6, form_factor = 0.9, mana_conduct = 0.4}}
PART_HUMAN_ARM  :: ct.Body_Part{kind = .Manipulator, vital = 0.2, manip = 1.0, loco = 0.1, perc = 0.1, neural_cost = 0.8, equip_hands = 1, materia = {mass = 4, density = 1.05, rigidity = 1.1, elasticity = 0.8, form_factor = 0.9, mana_conduct = 0.8}}
PART_SPIDER_LEG :: ct.Body_Part{kind = .Locomotor,   vital = 0.1, manip = 0.1, loco = 0.75,perc = 0.15,neural_cost = 0.45, materia = {mass = 3, density = 1.25, rigidity = 3.2, elasticity = 1.1, form_factor = 1.3, mana_conduct = 0.9}}