package artifice

import "../../contracts"

// Init ветки (связывает Memory + Operations; откат через Memory.exit при сбое)
init :: proc(
state: ^State,
catalog_cap: int = 64,
scratch_cap: int = 16,
rng_seed: u64 = 0x517CC1B727220A95,
) -> bool {
    if !alloc_workspace(state, catalog_cap, scratch_cap) {
        exit(state)
        return false
    }

    state.catalog_count = ops_load_default_catalog(state.catalog)
    state.rng_state = rng_seed if rng_seed != 0 else 1
    return true
}

register_custom_material :: proc(state: ^State, entry: contracts.Material_Entry) -> bool {
    if state == nil || !state.is_initialized {
        return false
    }
    return ops_append_material(state.catalog, &state.catalog_count, entry)
}

// Фаза Run: ноль аллокаций в куче, заимствование scratch через Memory + расчёт в Operations
run :: proc(
state: ^State,
req: contracts.Synthesis_Request,
out_report: ^contracts.Synthesis_Report,
) -> bool {
    if state == nil || !state.is_initialized || out_report == nil {
        return false
    }
    n := len(req.components)
    if n == 0 {
        return false
    }

    haar_buf, ok := acquire_scratch(state, n)
    if !ok {
        return false
    }
    defer release_scratch(state)

    active_catalog := state.catalog[:state.catalog_count]
    for i in 0 ..< n {
        mat, found := ops_find_material(active_catalog, req.components[i].id)
        if !found {
            return false
        }
        haar_buf[i] = ops_project_haar_16(mat.raw)
    }

    mean_w, delta_w, moments_ok := ops_compute_moments(haar_buf, req.components)
    if !moments_ok {
        return false
    }

    sigmas := ops_collapse_sigmas(delta_w, req.skills)
    clean_prob := ops_estimate_clean_probability(sigmas, req.depth)
    collapsed_w, breached_mask, breach_count := ops_sample_collapse(
    mean_w,
    sigmas,
    req.depth,
    &state.rng_state,
    )

    outcome := contracts.Collapse_Outcome.Pure_Collapse
    if breach_count > 0 {
        outcome = .Slag_Breakdown if breach_count >= int(req.depth) / 2 else .Flawed_Cast
    }

    out_report^ = contracts.Synthesis_Report{
        outcome           = outcome,
        clean_probability = clean_prob,
        breached_axes     = breached_mask,
        collapsed_haar    = collapsed_w,
        axis_sigmas       = sigmas,
        compasses         = ops_compute_compasses(mean_w, sigmas),
        phenomena         = ops_evaluate_phenomena(collapsed_w, req.depth),
    }
    return true
}