package profiles

import ct "../contracts"

is_valid_nickname :: proc "contextless" (nick: string) -> bool {
    if len(nick) < 2 || len(nick) > 24 do return false
    for i in 0 ..< len(nick) {
        c := nick[i]
        ok := (c >= 'a' && c <= 'z') ||
        (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') ||
        c == '_' || c == '-'
        if !ok do return false
    }
    return true
}

ecs_stats_to_save :: proc "contextless" (s: ct.Entity_Stats) -> Profile_Stats_Save {
    return Profile_Stats_Save{
        hp = s.hp, max_hp = s.max_hp,
        stamina = s.stamina, max_stamina = s.max_stamina,
        hunger = s.hunger, max_hunger = s.max_hunger,
        oxygen = s.oxygen, max_oxygen = s.max_oxygen,
        level = s.level, xp = s.xp,
    }
}

save_to_ecs_stats :: proc "contextless" (s: Profile_Stats_Save) -> ct.Entity_Stats {
    return ct.Entity_Stats{
        hp          = s.hp,
        max_hp      = s.max_hp if s.max_hp > 0 else 100,
        stamina     = s.stamina,
        max_stamina = s.max_stamina if s.max_stamina > 0 else 100,
        hunger      = s.hunger,
        max_hunger  = s.max_hunger if s.max_hunger > 0 else 100,
        oxygen      = s.oxygen,
        max_oxygen  = s.max_oxygen if s.max_oxygen > 0 else 100,
        level       = s.level if s.level > 0 else 1,
        xp          = s.xp,
    }
}

ecs_stats_to_net :: proc "contextless" (s: ct.Entity_Stats) -> ct.Player_Stats {
    return ct.Player_Stats{
        hp = s.hp, max_hp = s.max_hp,
        stamina = s.stamina, max_stamina = s.max_stamina,
        hunger = s.hunger, max_hunger = s.max_hunger,
        oxygen = s.oxygen, max_oxygen = s.max_oxygen,
        level = s.level, xp = s.xp,
    }
}

op_count_nonempty_items :: proc "contextless" (player_inv: ^ct.Inventory) -> int {
    if player_inv == nil do return 0
    count := 0
    for slot in player_inv.slots {
        if slot.item_id != 0 && slot.count != 0 do count += 1
    }
    return count
}

op_fill_items_for_save :: proc "contextless" (player_inv: ^ct.Inventory, dst: []Profile_Item_Save) {
    if player_inv == nil do return
    w := 0
    for slot, idx in player_inv.slots {
        if w >= len(dst) do break
        if slot.item_id != 0 && slot.count != 0 {
            dst[w] = Profile_Item_Save{
                slot       = u16(idx),
                item_id    = slot.item_id,
                count      = slot.count,
                durability = slot.durability,
                meta       = slot.meta,
            }
            w += 1
        }
    }
}

op_ext_save_sizes :: proc "contextless" (player_inv: ^ct.Inventory, idx: int) -> (name_len, masks_len, data_len: int) {
    if player_inv == nil || idx < 0 || idx >= len(player_inv.extensions) do return 0, 0, 0
    e := player_inv.extensions[idx]
    name_len = int(e.name_len)
    if (.Per_Slot_Masks in e.flags) && e.slot_cap > 0 {
        masks_len = int(e.slot_cap)
    }
    data_len = int(e.data_len)
    return
}

op_fill_ext_for_save :: proc "contextless" (
player_inv: ^ct.Inventory,
idx: int,
dst: ^Profile_Ext_Save,
name_buf: []u8,
masks_buf: []u32,
data_buf: []u8,
) {
    if player_inv == nil || dst == nil || idx < 0 || idx >= len(player_inv.extensions) do return
    e := player_inv.extensions[idx]

    name_str := ""
    if len(name_buf) > 0 && int(e.name_offset) + len(name_buf) <= len(player_inv.blob) {
        copy(name_buf, player_inv.blob[e.name_offset : int(e.name_offset) + len(name_buf)])
        name_str = string(name_buf)
    }

    if len(masks_buf) > 0 {
        need_bytes := len(masks_buf) * size_of(ct.Slot_Accept_Mask)
        if int(e.masks_offset) + need_bytes <= len(player_inv.blob) {
            src_masks := ([^]ct.Slot_Accept_Mask)(raw_data(player_inv.blob[e.masks_offset:]))[:len(masks_buf)]
            for m, mi in src_masks {
                masks_buf[mi] = transmute(u32)m
            }
        }
    }

    if len(data_buf) > 0 && int(e.data_offset) + len(data_buf) <= len(player_inv.blob) {
        copy(data_buf, player_inv.blob[e.data_offset : int(e.data_offset) + len(data_buf)])
    }

    dst^ = Profile_Ext_Save{
        id                 = u32(e.id),
        kind               = e.kind,
        flags              = transmute(u32)e.flags,
        priority           = e.priority,
        slot_count         = e.slot_count,
        slot_cap           = e.slot_cap,
        accept_mask        = transmute(u32)e.accept_mask,
        max_stack_override = e.max_stack_override,
        owner_ext          = u32(e.owner_ext),
        owner_slot         = e.owner_slot,
        name               = name_str,
        slot_masks         = masks_buf,
        data               = data_buf,
        aux                = e.aux,
    }
}