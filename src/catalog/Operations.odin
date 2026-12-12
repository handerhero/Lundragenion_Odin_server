package catalog

import ct "../contracts"

get_default_spec :: proc "contextless" (id: Entity_Archetype_Id) -> Entity_Spec {
    def := DEFAULT_ENTITY_CATALOG
    return def.specs[id]
}

op_bake_body_parts :: proc "contextless" (m: ^ct.Morphology_component) -> (soma: ct.Soma_Summary, mat: ct.Materia_Vec) {
    if m == nil || m.count == 0 do return {}, {}

    n := min(int(m.count), ct.MAX_BODY_PARTS)
    tot_vol: f32 = 0
    for i in 0 ..< n {
        p := m.parts[i]
        soma.vital_sum   += p.vital
        soma.manip_sum   += p.manip
        soma.loco_sum    += p.loco
        soma.perc_sum    += p.perc
        soma.neural_cost += p.neural_cost
        soma.hands       += p.equip_hands

        pm := p.materia
        mat.mass         += pm.mass
        tot_vol          += pm.mass / max(f32(0.01), pm.density)
        mat.rigidity     += pm.rigidity * pm.mass
        mat.elasticity   += pm.elasticity * pm.mass
        mat.mana_conduct += pm.mana_conduct * pm.mass
    }

    inv_m := f32(1.0) / max(f32(0.01), mat.mass)
    mat.density      = mat.mass / max(f32(0.01), tot_vol)
    mat.rigidity     *= inv_m
    mat.elasticity   *= inv_m
    mat.mana_conduct *= inv_m

    soma.mass          = mat.mass
    soma.volume        = tot_vol
    soma.avg_rigidity  = mat.rigidity
    soma.avg_mana_cond = mat.mana_conduct
    return soma, mat
}

op_spec_morphology :: proc "contextless" (spec: Entity_Spec) -> ct.Morphology_component {
    if !spec.has_morphology do return {}
    n := min(int(spec.part_count), ct.MAX_BODY_PARTS)
    morph := ct.Morphology_component{
        count = u8(n),
    }
    for i in 0 ..< n {
        morph.parts[i] = spec.parts[i]
    }
    return morph
}

op_spec_resolve_body :: proc "contextless" (spec: Entity_Spec) -> (morph: ct.Morphology_component, soma: ct.Soma_Summary, mat: ct.Materia_Vec) {
    if !spec.has_morphology {
        return {}, {}, spec.materia
    }
    morph = op_spec_morphology(spec)
    soma, mat = op_bake_body_parts(&morph)
    return morph, soma, mat
}