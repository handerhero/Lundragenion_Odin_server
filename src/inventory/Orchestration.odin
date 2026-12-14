package inventory

import "core:mem"
import ct "../contracts"

// [Orchestration] — связывание Memory и Operations без прямых аллокаций (п. 5.2, 5.3)

inventory_init_empty :: proc(
inv: ^Inventory,
allocator := context.allocator,
slots_cap := 0,
exts_cap := 0,
blob_cap := 0,
) -> bool {
    if !mem_inv_init_buffers(inv, allocator, slots_cap, exts_cap, blob_cap) do return false
    op_init_header(inv)
    return true
}

inventory_add_extension :: proc(inv: ^Inventory, desc: Ext_Desc) -> (id: ct.Ext_Id, ok: bool) {
    plan, p_ok := op_plan_add_extension(inv, desc)
    if !p_ok do return ct.INVALID_EXT_ID, false

    if plan.new_slots_len != plan.old_slots_len {
        if !mem_inv_grow_slots(inv, plan.new_slots_len) do return ct.INVALID_EXT_ID, false
    }
    if plan.new_blob_len != plan.old_blob_len {
        if !mem_inv_grow_blob(inv, plan.new_blob_len) {
            mem_inv_shrink_slots(inv, plan.old_slots_len)
            return ct.INVALID_EXT_ID, false
        }
    }
    if !mem_inv_append_ext(inv, plan.ext) {
        mem_inv_shrink_blob(inv, plan.old_blob_len)
        mem_inv_shrink_slots(inv, plan.old_slots_len)
        return ct.INVALID_EXT_ID, false
    }

    op_commit_add_extension(inv, plan, desc)
    return plan.ext.id, true
}

inventory_remove_extension :: proc(inv: ^Inventory, id: ct.Ext_Id) -> bool {
    plan, ok := op_plan_remove_extension(inv, id)
    if !ok do return false

    op_prepare_remove_extension(inv, plan)
    if plan.new_blob_len != plan.old_blob_len do mem_inv_shrink_blob(inv, plan.new_blob_len)
    if plan.new_slots_len != plan.old_slots_len do mem_inv_shrink_slots(inv, plan.new_slots_len)
    mem_inv_remove_ext_at(inv, plan.ext_idx)
    op_finish_remove_extension(inv, plan)
    return true
}

inventory_resize_extension :: proc(
inv: ^Inventory,
id: ct.Ext_Id,
new_cap: u16,
new_active: u16 = 0,
explicit_active := false,
) -> bool {
    plan, ok := op_plan_resize_extension(inv, id, new_cap, new_active, explicit_active)
    if !ok do return false

    if plan.new_slots_len < plan.old_slots_len || plan.new_blob_len < plan.old_blob_len {
        op_shift_resize_shrink(inv, plan)
        if plan.new_slots_len < plan.old_slots_len do mem_inv_shrink_slots(inv, plan.new_slots_len)
        if plan.new_blob_len < plan.old_blob_len do mem_inv_shrink_blob(inv, plan.new_blob_len)
    }

    if plan.new_slots_len > plan.old_slots_len {
        if !mem_inv_grow_slots(inv, plan.new_slots_len) do return false
    }
    if plan.new_blob_len > plan.old_blob_len {
        if !mem_inv_grow_blob(inv, plan.new_blob_len) {
            mem_inv_shrink_slots(inv, plan.old_slots_len)
            return false
        }
    }
    if plan.new_slots_len > plan.old_slots_len || plan.new_blob_len > plan.old_blob_len {
        op_shift_resize_grow(inv, plan)
    }

    op_finish_resize_extension(inv, plan)
    return true
}

inventory_ext_alloc_data :: proc(inv: ^Inventory, id: ct.Ext_Id, size: u32, zero_init := true) -> ([]u8, bool) {
    plan, ok := op_plan_ext_data(inv, id, size)
    if !ok do return nil, false

    if plan.new_blob_len < plan.old_blob_len {
        op_shift_ext_data_shrink(inv, plan)
        mem_inv_shrink_blob(inv, plan.new_blob_len)
    } else if plan.new_blob_len > plan.old_blob_len {
        if !mem_inv_grow_blob(inv, plan.new_blob_len) do return nil, false
        op_shift_ext_data_grow(inv, plan)
    }

    return op_commit_ext_data(inv, plan, zero_init), true
}

inventory_ext_set_typed :: proc(inv: ^Inventory, id: ct.Ext_Id, val: ^$T) -> bool {
    if val == nil do return false
    plan, ok := op_plan_ext_data(inv, id, u32(size_of(T)))
    if !ok do return false

    if plan.new_blob_len < plan.old_blob_len {
        op_shift_ext_data_shrink(inv, plan)
        mem_inv_shrink_blob(inv, plan.new_blob_len)
    } else if plan.new_blob_len > plan.old_blob_len {
        if !mem_inv_grow_blob(inv, plan.new_blob_len) do return false
        op_shift_ext_data_grow(inv, plan)
    }

    src := ([^]u8)(val)[:size_of(T)]
    _ = op_commit_ext_data(inv, plan, false, src)
    return true
}

inventory_sync_capacities :: proc(inv: ^Inventory, view: ct.Item_Read_View, grow_if_needed := true) {
    if !grow_if_needed {
        inventory_sync_capacities_in_place(inv, view)
        return
    }
    plan := op_plan_sync_capacities(inv, view)
    if plan.art_id != ct.INVALID_EXT_ID {
        if plan.art_grow {
            _ = inventory_resize_extension(inv, plan.art_id, plan.art_target, plan.art_target, true)
        } else {
            _ = inventory_set_extension_active_count(inv, plan.art_id, plan.art_target)
        }
    }
    if plan.bag_id != ct.INVALID_EXT_ID {
        if plan.bag_grow {
            _ = inventory_resize_extension(inv, plan.bag_id, plan.bag_target, plan.bag_target, true)
        } else {
            _ = inventory_set_extension_active_count(inv, plan.bag_id, plan.bag_target)
        }
    }
}

inventory_init_standard :: proc(inv: ^Inventory, allocator := context.allocator) -> bool {
    total_cap := PRESET_HOTBAR_SLOTS +
    PRESET_MAIN_SLOTS +
    PRESET_BODY_SLOTS +
    PRESET_MAX_ARTIFACT_SLOTS +
    PRESET_MAX_BACKPACK_SLOTS +
    PRESET_MAX_BACKPACK_STORAGE +
    PRESET_CRAFT_INPUT_SLOTS

    if !inventory_init_empty(inv, allocator, total_cap, 8, 256) do return false

    ok := true
    _, ok1 := inventory_add_extension(inv, Ext_Desc{kind = .Hotbar, name = "hotbar", flags = DEFAULT_HOTBAR_FLAGS, priority = 100, slot_cap = PRESET_HOTBAR_SLOTS, accept_mask = ALL_BAG_ITEMS_MASK})
    _, ok2 := inventory_add_extension(inv, Ext_Desc{kind = .Main, name = "main", flags = DEFAULT_MAIN_FLAGS, priority = 50, slot_cap = PRESET_MAIN_SLOTS, accept_mask = ALL_BAG_ITEMS_MASK})
    _, ok3 := inventory_add_extension(inv, Ext_Desc{kind = .Body, name = "body", flags = DEFAULT_BODY_FLAGS, slot_cap = PRESET_BODY_SLOTS, slot_masks = BODY_SLOT_MASKS[:]})
    _, ok4 := inventory_add_extension(inv, Ext_Desc{kind = .Artifact, name = "artifact", flags = DEFAULT_ART_FLAGS, slot_cap = PRESET_MAX_ARTIFACT_SLOTS, slot_count = PRESET_BASE_ARTIFACT_SLOTS, explicit_count = true, accept_mask = {.Artifact}, aux = {0 = PRESET_BASE_ARTIFACT_SLOTS}})
    _, ok5 := inventory_add_extension(inv, Ext_Desc{kind = .Backpack_Equip, name = "backpack_equip", flags = DEFAULT_BPEQ_FLAGS, slot_cap = PRESET_MAX_BACKPACK_SLOTS, accept_mask = {.Backpack}})
    _, ok6 := inventory_add_extension(inv, Ext_Desc{kind = .Backpack_Storage, name = "backpack_storage", flags = DEFAULT_BPST_FLAGS, priority = 10, slot_cap = PRESET_MAX_BACKPACK_STORAGE, slot_count = 0, explicit_count = true, accept_mask = ALL_BAG_ITEMS_MASK - {.Backpack}})
    _, ok7 := inventory_add_extension(inv, Ext_Desc{kind = .Craft_Input, name = "craft_input", flags = DEFAULT_CRAFT_FLAGS, slot_cap = PRESET_CRAFT_INPUT_SLOTS, accept_mask = {.Material}})

    ok = ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7
    if !ok do inventory_destroy(inv)
    return ok
}

inventory_init_container :: proc(
inv: ^Inventory,
name: string,
slots: u16,
accept := ALL_BAG_ITEMS_MASK,
is_craft := false,
allocator := context.allocator,
) -> bool {
    if !inventory_init_empty(inv, allocator, int(slots), 1, 64) do return false
    flags := ct.Ext_Flags{.Unlocked, .Visible, .Auto_Insert}
    kind := ct.Ext_Kind.Container
    if is_craft {
        kind = .Craft_Input
        flags += {.Craft_Source, .Mark_Craft_Dirty}
    }
    _, ok := inventory_add_extension(inv, Ext_Desc{
        kind        = kind,
        name        = name,
        flags       = flags,
        priority    = 10,
        slot_cap    = slots,
        accept_mask = accept,
    })
    if !ok do inventory_destroy(inv)
    return ok
}

// Точка входа Init ветки (вызывается из Spine; с LIFO-откатом при ошибке)
branch_init :: proc(
state: ^Inventory_Branch_State,
entity_count: int,
allocator := context.allocator,
predicate: ct.Slot_Predicate_Proc = nil,
) -> bool {
    if !mem_branch_alloc_state(state, entity_count, allocator) do return false
    state.slot_predicate = predicate

    for &inv in state.inventories {
        if !inventory_init_standard(&inv, allocator) {
            branch_exit(state)
            return false
        }
    }
    state.initialized = true
    return true
}

inventory_ext_set_bytes :: proc(inv: ^Inventory, id: ct.Ext_Id, src: []u8) -> bool {
    if len(src) == 0 do return true
    plan, ok := op_plan_ext_data(inv, id, u32(len(src)))
    if !ok do return false

    if plan.new_blob_len < plan.old_blob_len {
        op_shift_ext_data_shrink(inv, plan)
        mem_inv_shrink_blob(inv, plan.new_blob_len)
    } else if plan.new_blob_len > plan.old_blob_len {
        if !mem_inv_grow_blob(inv, plan.new_blob_len) do return false
        op_shift_ext_data_grow(inv, plan)
    }

    _ = op_commit_ext_data(inv, plan, false, src)
    return true
}