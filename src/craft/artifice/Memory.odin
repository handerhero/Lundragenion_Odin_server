package artifice

import "../../contracts"

// Физические аллокации ветки: единый блок Memory (ноль доменной логики).

alloc_workspace :: proc(state: ^State, catalog_cap: int, scratch_cap: int) -> bool {
    if state == nil || catalog_cap <= 0 || scratch_cap <= 0 {
        return false
    }
    if state.is_initialized {
        return false
    }

    cat_buf, cat_err := make([]contracts.Material_Entry, catalog_cap)
    if cat_err != .None {
        return false
    }

    scr_buf, scr_err := make([][16]f32, scratch_cap)
    if scr_err != .None {
        delete(cat_buf)
        return false
    }

    state.catalog        = cat_buf
    state.catalog_count  = 0
    state.scratch_haar   = scr_buf
    state.scratch_in_use = false
    state.is_initialized = true
    return true
}

// Фаза Exit: детерминированное освобождение, идемпотентно и zero-init safe.
exit :: proc(state: ^State) {
    if state == nil {
        return
    }
    if state.catalog != nil {
        delete(state.catalog)
    }
    if state.scratch_haar != nil {
        delete(state.scratch_haar)
    }
    state^ = {}
}

// Заимствование предвыделенного рабочего буфера на время 1 вызова Run (без аллокаций в куче).
acquire_scratch :: proc(state: ^State, count: int) -> ([][16]f32, bool) {
    if state == nil || !state.is_initialized || state.scratch_in_use {
        return nil, false
    }
    if count <= 0 || count > len(state.scratch_haar) {
        return nil, false
    }
    state.scratch_in_use = true
    return state.scratch_haar[:count], true
}

release_scratch :: proc(state: ^State) {
    if state != nil {
        state.scratch_in_use = false
    }
}