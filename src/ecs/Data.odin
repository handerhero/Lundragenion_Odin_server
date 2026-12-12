package ecs

import ct "../contracts"

Entity               :: ct.Entity
Entity_Stats         :: ct.Entity_Stats
DEFAULT_ENTITY_STATS :: ct.DEFAULT_ENTITY_STATS

// Непространственный пул Душ (без Position и AABB)
Soul_Pool :: struct {
    dense:        [dynamic]ct.Soul_Record,
    sparse:       map[ct.Soul_Id]u32,
    next_soul_id: u32,
}

World :: struct {
    dense:          [dynamic]Entity,
    sparse:         map[Entity]u32,
    positions:      [dynamic]ct.Position_component,
    velocities:     [dynamic]ct.Velocity_component,
    aabbs:          [dynamic]ct.AABB_component,
    phys_flags:     [dynamic]ct.Phys_Flags_component,
    kind_masks:     [dynamic]ct.Kind_Mask_component, // Хранит ct.Entity_Kind_Mask
    stats:          [dynamic]ct.Stats_component,
    materias:       [dynamic]ct.Materia_component,
    somas:          [dynamic]ct.Soma_component,
    morphologies:   [dynamic]ct.Morphology_component,
    souls:          Soul_Pool,
    next_entity_id: u32,
}