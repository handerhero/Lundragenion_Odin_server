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

op_apply_loaded_inventory :: proc "contextless" (prof: ^Player_Profile, player_inv: ^ct.Inventory) {
    if int(prof.selected_slot) < ct.INVENTORY_HOTBAR_SLOTS {
        player_inv.selected_slot = prof.selected_slot
    }
    for item in prof.inventory {
        if int(item.slot) < ct.INVENTORY_TOTAL_SLOTS && item.item_id != 0 && item.count != 0 {
            player_inv.slots[item.slot] = ct.Item_Slot{
                item_id    = item.item_id,
                count      = item.count,
                durability = item.durability,
                meta       = item.meta,
            }
        }
    }
}