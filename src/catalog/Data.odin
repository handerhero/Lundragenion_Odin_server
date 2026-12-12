package catalog

import ct "../contracts"

HUMAN_AABB_DEFAULT :: ct.AABB_component{
    x = ct.QUANTS_PER_BLOCK * 6 / 10,
    y = ct.QUANTS_PER_BLOCK * 18 / 10,
    z = ct.QUANTS_PER_BLOCK * 6 / 10,
    w = ct.QUANTS_PER_BLOCK * 5 / 10,
}

BLOCK_AABB_DEFAULT :: ct.AABB_component{
    x = ct.QUANTS_PER_BLOCK,
    y = ct.QUANTS_PER_BLOCK,
    z = ct.QUANTS_PER_BLOCK,
    w = ct.QUANTS_PER_BLOCK,
}

MAT_LEAD_BULLET :: ct.Materia_Vec{mass = 0.015, density = 11.3, rigidity = 6.5, elasticity = 0.2, form_factor = 3.5, mana_conduct = 0.25}
MAT_OAK_BOAT    :: ct.Materia_Vec{mass = 160.0, density = 0.30, rigidity = 2.5, elasticity = 0.8, form_factor = 0.8, mana_conduct = 0.40}
MAT_STONE_BLOCK :: ct.Materia_Vec{mass = 2400.0, density = 2.40, rigidity = 9.0, elasticity = 0.1, form_factor = 1.0, mana_conduct = 0.15}

PART_HUMAN_TORSO  :: ct.Body_Part{kind = .Torso,       vital = 1.0, loco = 0.1, perc = 0.6, neural_cost = 0.5, materia = {mass = 48, density = 1.02, rigidity = 1.2, elasticity = 0.75, form_factor = 0.8, mana_conduct = 0.7}}
PART_HUMAN_ARM    :: ct.Body_Part{kind = .Manipulator, vital = 0.2, manip = 1.0, loco = 0.1, perc = 0.1, neural_cost = 0.8, equip_hands = 1, materia = {mass = 4, density = 1.05, rigidity = 1.1, elasticity = 0.8, form_factor = 0.9, mana_conduct = 0.8}}
PART_HUMAN_LEG    :: ct.Body_Part{kind = .Locomotor,   vital = 0.2, manip = 0.05, loco = 1.0, neural_cost = 0.5, materia = {mass = 10, density = 1.08, rigidity = 1.4, elasticity = 0.75, form_factor = 0.95, mana_conduct = 0.65}}

PART_PIG_TORSO    :: ct.Body_Part{kind = .Torso,     vital = 0.9, loco = 0.2, perc = 0.4, neural_cost = 0.3, materia = {mass = 58, density = 0.96, rigidity = 1.3, elasticity = 0.7, form_factor = 0.7, mana_conduct = 0.5}}
PART_PIG_HOOF     :: ct.Body_Part{kind = .Locomotor, vital = 0.15, loco = 0.85, neural_cost = 0.3, materia = {mass = 4, density = 1.15, rigidity = 2.2, elasticity = 0.6, form_factor = 0.9, mana_conduct = 0.4}}

PART_SPIDER_TORSO :: ct.Body_Part{kind = .Torso,     vital = 0.8, loco = 0.15, perc = 1.2, neural_cost = 0.4, materia = {mass = 24, density = 1.15, rigidity = 2.6, elasticity = 0.9, form_factor = 0.85, mana_conduct = 0.85}}
PART_SPIDER_LEG   :: ct.Body_Part{kind = .Locomotor, vital = 0.1, manip = 0.1, loco = 0.75, perc = 0.15, neural_cost = 0.45, materia = {mass = 3, density = 1.25, rigidity = 3.2, elasticity = 1.1, form_factor = 1.3, mana_conduct = 0.9}}

ANIMA_HUMAN_DEFAULT  :: ct.Anima_Vec{will = 4.0, aether = 2.0, proj_range = 12.0, stability = 3.0, adapt = 1.5}
ANIMA_PIG_DEFAULT    :: ct.Anima_Vec{will = 1.4, aether = 0.3, proj_range = 2.0,  stability = 1.5, adapt = 0.6}
ANIMA_SPIDER_DEFAULT :: ct.Anima_Vec{will = 2.2, aether = 0.8, proj_range = 4.0,  stability = 2.0, adapt = 1.0}
ANIMA_SPIRIT_DEFAULT :: ct.Anima_Vec{will = 5.0, aether = 5.0, proj_range = 24.0, stability = 4.0, adapt = 2.5}

Entity_Archetype_Id :: enum {
    Human,
    Pig,
    Spider,
    Human_Spider,
    Lead_Bullet,
    Oak_Boat,
    Static_Block,
    Disembodied_Soul,
}

Entity_Spec :: struct {
    id:             Entity_Archetype_Id,
    name:           string,
    has_body:       bool,
    aabb:           ct.AABB_component,
    phys_flags:     u32,
    kind_mask:      ct.Entity_Kind_Mask,
    stats:          ct.Entity_Stats,
    has_morphology: bool,
    parts:          [ct.MAX_BODY_PARTS]ct.Body_Part,
    part_count:     u8,
    materia:        ct.Materia_Vec, // Используется, если has_morphology == false
    has_soul:       bool,
    anima:          ct.Anima_Vec,
    native_soul:    bool,
}

Entity_Catalog :: struct {
    specs: [Entity_Archetype_Id]Entity_Spec,
}

@(private = "file")
FLAG_IS_STATIC :: u32(1 << 1)

@(private = "file")
PIG_STATS :: ct.Entity_Stats{
    hp = 40, max_hp = 40, stamina = 80, max_stamina = 80,
    hunger = 100, max_hunger = 100, oxygen = 100, max_oxygen = 100, level = 1,
}

@(private = "file")
SPIDER_STATS :: ct.Entity_Stats{
    hp = 55, max_hp = 55, stamina = 120, max_stamina = 120,
    hunger = 100, max_hunger = 100, oxygen = 100, max_oxygen = 100, level = 1,
}

@(private = "file")
OBJECT_STATS :: ct.Entity_Stats{
    hp = 100, max_hp = 100, level = 1,
}

DEFAULT_ENTITY_CATALOG :: Entity_Catalog{
    specs = {
        .Human = {
            id             = .Human,
            name           = "Human",
            has_body       = true,
            aabb           = HUMAN_AABB_DEFAULT,
            kind_mask      = {.Spatial, .Materia, .Body},
            stats          = ct.DEFAULT_ENTITY_STATS,
            has_morphology = true,
            part_count     = 5,
            parts = {
                0 = PART_HUMAN_TORSO,
                1 = PART_HUMAN_ARM,
                2 = PART_HUMAN_ARM,
                3 = PART_HUMAN_LEG,
                4 = PART_HUMAN_LEG,
            },
            has_soul    = true,
            anima       = ANIMA_HUMAN_DEFAULT,
            native_soul = true,
        },
        .Pig = {
            id       = .Pig,
            name     = "Pig",
            has_body = true,
            aabb = {
                x = ct.QUANTS_PER_BLOCK * 9 / 10,
                y = ct.QUANTS_PER_BLOCK * 9 / 10,
                z = ct.QUANTS_PER_BLOCK * 12 / 10,
                w = ct.QUANTS_PER_BLOCK * 5 / 10,
            },
            kind_mask      = {.Spatial, .Materia, .Body},
            stats          = PIG_STATS,
            has_morphology = true,
            part_count     = 5,
            parts = {
                0 = PART_PIG_TORSO,
                1 = PART_PIG_HOOF,
                2 = PART_PIG_HOOF,
                3 = PART_PIG_HOOF,
                4 = PART_PIG_HOOF,
            },
            has_soul    = true,
            anima       = ANIMA_PIG_DEFAULT,
            native_soul = true,
        },
        .Spider = {
            id       = .Spider,
            name     = "Spider",
            has_body = true,
            aabb = {
                x = ct.QUANTS_PER_BLOCK * 12 / 10,
                y = ct.QUANTS_PER_BLOCK * 7 / 10,
                z = ct.QUANTS_PER_BLOCK * 12 / 10,
                w = ct.QUANTS_PER_BLOCK * 5 / 10,
            },
            kind_mask      = {.Spatial, .Materia, .Body},
            stats          = SPIDER_STATS,
            has_morphology = true,
            part_count     = 7,
            parts = {
                0 = PART_SPIDER_TORSO,
                1 = PART_SPIDER_LEG,
                2 = PART_SPIDER_LEG,
                3 = PART_SPIDER_LEG,
                4 = PART_SPIDER_LEG,
                5 = PART_SPIDER_LEG,
                6 = PART_SPIDER_LEG,
            },
            has_soul    = true,
            anima       = ANIMA_SPIDER_DEFAULT,
            native_soul = true,
        },
        .Human_Spider = {
            id             = .Human_Spider,
            name           = "Human_Spider",
            has_body       = true,
            aabb           = HUMAN_AABB_DEFAULT,
            kind_mask      = {.Spatial, .Materia, .Body},
            stats          = ct.DEFAULT_ENTITY_STATS,
            has_morphology = true,
            part_count     = 7,
            parts = {
                0 = PART_HUMAN_TORSO,
                1 = PART_HUMAN_ARM,
                2 = PART_HUMAN_ARM,
                3 = PART_SPIDER_LEG,
                4 = PART_SPIDER_LEG,
                5 = PART_SPIDER_LEG,
                6 = PART_SPIDER_LEG,
            },
            has_soul    = true,
            anima       = ANIMA_HUMAN_DEFAULT,
            native_soul = true,
        },
        .Lead_Bullet = {
            id       = .Lead_Bullet,
            name     = "Lead_Bullet",
            has_body = true,
            aabb = {
                x = max(i64(1), ct.QUANTS_PER_BLOCK / 16),
                y = max(i64(1), ct.QUANTS_PER_BLOCK / 16),
                z = max(i64(1), ct.QUANTS_PER_BLOCK / 16),
                w = max(i64(1), ct.QUANTS_PER_BLOCK / 16),
            },
            kind_mask = {.Spatial, .Materia},
            stats     = {hp = 1, max_hp = 1, level = 1},
            materia   = MAT_LEAD_BULLET,
        },
        .Oak_Boat = {
            id       = .Oak_Boat,
            name     = "Oak_Boat",
            has_body = true,
            aabb = {
                x = ct.QUANTS_PER_BLOCK * 14 / 10,
                y = ct.QUANTS_PER_BLOCK * 6 / 10,
                z = ct.QUANTS_PER_BLOCK * 22 / 10,
                w = ct.QUANTS_PER_BLOCK * 6 / 10,
            },
            kind_mask = {.Spatial, .Materia},
            stats     = OBJECT_STATS,
            materia   = MAT_OAK_BOAT,
        },
        .Static_Block = {
            id         = .Static_Block,
            name       = "Static_Block",
            has_body   = true,
            aabb       = BLOCK_AABB_DEFAULT,
            phys_flags = FLAG_IS_STATIC,
            kind_mask  = {.Spatial, .Materia},
            stats      = OBJECT_STATS,
            materia    = MAT_STONE_BLOCK,
        },
        .Disembodied_Soul = {
            id          = .Disembodied_Soul,
            name        = "Disembodied_Soul",
            has_body    = false,
            has_soul    = true,
            anima       = ANIMA_SPIRIT_DEFAULT,
            native_soul = false,
        },
    },
}