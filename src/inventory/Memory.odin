package inventory

import "core:mem"
import ct "../contracts"

// [Memory :: Physical] — только аллокации/ресайзы/освобождение; O_call = 0

mem_inv_init_buffers :: proc(
inv: ^Inventory,
allocator: mem.Allocator,
slots_cap := 0,
exts_cap := 0,
blob_cap := 0,
) -> bool {
    if inv == nil do return false
    inv^ = {}
    inv.allocator = allocator

    err_s, err_e, err_b: mem.Allocator_Error
    inv.slots, err_s      = make([dynamic]ct.Item_Slot, 0, slots_cap, allocator)
    inv.extensions, err_e = make([dynamic]ct.Inventory_Extension, 0, exts_cap, allocator)
    inv.blob, err_b       = make([dynamic]u8, 0, blob_cap, allocator)

    if err_s != .None || err_e != .None || err_b != .None {
        mem_inv_free_buffers(inv)
        return false
    }
    return true
}

// Zero-init safe Exit для одного инвентаря
inventory_destroy :: proc(inv: ^Inventory) {
    mem_inv_free_buffers(inv)
}

mem_inv_free_buffers :: proc(inv: ^Inventory) {
    if inv == nil do return
    delete(inv.slots)
    delete(inv.extensions)
    delete(inv.blob)
    inv^ = {}
}

mem_inv_grow_slots :: proc(inv: ^Inventory, new_len: int) -> bool {
    if inv == nil do return false
    err := resize(&inv.slots, new_len)
    return err == .None
}

mem_inv_shrink_slots :: proc(inv: ^Inventory, new_len: int) {
    if inv == nil do return
    _ = resize(&inv.slots, new_len)
}

mem_inv_append_ext :: proc(inv: ^Inventory, ext: ct.Inventory_Extension) -> bool {
    if inv == nil do return false
    _, err := append(&inv.extensions, ext)
    return err == .None
}

mem_inv_remove_ext_at :: proc(inv: ^Inventory, idx: int) {
    if inv == nil do return
    ordered_remove(&inv.extensions, idx)
}

mem_inv_grow_blob :: proc(inv: ^Inventory, new_len: int) -> bool {
    if inv == nil do return false
    err := resize(&inv.blob, new_len)
    return err == .None
}

mem_inv_shrink_blob :: proc(inv: ^Inventory, new_len: int) {
    if inv == nil do return
    _ = resize(&inv.blob, new_len)
}

mem_branch_alloc_state :: proc(
state: ^Inventory_Branch_State,
entity_count: int,
allocator: mem.Allocator,
) -> bool {
    if state == nil do return false
    state^ = {}
    state.allocator = allocator
    if entity_count <= 0 do return true

    slice, err := make([]Inventory, entity_count, allocator)
    if err != .None do return false
    state.inventories = slice
    return true
}

// Zero-init safe Exit для всей ветки (п. 3.1, 3.2 макро-декларации)
branch_exit :: proc(state: ^Inventory_Branch_State) {
    if state == nil do return
    for &inv in state.inventories {
        mem_inv_free_buffers(&inv)
    }
    delete(state.inventories, state.allocator)
    state^ = {}
}