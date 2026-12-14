package inventory

import "core:mem"
import ct "../contracts"

// --- Базовые чистые хелперы ---

slot_is_empty :: #force_inline proc "contextless" (s: ct.Item_Slot) -> bool {
    return s.item_id == 0 || s.count == 0
}

slots_can_stack :: #force_inline proc "contextless" (a, b: ct.Item_Slot) -> bool {
    return !slot_is_empty(a) &&
    a.item_id == b.item_id &&
    a.durability == b.durability &&
    a.meta == b.meta
}

@(private = "file")
align_up_blob :: #force_inline proc "contextless" (n: int) -> int {
    return (n + BLOB_ALIGN - 1) & ~int(BLOB_ALIGN - 1)
}

@(private = "file")
kind_to_region :: #force_inline proc "contextless" (k: ct.Ext_Kind) -> ct.Slot_Region {
    switch k {
    case .Hotbar:           return .Hotbar
    case .Main:             return .Main
    case .Body:             return .Body
    case .Artifact:         return .Artifact
    case .Backpack_Equip:   return .Backpack_Equip
    case .Backpack_Storage: return .Backpack_Storage
    case .Craft_Input:      return .Craft_Input
    case .Container:        return .Container
    case .Custom:           return .Custom
    }
    return .Custom
}

@(private = "file")
lookup_item_def :: proc "contextless" (view: ct.Item_Read_View, item_id: u16) -> (ct.Item_Def, bool) {
    if item_id == 0 do return {}, false
    if int(item_id) < len(view.items) && view.items[item_id].id == item_id {
        return view.items[item_id], true
    }
    for it in view.items {
        if it.id == item_id do return it, true
    }
    return {}, false
}

@(private = "file")
item_max_stack :: proc "contextless" (view: ct.Item_Read_View, item_id: u16, fallback: u16) -> u16 {
    if def, ok := lookup_item_def(view, item_id); ok && def.max_stack > 0 {
        return def.max_stack
    }
    return fallback
}

@(private = "file")
find_ext_index :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id) -> int {
    if inv == nil || id == ct.INVALID_EXT_ID do return -1
    for e, i in inv.extensions {
        if e.id == id do return i
    }
    return -1
}

@(private = "file")
ext_masks_slice :: proc "contextless" (inv: ^Inventory, ext: ^ct.Inventory_Extension) -> ([]ct.Slot_Accept_Mask, bool) {
    if inv == nil || ext == nil do return nil, false
    if .Per_Slot_Masks not_in ext.flags || ext.slot_cap == 0 do return nil, false
    need := int(ext.slot_cap) * size_of(ct.Slot_Accept_Mask)
    end := int(ext.masks_offset) + need
    if end > len(inv.blob) do return nil, false
    ptr := ([^]ct.Slot_Accept_Mask)(raw_data(inv.blob[ext.masks_offset:]))
    return ptr[:ext.slot_cap], true
}

// --- 1. Планирование и фиксация изменений строки (вызывается из Orchestration) ---

op_init_header :: proc "contextless" (inv: ^Inventory) {
    if inv == nil do return
    inv.next_ext_id = 1
    inv.version = 1
}

op_plan_add_extension :: proc "contextless" (inv: ^Inventory, desc: Ext_Desc) -> (plan: Ext_Add_Plan, ok: bool) {
    if inv == nil do return {}, false
    next_id := inv.next_ext_id if inv.next_ext_id > 0 else 1
    id := ct.Ext_Id(next_id)

    old_slots_len := len(inv.slots)
    new_slots_len := old_slots_len + int(desc.slot_cap)
    slot_off := u32(old_slots_len) if desc.slot_cap > 0 else u32(0)

    active := desc.slot_count
    if !desc.explicit_count && active == 0 && (.Unlocked in desc.flags) {
        active = desc.slot_cap
    }
    active = min(active, desc.slot_cap)

    flags := desc.flags
    if len(desc.slot_masks) > 0 {
        flags += {.Per_Slot_Masks}
    }

    old_blob_len := len(inv.blob)
    cur_blob := old_blob_len

    name_off: u32 = 0
    name_len: u16 = 0
    if len(desc.name) > 0 {
        n := min(len(desc.name), int(max(u16)))
        name_off = u32(cur_blob)
        name_len = u16(n)
        cur_blob += align_up_blob(n)
    }

    masks_off: u32 = 0
    if (.Per_Slot_Masks in flags) && desc.slot_cap > 0 {
        masks_off = u32(cur_blob)
        cur_blob += align_up_blob(int(desc.slot_cap) * size_of(ct.Slot_Accept_Mask))
    }

    data_off: u32 = 0
    if desc.initial_data_size > 0 {
        data_off = u32(cur_blob)
        cur_blob += align_up_blob(int(desc.initial_data_size))
    }

    plan = Ext_Add_Plan{
        ext = ct.Inventory_Extension{
            id                 = id,
            kind               = desc.kind,
            flags              = flags,
            priority           = desc.priority,
            slot_offset        = slot_off,
            slot_count         = active,
            slot_cap           = desc.slot_cap,
            accept_mask        = desc.accept_mask,
            max_stack_override = desc.max_stack_override,
            owner_ext          = desc.owner_ext,
            owner_slot         = desc.owner_slot,
            name_offset        = name_off,
            name_len           = name_len,
            masks_offset       = masks_off,
            data_offset        = data_off,
            data_len           = desc.initial_data_size,
            aux                = desc.aux,
        },
        old_slots_len = old_slots_len,
        new_slots_len = new_slots_len,
        old_blob_len  = old_blob_len,
        new_blob_len  = cur_blob,
        select_hotbar = inv.selected_ext == ct.INVALID_EXT_ID && desc.kind == .Hotbar && active > 0,
    }
    return plan, true
}

op_commit_add_extension :: proc "contextless" (inv: ^Inventory, plan: Ext_Add_Plan, desc: Ext_Desc) {
    if inv == nil do return
    inv.next_ext_id = u32(plan.ext.id) + 1

    if plan.ext.slot_cap > 0 {
        for i in plan.old_slots_len ..< plan.new_slots_len {
            inv.slots[i] = {}
        }
    }
    for i in plan.old_blob_len ..< plan.new_blob_len {
        inv.blob[i] = 0
    }

    if plan.ext.name_len > 0 {
        n := int(plan.ext.name_len)
        copy(inv.blob[plan.ext.name_offset : int(plan.ext.name_offset) + n], transmute([]u8)desc.name[:n])
    }

    if (.Per_Slot_Masks in plan.ext.flags) && plan.ext.slot_cap > 0 {
        ptr := ([^]ct.Slot_Accept_Mask)(raw_data(inv.blob[plan.ext.masks_offset:]))
        masks := ptr[:plan.ext.slot_cap]
        for i in 0 ..< int(plan.ext.slot_cap) {
            masks[i] = desc.slot_masks[i] if i < len(desc.slot_masks) else desc.accept_mask
        }
    }

    if plan.select_hotbar {
        inv.selected_ext = plan.ext.id
        inv.selected_local = 0
    }
    inv.version += 1
}

@(private = "file")
Blob_Block :: struct {
    off: int,
    sz:  int,
}

@(private = "file")
blob_shift_left :: proc "contextless" (inv: ^Inventory, off, sz, cur_len: int, skip_ext: ct.Ext_Id) {
    tail := off + sz
    if tail < cur_len {
        copy(inv.blob[off : off + (cur_len - tail)], inv.blob[tail:cur_len])
    }
    thresh := u32(tail)
    delta := u32(sz)
    for &e in inv.extensions {
        if e.id == skip_ext do continue
        if e.name_len > 0 && e.name_offset >= thresh do e.name_offset -= delta
        if (.Per_Slot_Masks in e.flags) && e.slot_cap > 0 && e.masks_offset >= thresh do e.masks_offset -= delta
        if e.data_len > 0 && e.data_offset >= thresh do e.data_offset -= delta
    }
}

@(private = "file")
blob_shift_right :: proc "contextless" (inv: ^Inventory, tail_start, delta, old_len: int) {
    if tail_start < old_len {
        copy(inv.blob[tail_start + delta:], inv.blob[tail_start:old_len])
    }
    for i in tail_start ..< tail_start + delta {
        inv.blob[i] = 0
    }
    thresh := u32(tail_start)
    d := u32(delta)
    for &e in inv.extensions {
        if e.name_len > 0 && e.name_offset >= thresh do e.name_offset += d
        if (.Per_Slot_Masks in e.flags) && e.slot_cap > 0 && e.masks_offset >= thresh do e.masks_offset += d
        if e.data_len > 0 && e.data_offset >= thresh do e.data_offset += d
    }
}

op_plan_remove_extension :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id) -> (plan: Ext_Remove_Plan, ok: bool) {
    idx := find_ext_index(inv, id)
    if idx < 0 do return {}, false
    ext := inv.extensions[idx]

    blob_rm := 0
    if ext.name_len > 0 do blob_rm += align_up_blob(int(ext.name_len))
    if (.Per_Slot_Masks in ext.flags) && ext.slot_cap > 0 {
        blob_rm += align_up_blob(int(ext.slot_cap) * size_of(ct.Slot_Accept_Mask))
    }
    if ext.data_len > 0 do blob_rm += align_up_blob(int(ext.data_len))

    plan = Ext_Remove_Plan{
        ext_idx       = idx,
        id            = id,
        slot_off      = int(ext.slot_offset),
        slot_cap      = int(ext.slot_cap),
        old_slots_len = len(inv.slots),
        new_slots_len = len(inv.slots) - int(ext.slot_cap),
        old_blob_len  = len(inv.blob),
        new_blob_len  = len(inv.blob) - blob_rm,
        mark_dirty    = .Mark_Craft_Dirty in ext.flags,
    }
    return plan, true
}

op_prepare_remove_extension :: proc "contextless" (inv: ^Inventory, plan: Ext_Remove_Plan) {
    if inv == nil do return
    ext := inv.extensions[plan.ext_idx]

    // Собираем до 3 блоков в blob и удаляем от большего offset к меньшему,
    // чтобы удаление одного блока не сдвигало смещения других блоков того же расширения.
    blocks: [3]Blob_Block
    n_blocks := 0
    if ext.name_len > 0 {
        blocks[n_blocks] = {int(ext.name_offset), align_up_blob(int(ext.name_len))}
        n_blocks += 1
    }
    if (.Per_Slot_Masks in ext.flags) && ext.slot_cap > 0 {
        blocks[n_blocks] = {int(ext.masks_offset), align_up_blob(int(ext.slot_cap) * size_of(ct.Slot_Accept_Mask))}
        n_blocks += 1
    }
    if ext.data_len > 0 {
        blocks[n_blocks] = {int(ext.data_offset), align_up_blob(int(ext.data_len))}
        n_blocks += 1
    }
    for i in 0 ..< n_blocks {
        for j in i + 1 ..< n_blocks {
            if blocks[j].off > blocks[i].off {
                blocks[i], blocks[j] = blocks[j], blocks[i]
            }
        }
    }

    cur_blob := plan.old_blob_len
    for i in 0 ..< n_blocks {
        b := blocks[i]
        blob_shift_left(inv, b.off, b.sz, cur_blob, plan.id)
        cur_blob -= b.sz
    }

    if plan.slot_cap > 0 {
        tail := plan.slot_off + plan.slot_cap
        if tail < plan.old_slots_len {
            copy(inv.slots[plan.slot_off : plan.slot_off + (plan.old_slots_len - tail)], inv.slots[tail:plan.old_slots_len])
        }
        thresh := u32(tail)
        delta := u32(plan.slot_cap)
        for &e in inv.extensions {
            if e.id != plan.id && e.slot_cap > 0 && e.slot_offset >= thresh {
                e.slot_offset -= delta
            }
        }
    }
}

op_finish_remove_extension :: proc "contextless" (inv: ^Inventory, plan: Ext_Remove_Plan) {
    if inv == nil do return
    if plan.mark_dirty do inv.craft_dirty = true
    if inv.selected_ext == plan.id {
        inv.selected_ext = ct.INVALID_EXT_ID
        inv.selected_local = 0
    }
    inv.version += 1
}

op_plan_resize_extension :: proc "contextless" (
inv: ^Inventory,
id: ct.Ext_Id,
new_cap: u16,
new_active: u16,
explicit_active: bool,
) -> (plan: Ext_Resize_Plan, ok: bool) {
    idx := find_ext_index(inv, id)
    if idx < 0 do return {}, false
    ext := inv.extensions[idx]

    old_slots_len := len(inv.slots)
    slots_delta := int(new_cap) - int(ext.slot_cap)
    new_slots_len := old_slots_len + slots_delta

    old_masks_aligned := 0
    new_masks_aligned := 0
    if .Per_Slot_Masks in ext.flags {
        old_masks_aligned = align_up_blob(int(ext.slot_cap) * size_of(ct.Slot_Accept_Mask))
        new_masks_aligned = align_up_blob(int(new_cap) * size_of(ct.Slot_Accept_Mask))
    }
    old_blob_len := len(inv.blob)
    new_blob_len := old_blob_len + (new_masks_aligned - old_masks_aligned)

    target_active := min(new_active, new_cap) if explicit_active else min(ext.slot_count, new_cap)

    plan = Ext_Resize_Plan{
        ext_idx           = idx,
        id                = id,
        old_cap           = ext.slot_cap,
        new_cap           = new_cap,
        new_active        = target_active,
        old_slots_len     = old_slots_len,
        new_slots_len     = new_slots_len,
        old_blob_len      = old_blob_len,
        new_blob_len      = new_blob_len,
        old_masks_aligned = old_masks_aligned,
        new_masks_aligned = new_masks_aligned,
    }
    return plan, true
}

op_shift_resize_shrink :: proc "contextless" (inv: ^Inventory, plan: Ext_Resize_Plan) {
    if inv == nil do return
    ext := &inv.extensions[plan.ext_idx]

    if plan.new_cap < plan.old_cap {
        off := int(ext.slot_offset)
        tail := off + int(plan.old_cap)
        if tail < plan.old_slots_len {
            copy(inv.slots[off + int(plan.new_cap) : off + int(plan.new_cap) + (plan.old_slots_len - tail)], inv.slots[tail:plan.old_slots_len])
        }
        delta := u32(plan.old_cap - plan.new_cap)
        thresh := u32(tail)
        for &e in inv.extensions {
            if e.id != plan.id && e.slot_cap > 0 && e.slot_offset >= thresh {
                e.slot_offset -= delta
            }
        }
        ext.slot_cap = plan.new_cap
        if plan.new_cap == 0 do ext.slot_offset = 0
    }

    if plan.new_masks_aligned < plan.old_masks_aligned {
        m_off := int(ext.masks_offset)
        rm := plan.old_masks_aligned - plan.new_masks_aligned
        blob_shift_left(inv, m_off + plan.new_masks_aligned, rm, plan.old_blob_len, ct.INVALID_EXT_ID)
        if plan.new_masks_aligned == 0 do ext.masks_offset = 0
    }
}

op_shift_resize_grow :: proc "contextless" (inv: ^Inventory, plan: Ext_Resize_Plan) {
    if inv == nil do return
    ext := &inv.extensions[plan.ext_idx]

    if plan.new_cap > plan.old_cap {
        if plan.old_cap == 0 {
            ext.slot_offset = u32(plan.old_slots_len)
            for i in plan.old_slots_len ..< plan.new_slots_len {
                inv.slots[i] = {}
            }
        } else {
            off := int(ext.slot_offset)
            tail := off + int(plan.old_cap)
            delta := int(plan.new_cap - plan.old_cap)
            if tail < plan.old_slots_len {
                copy(inv.slots[off + int(plan.new_cap):], inv.slots[tail:plan.old_slots_len])
            }
            for i in tail ..< tail + delta {
                inv.slots[i] = {}
            }
            thresh := u32(tail)
            d := u32(delta)
            for &e in inv.extensions {
                if e.id != plan.id && e.slot_cap > 0 && e.slot_offset >= thresh {
                    e.slot_offset += d
                }
            }
        }
        ext.slot_cap = plan.new_cap
    }

    if plan.new_masks_aligned > plan.old_masks_aligned {
        if plan.old_masks_aligned == 0 {
            ext.masks_offset = u32(plan.old_blob_len)
            for i in plan.old_blob_len ..< plan.new_blob_len {
                inv.blob[i] = 0
            }
        } else {
            m_tail := int(ext.masks_offset) + plan.old_masks_aligned
            delta := plan.new_masks_aligned - plan.old_masks_aligned
            blob_shift_right(inv, m_tail, delta, plan.old_blob_len)
        }
        def_mask := ext.accept_mask
        ptr := ([^]ct.Slot_Accept_Mask)(raw_data(inv.blob[ext.masks_offset:]))
        for i in int(plan.old_cap) ..< int(plan.new_cap) {
            ptr[i] = def_mask
        }
    }
}

op_finish_resize_extension :: proc "contextless" (inv: ^Inventory, plan: Ext_Resize_Plan) {
    if inv == nil do return
    ext := &inv.extensions[plan.ext_idx]
    ext.slot_count = min(plan.new_active, ext.slot_cap)
    if inv.selected_ext == plan.id && inv.selected_local >= ext.slot_count {
        inv.selected_local = 0
    }
    if .Mark_Craft_Dirty in ext.flags do inv.craft_dirty = true
    inv.version += 1
}

op_plan_ext_data :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id, new_size: u32) -> (plan: Ext_Blob_Data_Plan, ok: bool) {
    idx := find_ext_index(inv, id)
    if idx < 0 do return {}, false
    ext := inv.extensions[idx]
    old_cap := align_up_blob(int(ext.data_len))
    new_cap := align_up_blob(int(new_size))
    old_blob_len := len(inv.blob)
    new_blob_len := old_blob_len + (new_cap - old_cap)
    off := ext.data_offset if old_cap > 0 else (u32(old_blob_len) if new_cap > 0 else u32(0))

    return Ext_Blob_Data_Plan{
        ext_idx         = idx,
        new_size        = new_size,
        old_blob_len    = old_blob_len,
        new_blob_len    = new_blob_len,
        old_aligned_cap = old_cap,
        new_aligned_cap = new_cap,
        data_off        = off,
    }, true
}

op_shift_ext_data_shrink :: proc "contextless" (inv: ^Inventory, plan: Ext_Blob_Data_Plan) {
    if inv == nil || plan.new_aligned_cap >= plan.old_aligned_cap do return
    rm := plan.old_aligned_cap - plan.new_aligned_cap
    blob_shift_left(inv, int(plan.data_off) + plan.new_aligned_cap, rm, plan.old_blob_len, ct.INVALID_EXT_ID)
}

op_shift_ext_data_grow :: proc "contextless" (inv: ^Inventory, plan: Ext_Blob_Data_Plan) {
    if inv == nil || plan.new_aligned_cap <= plan.old_aligned_cap do return
    if plan.old_aligned_cap == 0 {
        for i in plan.old_blob_len ..< plan.new_blob_len {
            inv.blob[i] = 0
        }
    } else {
        tail := int(plan.data_off) + plan.old_aligned_cap
        delta := plan.new_aligned_cap - plan.old_aligned_cap
        blob_shift_right(inv, tail, delta, plan.old_blob_len)
    }
}

op_commit_ext_data :: proc "contextless" (
inv: ^Inventory,
plan: Ext_Blob_Data_Plan,
zero_init: bool,
src_bytes: []u8 = nil,
) -> []u8 {
    if inv == nil do return nil
    ext := &inv.extensions[plan.ext_idx]
    ext.data_len = plan.new_size
    ext.data_offset = plan.data_off if plan.new_size > 0 else u32(0)
    if plan.new_size == 0 do return nil

    dst := inv.blob[ext.data_offset : int(ext.data_offset) + int(plan.new_size)]
    if len(src_bytes) > 0 {
        n := min(len(src_bytes), len(dst))
        copy(dst[:n], src_bytes[:n])
    } else if zero_init {
        for &b in dst do b = 0
    }
    return dst
}

// --- 2. Доступ к расширениям и типизированным данным ---

inventory_get_ext :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id) -> (^ct.Inventory_Extension, bool) {
    idx := find_ext_index(inv, id)
    if idx < 0 do return nil, false
    return &inv.extensions[idx], true
}

inventory_ext_name :: proc "contextless" (inv: ^Inventory, ext: ^ct.Inventory_Extension) -> string {
    if inv == nil || ext == nil || ext.name_len == 0 do return ""
    end := int(ext.name_offset) + int(ext.name_len)
    if end > len(inv.blob) do return ""
    return string(inv.blob[ext.name_offset:end])
}

inventory_find_extension_by_name :: proc "contextless" (inv: ^Inventory, name: string) -> (ct.Ext_Id, bool) {
    if inv == nil || len(name) == 0 do return ct.INVALID_EXT_ID, false
    for &e in inv.extensions {
        if inventory_ext_name(inv, &e) == name do return e.id, true
    }
    return ct.INVALID_EXT_ID, false
}

inventory_find_first_by_kind :: proc "contextless" (inv: ^Inventory, kind: ct.Ext_Kind) -> (ct.Ext_Id, bool) {
    if inv == nil do return ct.INVALID_EXT_ID, false
    for e in inv.extensions {
        if e.kind == kind do return e.id, true
    }
    return ct.INVALID_EXT_ID, false
}

inventory_ext_slots :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id, active_only := true) -> []ct.Item_Slot {
    idx := find_ext_index(inv, id)
    if idx < 0 do return nil
    ext := inv.extensions[idx]
    cnt := int(ext.slot_count) if active_only else int(ext.slot_cap)
    if cnt == 0 do return nil
    start := int(ext.slot_offset)
    end := start + cnt
    if end > len(inv.slots) do return nil
    return inv.slots[start:end]
}

inventory_ext_get_data :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id) -> []u8 {
    idx := find_ext_index(inv, id)
    if idx < 0 do return nil
    ext := inv.extensions[idx]
    if ext.data_len == 0 do return nil
    end := int(ext.data_offset) + int(ext.data_len)
    if end > len(inv.blob) do return nil
    return inv.blob[ext.data_offset:end]
}

inventory_ext_get_typed :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id, $T: typeid) -> (^T, bool) {
    raw := inventory_ext_get_data(inv, id)
    if len(raw) < size_of(T) do return nil, false
    return (^T)(raw_data(raw)), true
}

inventory_ext_set_slot_mask :: proc "contextless" (
inv: ^Inventory,
id: ct.Ext_Id,
local_idx: u16,
mask: ct.Slot_Accept_Mask,
) -> bool {
    idx := find_ext_index(inv, id)
    if idx < 0 do return false
    masks, ok := ext_masks_slice(inv, &inv.extensions[idx])
    if !ok || int(local_idx) >= len(masks) do return false
    masks[local_idx] = mask
    return true
}

inventory_set_extension_active_count :: proc "contextless" (inv: ^Inventory, id: ct.Ext_Id, active: u16) -> bool {
    idx := find_ext_index(inv, id)
    if idx < 0 do return false
    ext := &inv.extensions[idx]
    ext.slot_count = min(active, ext.slot_cap)
    return true
}

// --- 3. Адресация и совместимость слотов ---

inventory_to_flat :: proc "contextless" (inv: ^Inventory, ref: ct.Slot_Ref) -> (flat_idx: int, ok: bool) {
    idx := find_ext_index(inv, ref.ext)
    if idx < 0 do return -1, false
    ext := inv.extensions[idx]
    if ref.index >= ext.slot_cap do return -1, false
    flat_idx = int(ext.slot_offset) + int(ref.index)
    if flat_idx < 0 || flat_idx >= len(inv.slots) do return -1, false
    return flat_idx, true
}

inventory_from_flat :: proc "contextless" (inv: ^Inventory, flat_idx: int) -> (ref: ct.Slot_Ref, ext_idx: int, ok: bool) {
    if inv == nil || flat_idx < 0 || flat_idx >= len(inv.slots) do return {}, -1, false
    u_idx := u32(flat_idx)
    for e, i in inv.extensions {
        if e.slot_cap == 0 do continue
        if u_idx >= e.slot_offset && u_idx < e.slot_offset + u32(e.slot_cap) {
            return ct.Slot_Ref{ext = e.id, index = u16(u_idx - e.slot_offset)}, i, true
        }
    }
    return {}, -1, false
}

inventory_get_slot_meta :: proc "contextless" (inv: ^Inventory, flat_idx: int) -> (meta: ct.Slot_Meta, ok: bool) {
    ref, ext_idx, found := inventory_from_flat(inv, flat_idx)
    if !found do return {}, false
    ext := &inv.extensions[ext_idx]

    mask := ext.accept_mask
    if masks, m_ok := ext_masks_slice(inv, ext); m_ok && int(ref.index) < len(masks) {
        mask = masks[ref.index]
    }
    return ct.Slot_Meta{
        region      = kind_to_region(ext.kind),
        ext_id      = ext.id,
        local_index = ref.index,
        accept_mask = mask,
    }, true
}

inventory_unlocked_capacities :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
) -> (artifact_slots: int, backpack_storage: int) {
    if inv == nil do return 0, 0
    for e in inv.extensions {
        if e.kind == .Artifact {
            artifact_slots = int(e.aux[0])
            break
        }
    }
    for e in inv.extensions {
        if (.Provides_Capacity not_in e.flags) || (.Unlocked not_in e.flags) do continue
        for local in 0 ..< int(e.slot_count) {
            s := inv.slots[int(e.slot_offset) + local]
            if slot_is_empty(s) do continue
            if def, ok := lookup_item_def(view, s.item_id); ok {
                artifact_slots += int(def.artifact_slots_bonus)
                backpack_storage += int(def.backpack_slots)
            }
        }
    }
    return max(artifact_slots, 0), max(backpack_storage, 0)
}

inventory_sync_capacities_in_place :: proc "contextless" (inv: ^Inventory, view: ct.Item_Read_View) {
    if inv == nil do return
    art_cap, bag_cap := inventory_unlocked_capacities(inv, view)
    for &e in inv.extensions {
        #partial switch e.kind {
        case .Artifact:
            take := min(art_cap, int(e.slot_cap))
            e.slot_count = u16(take)
            art_cap -= take
        case .Backpack_Storage:
            take := min(bag_cap, int(e.slot_cap))
            e.slot_count = u16(take)
            bag_cap -= take
        }
    }
}

op_plan_sync_capacities :: proc "contextless" (inv: ^Inventory, view: ct.Item_Read_View) -> (plan: Capacity_Sync_Plan) {
    if inv == nil do return {}
    art_cap, bag_cap := inventory_unlocked_capacities(inv, view)
    if art_id, ok := inventory_find_first_by_kind(inv, .Artifact); ok {
        if ext, e_ok := inventory_get_ext(inv, art_id); e_ok {
            plan.art_id = art_id
            plan.art_target = u16(art_cap)
            plan.art_grow = art_cap > int(ext.slot_cap)
        }
    }
    if bag_id, ok := inventory_find_first_by_kind(inv, .Backpack_Storage); ok {
        if ext, e_ok := inventory_get_ext(inv, bag_id); e_ok {
            plan.bag_id = bag_id
            plan.bag_target = u16(bag_cap)
            plan.bag_grow = bag_cap > int(ext.slot_cap)
        }
    }
    return plan
}

inventory_slot_is_unlocked :: proc "contextless" (inv: ^Inventory, flat_idx: int) -> bool {
    ref, ext_idx, found := inventory_from_flat(inv, flat_idx)
    if !found do return false
    ext := inv.extensions[ext_idx]
    return (.Unlocked in ext.flags) && (ref.index < ext.slot_count)
}

inventory_can_place_in_slot :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
flat_idx: int,
item: ct.Item_Slot,
predicate: ct.Slot_Predicate_Proc = nil,
) -> bool {
    if slot_is_empty(item) do return true
    ref, ext_idx, found := inventory_from_flat(inv, flat_idx)
    if !found do return false
    ext := &inv.extensions[ext_idx]

    if (.Unlocked not_in ext.flags) || (.Read_Only in ext.flags) do return false
    if ref.index >= ext.slot_count do return false

    if predicate != nil {
        ext_data := inventory_ext_get_data(inv, ext.id)
        if !predicate(ext.kind, ext.id, ref.index, item, ext_data, ext.aux, view) {
            return false
        }
    }

    mask := ext.accept_mask
    if masks, m_ok := ext_masks_slice(inv, ext); m_ok && int(ref.index) < len(masks) {
        mask = masks[ref.index]
    }

    def, def_found := lookup_item_def(view, item.item_id)
    if !def_found {
        return ext.kind == .Hotbar || ext.kind == .Main || ext.kind == .Container
    }
    return (def.slot_tags & mask) != {}
}

// --- 4. Операции со слотами (без аллокаций) ---

@(private = "file")
ext_effective_max_stack :: #force_inline proc "contextless" (
ext: ct.Inventory_Extension,
view: ct.Item_Read_View,
item: ct.Item_Slot,
fallback: u16,
) -> u16 {
    if item.meta > 0 || (.No_Stack in ext.flags) do return 1
    cap_stack := item_max_stack(view, item.item_id, fallback)
    if ext.max_stack_override > 0 {
        cap_stack = min(cap_stack, ext.max_stack_override)
    }
    return max(cap_stack, u16(1))
}

@(private = "file")
next_auto_insert_ext :: proc "contextless" (
inv: ^Inventory,
has_prev: bool,
prev_prio: i16,
prev_idx: int,
) -> (best_idx: int, ok: bool) {
    best_idx = -1
    best_prio: i16 = 0
    for e, i in inv.extensions {
        if (.Auto_Insert not_in e.flags) || (.Unlocked not_in e.flags) || (.Read_Only in e.flags) do continue
        if e.slot_count == 0 do continue
        if has_prev {
            if e.priority > prev_prio || (e.priority == prev_prio && i <= prev_idx) do continue
        }
        if best_idx < 0 || e.priority > best_prio {
            best_idx = i
            best_prio = e.priority
        }
    }
    return best_idx, best_idx >= 0
}

@(private = "file")
try_add_into_ext :: proc "contextless" (
inv: ^Inventory,
ext_idx: int,
view: ct.Item_Read_View,
probe: ct.Item_Slot,
rem: ^u16,
fallback_max_stack: u16,
fill_empty: bool,
predicate: ct.Slot_Predicate_Proc,
) {
    ext := inv.extensions[ext_idx]
    cap_stack := ext_effective_max_stack(ext, view, probe, fallback_max_stack)

    for local in 0 ..< int(ext.slot_count) {
        if rem^ == 0 do break
        flat := int(ext.slot_offset) + local
        s := &inv.slots[flat]

        if !fill_empty {
            if slots_can_stack(s^, probe) && s.count < cap_stack {
                add := min(rem^, cap_stack - s.count)
                s.count += add
                rem^ -= add
                if .Mark_Craft_Dirty in ext.flags do inv.craft_dirty = true
            }
        } else if slot_is_empty(s^) {
            if !inventory_can_place_in_slot(inv, view, flat, probe, predicate) do continue
            add := min(rem^, cap_stack)
            s^ = ct.Item_Slot{
                item_id    = probe.item_id,
                count      = add,
                durability = probe.durability,
                meta       = probe.meta,
            }
            rem^ -= add
            if .Mark_Craft_Dirty in ext.flags do inv.craft_dirty = true
        }
    }
}

inventory_add_item :: proc "contextless" (
inv: ^Inventory,
item_id: u16,
count: u16,
durability: u16 = 0,
meta: u16 = 0,
max_stack: u16 = DEFAULT_MAX_STACK,
view: ct.Item_Read_View = {},
predicate: ct.Slot_Predicate_Proc = nil,
) -> (remaining: u16) {
    if inv == nil || item_id == 0 || count == 0 do return count
    rem := count
    probe := ct.Item_Slot{item_id = item_id, count = 1, durability = durability, meta = meta}

    has_prev := false
    prev_prio: i16 = 0
    prev_idx := -1
    for rem > 0 {
        ext_idx, ok := next_auto_insert_ext(inv, has_prev, prev_prio, prev_idx)
        if !ok do break
        try_add_into_ext(inv, ext_idx, view, probe, &rem, max_stack, false, predicate)
        has_prev = true
        prev_prio = inv.extensions[ext_idx].priority
        prev_idx = ext_idx
    }

    has_prev = false
    prev_prio = 0
    prev_idx = -1
    for rem > 0 {
        ext_idx, ok := next_auto_insert_ext(inv, has_prev, prev_prio, prev_idx)
        if !ok do break
        try_add_into_ext(inv, ext_idx, view, probe, &rem, max_stack, true, predicate)
        has_prev = true
        prev_prio = inv.extensions[ext_idx].priority
        prev_idx = ext_idx
    }
    return rem
}

inventory_remove_from_slot :: proc "contextless" (inv: ^Inventory, flat_idx: int, count: u16) -> (removed: u16) {
    if inv == nil || flat_idx < 0 || flat_idx >= len(inv.slots) do return 0
    _, ext_idx, found := inventory_from_flat(inv, flat_idx)
    if found && (.Read_Only in inv.extensions[ext_idx].flags) do return 0

    s := &inv.slots[flat_idx]
    if slot_is_empty(s^) do return 0

    take := s.count if count == 0 else min(count, s.count)
    s.count -= take
    if s.count == 0 do s^ = {}

    if found && (.Mark_Craft_Dirty in inv.extensions[ext_idx].flags) {
        inv.craft_dirty = true
    }
    return take
}

inventory_apply_action :: proc "contextless" (
inv: ^Inventory,
action: ct.Inventory_Action,
src_slot, dst_slot, count: u16,
max_stack: u16 = DEFAULT_MAX_STACK,
view: ct.Item_Read_View = {},
predicate: ct.Slot_Predicate_Proc = nil,
) -> (changed_src: bool, changed_dst: bool) {
    if inv == nil || int(src_slot) >= len(inv.slots) do return false, false
    _, src_ext_idx, src_ok := inventory_from_flat(inv, int(src_slot))
    if !src_ok do return false, false
    src_ext := inv.extensions[src_ext_idx]
    if (.Unlocked not_in src_ext.flags) || (.Read_Only in src_ext.flags) do return false, false

    src := &inv.slots[src_slot]
    if slot_is_empty(src^) do return false, false

    switch action {
    case .Drop:
        if .Drop_Locked in src_ext.flags do return false, false
        return inventory_remove_from_slot(inv, int(src_slot), count) > 0, false

    case .Swap_Or_Merge:
        if src_slot == dst_slot || int(dst_slot) >= len(inv.slots) do return false, false
        _, dst_ext_idx, dst_ok := inventory_from_flat(inv, int(dst_slot))
        if !dst_ok do return false, false
        dst_ext := inv.extensions[dst_ext_idx]

        if !inventory_can_place_in_slot(inv, view, int(dst_slot), src^, predicate) do return false, false

        dst := &inv.slots[dst_slot]
        cap_stack := ext_effective_max_stack(dst_ext, view, src^, max_stack)

        if slot_is_empty(dst^) {
            dst^ = src^
            src^ = {}
        } else if slots_can_stack(src^, dst^) && dst.count < cap_stack {
            move := min(src.count, cap_stack - dst.count)
            dst.count += move
            src.count -= move
            if src.count == 0 do src^ = {}
        } else {
            if !inventory_can_place_in_slot(inv, view, int(src_slot), dst^, predicate) do return false, false
            src^, dst^ = dst^, src^
        }

        if (.Mark_Craft_Dirty in src_ext.flags) || (.Mark_Craft_Dirty in dst_ext.flags) {
            inv.craft_dirty = true
        }
        return true, true

    case .Split_Half:
        if src_slot == dst_slot || int(dst_slot) >= len(inv.slots) do return false, false
        if src.count < 2 || src.meta > 0 do return false, false
        _, dst_ext_idx, dst_ok := inventory_from_flat(inv, int(dst_slot))
        if !dst_ok do return false, false
        dst_ext := inv.extensions[dst_ext_idx]

        if !inventory_can_place_in_slot(inv, view, int(dst_slot), src^, predicate) do return false, false

        dst := &inv.slots[dst_slot]
        half := src.count / 2
        cap_stack := ext_effective_max_stack(dst_ext, view, src^, max_stack)

        if slot_is_empty(dst^) {
            dst^ = src^
            dst.count = half
            src.count -= half
        } else if slots_can_stack(src^, dst^) && dst.count < cap_stack {
            move := min(half, cap_stack - dst.count)
            if move == 0 do return false, false
            dst.count += move
            src.count -= move
        } else {
            return false, false
        }

        if (.Mark_Craft_Dirty in src_ext.flags) || (.Mark_Craft_Dirty in dst_ext.flags) {
            inv.craft_dirty = true
        }
        return true, true
    }
    return false, false
}

inventory_transfer_between :: proc "contextless" (
src_inv: ^Inventory, src_flat: int,
dst_inv: ^Inventory, dst_flat: int,
count: u16 = 0,
max_stack: u16 = DEFAULT_MAX_STACK,
view: ct.Item_Read_View = {},
predicate: ct.Slot_Predicate_Proc = nil,
) -> (moved: u16) {
    if src_inv == nil || dst_inv == nil do return 0
    if src_inv == dst_inv {
        ok_s, _ := inventory_apply_action(src_inv, .Swap_Or_Merge, u16(src_flat), u16(dst_flat), count, max_stack, view, predicate)
        return 1 if ok_s else 0
    }
    if src_flat < 0 || src_flat >= len(src_inv.slots) do return 0
    if dst_flat < 0 || dst_flat >= len(dst_inv.slots) do return 0

    _, s_ext_i, s_ok := inventory_from_flat(src_inv, src_flat)
    _, d_ext_i, d_ok := inventory_from_flat(dst_inv, dst_flat)
    if !s_ok || !d_ok do return 0

    s_ext := src_inv.extensions[s_ext_i]
    d_ext := dst_inv.extensions[d_ext_i]
    if (.Unlocked not_in s_ext.flags) || (.Read_Only in s_ext.flags) do return 0

    src := &src_inv.slots[src_flat]
    if slot_is_empty(src^) do return 0
    if !inventory_can_place_in_slot(dst_inv, view, dst_flat, src^, predicate) do return 0

    want := src.count if count == 0 else min(count, src.count)
    dst := &dst_inv.slots[dst_flat]
    cap_stack := ext_effective_max_stack(d_ext, view, src^, max_stack)

    if slot_is_empty(dst^) {
        put := min(want, cap_stack)
        dst^ = src^
        dst.count = put
        src.count -= put
        if src.count == 0 do src^ = {}
        moved = put
    } else if slots_can_stack(src^, dst^) && dst.count < cap_stack {
        put := min(want, cap_stack - dst.count)
        dst.count += put
        src.count -= put
        if src.count == 0 do src^ = {}
        moved = put
    } else {
        return 0
    }

    if moved > 0 {
        if .Mark_Craft_Dirty in s_ext.flags do src_inv.craft_dirty = true
        if .Mark_Craft_Dirty in d_ext.flags do dst_inv.craft_dirty = true
    }
    return moved
}

inventory_give_starter_kit :: proc "contextless" (inv: ^Inventory, stone_id := u16(1), dirt_id := u16(2)) {
    inventory_add_item(inv, stone_id, 16)
    inventory_add_item(inv, dirt_id, 8)
}

// --- 5. Крафт, статистика, активная рука ---

inventory_collect_craft_inputs :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
out_components: []ct.Component_Input,
) -> int {
    if inv == nil do return 0
    written := 0
    for e in inv.extensions {
        if (.Craft_Source not_in e.flags) || (.Unlocked not_in e.flags) do continue
        for i in 0 ..< int(e.slot_count) {
            if written >= len(out_components) do return written
            s := inv.slots[int(e.slot_offset) + i]
            if slot_is_empty(s) do continue
            def, ok := lookup_item_def(view, s.item_id)
            if !ok || def.material_id == 0 do continue

            out_components[written] = ct.Component_Input{
                id     = def.material_id,
                weight = f32(s.count),
            }
            written += 1
        }
    }
    return written
}

inventory_consume_craft_inputs :: proc "contextless" (inv: ^Inventory, count_per_slot: u16 = 1) -> bool {
    if inv == nil || count_per_slot == 0 do return false
    any_consumed := false
    for e in inv.extensions {
        if (.Craft_Source not_in e.flags) || (.Unlocked not_in e.flags) do continue
        for i in 0 ..< int(e.slot_count) {
            idx := int(e.slot_offset) + i
            if !slot_is_empty(inv.slots[idx]) {
                if inventory_remove_from_slot(inv, idx, count_per_slot) > 0 {
                    any_consumed = true
                }
            }
        }
    }
    return any_consumed
}

inventory_count_item :: proc "contextless" (inv: ^Inventory, item_id: u16) -> u32 {
    if inv == nil || item_id == 0 do return 0
    total: u32 = 0
    for e in inv.extensions {
        if (.Count_For_Craft not_in e.flags) || (.Unlocked not_in e.flags) do continue
        for i in 0 ..< int(e.slot_count) {
            s := inv.slots[int(e.slot_offset) + i]
            if !slot_is_empty(s) && s.item_id == item_id {
                total += u32(s.count)
            }
        }
    }
    return total
}

inventory_check_blueprint :: proc "contextless" (
inv: ^Inventory,
bp: ct.Craft_Blueprint_Def,
) -> (craftable: bool, satisfied_ingredients: int) {
    if inv == nil || len(bp.ingredients) == 0 do return false, 0
    craftable = true
    for req in bp.ingredients {
        if inventory_count_item(inv, req.item_id) >= u32(req.count) {
            satisfied_ingredients += 1
        } else {
            craftable = false
        }
    }
    return craftable, satisfied_ingredients
}

@(private = "file")
accumulate_slot_phenomena :: proc "contextless" (
slot: ct.Item_Slot,
view: ct.Item_Read_View,
sheet: ^ct.Character_Stat_Sheet,
) {
    if slot_is_empty(slot) do return

    if slot.meta > 0 && int(slot.meta) < len(view.instances) {
        inst := view.instances[slot.meta]
        for j in 0 ..< 24 {
            sheet.equipped_phenomena[j] += inst.phenomena[j]
        }
    } else if def, ok := lookup_item_def(view, slot.item_id); ok {
        for j in 0 ..< 24 {
            sheet.equipped_phenomena[j] += def.base_phenomena[j]
        }
    }

    if def, ok := lookup_item_def(view, slot.item_id); ok {
        if def.dig_power > sheet.dig_power do sheet.dig_power = def.dig_power
        if def.dig_tier > sheet.dig_tier do sheet.dig_tier = def.dig_tier
    }
}

inventory_compute_stat_sheet :: proc "contextless" (
inv: ^Inventory,
base: ct.Entity_Stats,
view: ct.Item_Read_View,
) -> ct.Character_Stat_Sheet {
    sheet := ct.Character_Stat_Sheet{
        base              = base,
        attack_speed_mult = 1.0,
        cast_speed_mult   = 1.0,
        dig_power         = 1.0,
    }
    if inv == nil do return sheet

    art_slots, bag_slots := inventory_unlocked_capacities(inv, view)
    sheet.unlocked_artifact_slots = u16(art_slots)
    sheet.unlocked_backpack_slots = u16(bag_slots)

    for e in inv.extensions {
        if (.Equip_Stats not_in e.flags) || (.Unlocked not_in e.flags) do continue
        for i in 0 ..< int(e.slot_count) {
            accumulate_slot_phenomena(inv.slots[int(e.slot_offset) + i], view, &sheet)
        }
    }

    if sel_idx := find_ext_index(inv, inv.selected_ext); sel_idx >= 0 {
        sel_ext := inv.extensions[sel_idx]
        if (.Equip_Stats not_in sel_ext.flags) && (.Unlocked in sel_ext.flags) && inv.selected_local < sel_ext.slot_count {
            accumulate_slot_phenomena(inv.slots[int(sel_ext.slot_offset) + int(inv.selected_local)], view, &sheet)
        }
    }

    p := &sheet.equipped_phenomena
    sheet.armor              = p[ct.Phenomenon_Kind.Structural_Integrity] * 0.45 + p[ct.Phenomenon_Kind.Living_Chitin] * 0.30
    sheet.poise_damping      = p[ct.Phenomenon_Kind.Impact_Damping] * 0.60 + p[ct.Phenomenon_Kind.Ambient_Resilience] * 0.25
    sheet.melee_power        = p[ct.Phenomenon_Kind.Structural_Integrity] * 0.35 + p[ct.Phenomenon_Kind.Crushing_Inertia] * 0.50 + p[ct.Phenomenon_Kind.Harmonic_Edge] * 0.40
    sheet.armor_cleave       = p[ct.Phenomenon_Kind.Armor_Cleaving] * 0.80 + p[ct.Phenomenon_Kind.Mana_Fracture] * 0.50
    sheet.equip_load         = p[ct.Phenomenon_Kind.Crushing_Inertia] * 0.40 + p[ct.Phenomenon_Kind.Structural_Integrity] * 0.15
    sheet.attack_speed_mult  = clamp(1.0 + (p[ct.Phenomenon_Kind.Swift_Handling] - sheet.equip_load * 0.25) * 0.005, 0.50, 2.50)

    sheet.mana_conductivity  = p[ct.Phenomenon_Kind.Thaumic_Potential] * 0.50 + p[ct.Phenomenon_Kind.Flux_Channeling] * 0.70 + p[ct.Phenomenon_Kind.Runic_Conductance] * 0.40
    sheet.mana_reserve_bonus = p[ct.Phenomenon_Kind.Aetheric_Reservoir] * 1.50
    sheet.cast_speed_mult    = clamp(1.0 + p[ct.Phenomenon_Kind.Spell_Acceleration] * 0.008, 0.60, 2.50)
    sheet.elemental_ward     = p[ct.Phenomenon_Kind.Elemental_Insulation] * 0.75 + p[ct.Phenomenon_Kind.Thermal_Quench] * 0.45
    sheet.life_leech         = p[ct.Phenomenon_Kind.Vampiric_Draw] * 0.25 + p[ct.Phenomenon_Kind.Symbiotic_Affinity] * 0.15
    sheet.dig_power         *= clamp(1.0 + (p[ct.Phenomenon_Kind.Armor_Cleaving] + p[ct.Phenomenon_Kind.Harmonic_Edge]) * 0.006, 1.0, 5.0)
    return sheet
}

inventory_select_hotbar :: proc "contextless" (inv: ^Inventory, local_idx: u16) -> bool {
    id, ok := inventory_find_first_by_kind(inv, .Hotbar)
    if !ok do return false
    ext, _ := inventory_get_ext(inv, id)
    if local_idx >= ext.slot_count do return false
    inv.selected_ext = id
    inv.selected_local = local_idx
    return true
}

inventory_get_active_hand_item :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
) -> (slot: ct.Item_Slot, def: ct.Item_Def, ok: bool) {
    if inv == nil do return {}, {}, false

    if flat, f_ok := inventory_to_flat(inv, {inv.selected_ext, inv.selected_local}); f_ok {
        s := inv.slots[flat]
        if !slot_is_empty(s) {
            d, found := lookup_item_def(view, s.item_id)
            return s, d, found
        }
    }

    for &e in inv.extensions {
        if e.kind != .Body || (.Unlocked not_in e.flags) do continue
        masks, has_masks := ext_masks_slice(inv, &e)
        for i in 0 ..< int(e.slot_count) {
            mask := masks[i] if (has_masks && i < len(masks)) else e.accept_mask
            if (.Main_Hand in mask) || (.Off_Hand in mask) {
                s := inv.slots[int(e.slot_offset) + i]
                if !slot_is_empty(s) {
                    d, found := lookup_item_def(view, s.item_id)
                    return s, d, found
                }
            }
        }
    }
    return {}, {}, false
}

// --- 6. Фаза RUN (потоковые ячейки из Contracts, ноль аллокаций) ---

branch_run :: proc "contextless" (
state: ^Inventory_Branch_State,
view: ct.Item_Read_View,
action_cells: []ct.Inventory_Action_Cell,
pickup_cells: []ct.Inventory_Pickup_Cell,
out_pickup_results: []ct.Inventory_Pickup_Result_Cell,
out_hand_summaries: []ct.Active_Hand_Summary_Cell,
) -> (pickup_written: int, hand_written: int) {
    if state == nil || !state.initialized do return 0, 0
    invs := state.inventories
    pred := state.slot_predicate

    // Стадия 1: действия игрока (перекладывание/разделение/выброс) + пересчёт вместимости на месте
    for c in action_cells {
        eid := int(c.entity)
        if eid < 0 || eid >= len(invs) do continue
        cs, cd := inventory_apply_action(&invs[eid], c.action, c.src_slot, c.dst_slot, c.count, DEFAULT_MAX_STACK, view, pred)
        if cs || cd {
            inventory_sync_capacities_in_place(&invs[eid], view)
        }
    }

    // Стадия 2: подбор предметов -> публикация остатка в выходную ячейку
    for c in pickup_cells {
        eid := int(c.entity)
        if eid < 0 || eid >= len(invs) do continue
        rem := inventory_add_item(&invs[eid], c.item_id, c.count, c.durability, c.meta, DEFAULT_MAX_STACK, view, pred)
        if pickup_written < len(out_pickup_results) {
            out_pickup_results[pickup_written] = ct.Inventory_Pickup_Result_Cell{
                entity    = c.entity,
                item_id   = c.item_id,
                remaining = rem,
            }
            pickup_written += 1
        }
    }

    // Стадия 3: публикация компактной сводки активной руки для копания/строительства
    for &inv, eid in invs {
        if hand_written >= len(out_hand_summaries) do break
        slot, def, has := inventory_get_active_hand_item(&inv, view)
        out_hand_summaries[hand_written] = ct.Active_Hand_Summary_Cell{
            entity      = ct.Entity(eid),
            dig_power   = def.dig_power if has else 1.0,
            item_id     = slot.item_id,
            count       = slot.count,
            meta        = slot.meta,
            place_block = def.place_block if has else 0,
            dig_tier    = def.dig_tier if has else 0,
            has_item    = 1 if has else 0,
        }
        hand_written += 1
    }

    return pickup_written, hand_written
}


op_restore_ext_metadata :: proc "contextless" (
p_inv: ^Inventory,
assigned_id: ct.Ext_Id,
saved_id: ct.Ext_Id,
saved_count: u16,
) {
    if p_inv == nil do return
    if idx := find_ext_index(p_inv, assigned_id); idx >= 0 {
        p_inv.extensions[idx].id = saved_id
        p_inv.extensions[idx].slot_count = min(saved_count, p_inv.extensions[idx].slot_cap)
    }
}

op_restore_inv_header :: proc "contextless" (
p_inv: ^Inventory,
next_ext_id: u32,
selected_ext: ct.Ext_Id,
selected_local: u16,
) {
    if p_inv == nil do return
    p_inv.next_ext_id = max(next_ext_id, u32(1))
    p_inv.selected_ext = selected_ext
    p_inv.selected_local = selected_local
}