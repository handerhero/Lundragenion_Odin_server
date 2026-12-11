package inventory

import ct "../contracts"

slot_is_empty :: #force_inline proc "contextless" (s: ct.Item_Slot) -> bool {
    return s.item_id == 0 || s.count == 0
}

slots_can_stack :: #force_inline proc "contextless" (a, b: ct.Item_Slot) -> bool {
    return !slot_is_empty(a) &&
    a.item_id == b.item_id &&
    a.durability == b.durability &&
    a.meta == b.meta
}

// --- 1. Карта слотов и масок совместимости ---

inventory_get_slot_meta :: proc "contextless" (slot_idx: int) -> (meta: ct.Slot_Meta, ok: bool) {
    if slot_idx < 0 || slot_idx >= ct.INVENTORY_TOTAL_SLOTS {
        return {}, false
    }

    switch {
    case slot_idx < ct.SLOT_MAIN_START:
        return {
            region      = .Hotbar,
            local_index = u16(slot_idx - ct.SLOT_HOTBAR_START),
            accept_mask = ALL_BAG_ITEMS_MASK,
        }, true
    case slot_idx < ct.SLOT_BODY_START:
        return {
            region      = .Main,
            local_index = u16(slot_idx - ct.SLOT_MAIN_START),
            accept_mask = ALL_BAG_ITEMS_MASK,
        }, true
    case slot_idx < ct.SLOT_ARTIFACT_START:
        local := slot_idx - ct.SLOT_BODY_START
        return {
            region      = .Body,
            local_index = u16(local),
            accept_mask = BODY_SLOT_MASKS[local],
        }, true
    case slot_idx < ct.SLOT_BACKPACK_EQ_START:
        return {
            region      = .Artifact,
            local_index = u16(slot_idx - ct.SLOT_ARTIFACT_START),
            accept_mask = {.Artifact},
        }, true
    case slot_idx < ct.SLOT_BACKPACK_ST_START:
        return {
            region      = .Backpack_Equip,
            local_index = u16(slot_idx - ct.SLOT_BACKPACK_EQ_START),
            accept_mask = {.Backpack},
        }, true
    case slot_idx < ct.SLOT_CRAFT_IN_START:
        return {
            region      = .Backpack_Storage,
            local_index = u16(slot_idx - ct.SLOT_BACKPACK_ST_START),
            // Запрещаем класть рюкзак внутрь рюкзака
            accept_mask = ALL_BAG_ITEMS_MASK - {.Backpack},
        }, true
    case:
        return {
            region      = .Craft_Input,
            local_index = u16(slot_idx - ct.SLOT_CRAFT_IN_START),
            accept_mask = {.Material},
        }, true
    }
}

@(private = "file")
lookup_item_def :: proc "contextless" (view: ct.Item_Read_View, item_id: u16) -> (ct.Item_Def, bool) {
    if item_id == 0 do return {}, false
    // Быстрый путь, если items плотно проиндексирован по item_id
    if int(item_id) < len(view.items) && view.items[item_id].id == item_id {
        return view.items[item_id], true
    }
    for it in view.items {
        if it.id == item_id do return it, true
    }
    return {}, false
}

// Считает, сколько слотов артефактов и ячеек рюкзака сейчас открыто экипировкой
inventory_unlocked_capacities :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
) -> (artifact_slots: int, backpack_storage: int) {
    artifact_slots = ct.INVENTORY_BASE_ARTIFACT_SLOTS
    if inv == nil do return artifact_slots, 0

    // Бонус артефактных слотов от частей тела (например, перевязь/мантия)
    for i in 0 ..< ct.INVENTORY_BODY_SLOTS {
        s := inv.slots[ct.SLOT_BODY_START + i]
        if slot_is_empty(s) do continue
        if def, ok := lookup_item_def(view, s.item_id); ok {
            artifact_slots += int(def.artifact_slots_bonus)
        }
    }

    // Вместимость от надетых рюкзаков
    for i in 0 ..< ct.INVENTORY_MAX_BACKPACK_SLOTS {
        s := inv.slots[ct.SLOT_BACKPACK_EQ_START + i]
        if slot_is_empty(s) do continue
        if def, ok := lookup_item_def(view, s.item_id); ok {
            backpack_storage += int(def.backpack_slots)
            artifact_slots += int(def.artifact_slots_bonus)
        }
    }

    artifact_slots = clamp(artifact_slots, 0, ct.INVENTORY_MAX_ARTIFACT_SLOTS)
    backpack_storage = clamp(backpack_storage, 0, ct.INVENTORY_MAX_BACKPACK_STORAGE)
    return artifact_slots, backpack_storage
}

inventory_slot_is_unlocked :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
slot_idx: int,
) -> bool {
    meta, ok := inventory_get_slot_meta(slot_idx)
    if !ok do return false

    art_cap, bag_cap := inventory_unlocked_capacities(inv, view)
    #partial switch meta.region {
    case .Artifact:
        return int(meta.local_index) < art_cap
    case .Backpack_Storage:
        return int(meta.local_index) < bag_cap
    }
    return true
}

inventory_can_place_in_slot :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
slot_idx: int,
item: ct.Item_Slot,
) -> bool {
    if slot_is_empty(item) do return true
    meta, ok := inventory_get_slot_meta(slot_idx)
    if !ok do return false
    if !inventory_slot_is_unlocked(inv, view, slot_idx) do return false

    def, found := lookup_item_def(view, item.item_id)
    if !found {
    // Если каталог не передан (совместимость со старым кодом), разрешаем только базовые карманы
        return meta.region == .Hotbar || meta.region == .Main
    }
    return (def.slot_tags & meta.accept_mask) != {}
}

// --- 2. Базовые операции со слотами ---

@(private = "file")
item_max_stack :: proc "contextless" (view: ct.Item_Read_View, item_id: u16, fallback: u16) -> u16 {
    if def, ok := lookup_item_def(view, item_id); ok && def.max_stack > 0 {
        return def.max_stack
    }
    return fallback
}

@(private = "file")
try_add_into_range :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
start_idx, count_slots: int,
probe: ct.Item_Slot,
rem: ^u16,
max_stack: u16,
fill_empty: bool,
) {
    for offset in 0 ..< count_slots {
        if rem^ == 0 do break
        idx := start_idx + offset
        if !inventory_slot_is_unlocked(inv, view, idx) do continue
        s := &inv.slots[idx]

        if !fill_empty {
            if slots_can_stack(s^, probe) && s.count < max_stack {
                add := min(rem^, max_stack - s.count)
                s.count += add
                rem^ -= add
            }
        } else if slot_is_empty(s^) {
            if !inventory_can_place_in_slot(inv, view, idx, probe) do continue
            add := min(rem^, max_stack)
            s^ = ct.Item_Slot{
                item_id    = probe.item_id,
                count      = add,
                durability = probe.durability,
                meta       = probe.meta,
            }
            rem^ -= add
        }
    }
}

// Кладёт предметы только в карманы (Hotbar -> Main -> открытый Backpack_Storage)
inventory_add_item :: proc "contextless" (
inv: ^Inventory,
item_id: u16,
count: u16,
durability: u16 = 0,
meta: u16 = 0,
max_stack: u16 = DEFAULT_MAX_STACK,
view: ct.Item_Read_View = {},
) -> (remaining: u16) {
    if inv == nil || item_id == 0 || count == 0 do return count
    rem := count
    cap_stack := item_max_stack(view, item_id, max_stack)
    if meta > 0 do cap_stack = 1 // Уникальные крафтовые артефакты не стакаются

    probe := ct.Item_Slot{item_id = item_id, count = 1, durability = durability, meta = meta}

    // Сначала докладываем в существующие стаки
    try_add_into_range(inv, view, ct.SLOT_HOTBAR_START, ct.INVENTORY_HOTBAR_SLOTS, probe, &rem, cap_stack, false)
    try_add_into_range(inv, view, ct.SLOT_MAIN_START, ct.INVENTORY_MAIN_SLOTS, probe, &rem, cap_stack, false)
    try_add_into_range(inv, view, ct.SLOT_BACKPACK_ST_START, ct.INVENTORY_MAX_BACKPACK_STORAGE, probe, &rem, cap_stack, false)

    // Затем в свободные ячейки
    try_add_into_range(inv, view, ct.SLOT_HOTBAR_START, ct.INVENTORY_HOTBAR_SLOTS, probe, &rem, cap_stack, true)
    try_add_into_range(inv, view, ct.SLOT_MAIN_START, ct.INVENTORY_MAIN_SLOTS, probe, &rem, cap_stack, true)
    try_add_into_range(inv, view, ct.SLOT_BACKPACK_ST_START, ct.INVENTORY_MAX_BACKPACK_STORAGE, probe, &rem, cap_stack, true)

    return rem
}

inventory_remove_from_slot :: proc "contextless" (inv: ^Inventory, slot_idx: int, count: u16) -> (removed: u16) {
    if inv == nil || slot_idx < 0 || slot_idx >= ct.INVENTORY_TOTAL_SLOTS do return 0
    s := &inv.slots[slot_idx]
    if slot_is_empty(s^) do return 0

    take := s.count if count == 0 else min(count, s.count)
    s.count -= take
    if s.count == 0 do s^ = {}

    if meta, ok := inventory_get_slot_meta(slot_idx); ok && meta.region == .Craft_Input {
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
) -> (changed_src: bool, changed_dst: bool) {
    if inv == nil || int(src_slot) >= ct.INVENTORY_TOTAL_SLOTS do return false, false
    src := &inv.slots[src_slot]
    if slot_is_empty(src^) do return false, false

    switch action {
    case .Drop:
        return inventory_remove_from_slot(inv, int(src_slot), count) > 0, false

    case .Swap_Or_Merge:
        if src_slot == dst_slot || int(dst_slot) >= ct.INVENTORY_TOTAL_SLOTS {
            return false, false
        }
        dst := &inv.slots[dst_slot]
        if !inventory_can_place_in_slot(inv, view, int(dst_slot), src^) {
            return false, false
        }

        cap_stack := item_max_stack(view, src.item_id, max_stack)
        if src.meta > 0 do cap_stack = 1

        if slot_is_empty(dst^) {
            dst^ = src^
            src^ = {}
        } else if slots_can_stack(src^, dst^) && dst.count < cap_stack {
            move := min(src.count, cap_stack - dst.count)
            dst.count += move
            src.count -= move
            if src.count == 0 do src^ = {}
        } else {
        // При обмене проверяем, что бывший dst тоже поместится в src
            if !inventory_can_place_in_slot(inv, view, int(src_slot), dst^) {
                return false, false
            }
            src^, dst^ = dst^, src^
        }

        m_src, _ := inventory_get_slot_meta(int(src_slot))
        m_dst, _ := inventory_get_slot_meta(int(dst_slot))
        if m_src.region == .Craft_Input || m_dst.region == .Craft_Input {
            inv.craft_dirty = true
        }
        return true, true

    case .Split_Half:
        if src_slot == dst_slot || int(dst_slot) >= ct.INVENTORY_TOTAL_SLOTS do return false, false
        if src.count < 2 || src.meta > 0 do return false, false
        if !inventory_can_place_in_slot(inv, view, int(dst_slot), src^) do return false, false

        dst := &inv.slots[dst_slot]
        half := src.count / 2
        cap_stack := item_max_stack(view, src.item_id, max_stack)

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

        m_src, _ := inventory_get_slot_meta(int(src_slot))
        m_dst, _ := inventory_get_slot_meta(int(dst_slot))
        if m_src.region == .Craft_Input || m_dst.region == .Craft_Input {
            inv.craft_dirty = true
        }
        return true, true
    }

    return false, false
}

inventory_give_starter_kit :: proc "contextless" (inv: ^Inventory, stone_id := u16(1), dirt_id := u16(2)) {
    inventory_add_item(inv, stone_id, 16)
    inventory_add_item(inv, dirt_id, 8)
}

// --- 3. Просмотр крафтов и работа со слотами тигля ---

// Извлекает компоненты из Craft_Input для передачи в artifice (через Spine)
inventory_collect_craft_inputs :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
out_components: []ct.Component_Input,
) -> int {
    if inv == nil do return 0
    written := 0
    for i in 0 ..< ct.INVENTORY_CRAFT_INPUT_SLOTS {
        if written >= len(out_components) do break
        s := inv.slots[ct.SLOT_CRAFT_IN_START + i]
        if slot_is_empty(s) do continue
        def, ok := lookup_item_def(view, s.item_id)
        if !ok || def.material_id == 0 do continue

        out_components[written] = ct.Component_Input{
            id     = def.material_id,
            weight = f32(s.count), // Количество единиц в слоте задаёт долю в сплаве
        }
        written += 1
    }
    return written
}

inventory_consume_craft_inputs :: proc "contextless" (inv: ^Inventory, count_per_slot: u16 = 1) -> bool {
    if inv == nil || count_per_slot == 0 do return false
    any_consumed := false
    for i in 0 ..< ct.INVENTORY_CRAFT_INPUT_SLOTS {
        idx := ct.SLOT_CRAFT_IN_START + i
        if !slot_is_empty(inv.slots[idx]) {
            if inventory_remove_from_slot(inv, idx, count_per_slot) > 0 {
                any_consumed = true
            }
        }
    }
    return any_consumed
}

// Подсчитывает количество item_id в доступных карманах (для книги крафтов)
inventory_count_item :: proc "contextless" (inv: ^Inventory, item_id: u16) -> u32 {
    if inv == nil || item_id == 0 do return 0
    total: u32 = 0
    // Hotbar + Main
    for idx in 0 ..< ct.SLOT_BODY_START {
        s := inv.slots[idx]
        if !slot_is_empty(s) && s.item_id == item_id {
            total += u32(s.count)
        }
    }
    // Backpack Storage (даже если рюкзак снят, забрать/увидеть остаток можно; для крафта считаем открытые)
    for i in 0 ..< ct.INVENTORY_MAX_BACKPACK_STORAGE {
        s := inv.slots[ct.SLOT_BACKPACK_ST_START + i]
        if !slot_is_empty(s) && s.item_id == item_id {
            total += u32(s.count)
        }
    }
    return total
}

// Проверяет для UI книги крафтов, хватает ли ресурсов на конкретный чертёж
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

// --- 4. Таблица статистики персонажа и задел под копание/строительство ---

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
        if def.dig_power > sheet.dig_power {
            sheet.dig_power = def.dig_power
        }
        if def.dig_tier > sheet.dig_tier {
            sheet.dig_tier = def.dig_tier
        }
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
        dig_power         = 1.0, // Базовая скорость руками
    }
    if inv == nil do return sheet

    art_cap, bag_cap := inventory_unlocked_capacities(inv, view)
    sheet.unlocked_artifact_slots = u16(art_cap)
    sheet.unlocked_backpack_slots = u16(bag_cap)

    // 1. Все части тела (включая Main_Hand / Off_Hand)
    for i in 0 ..< ct.INVENTORY_BODY_SLOTS {
        accumulate_slot_phenomena(inv.slots[ct.SLOT_BODY_START + i], view, &sheet)
    }
    // 2. Открытые слоты артефактов
    for i in 0 ..< art_cap {
        accumulate_slot_phenomena(inv.slots[ct.SLOT_ARTIFACT_START + i], view, &sheet)
    }
    // 3. Активный слот хотбара (если он не дублирует логику или используется для инструмента)
    if int(inv.selected_slot) < ct.INVENTORY_HOTBAR_SLOTS {
        accumulate_slot_phenomena(inv.slots[inv.selected_slot], view, &sheet)
    }

    p := &sheet.equipped_phenomena
    // Переводим 24 тауматургических феномена в понятную игроку таблицу характеристик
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

    // Бонус к скорости добычи от кинетической и резонансной остроты инструментов
    sheet.dig_power *= clamp(1.0 + (p[ct.Phenomenon_Kind.Armor_Cleaving] + p[ct.Phenomenon_Kind.Harmonic_Edge]) * 0.006, 1.0, 5.0)
    return sheet
}

// Хелпер для следующего шага (копание и строительство): что игрок держит в активной руке
inventory_get_active_hand_item :: proc "contextless" (
inv: ^Inventory,
view: ct.Item_Read_View,
) -> (slot: ct.Item_Slot, def: ct.Item_Def, ok: bool) {
    if inv == nil do return {}, {}, false
    if int(inv.selected_slot) < ct.INVENTORY_HOTBAR_SLOTS {
        s := inv.slots[inv.selected_slot]
        if !slot_is_empty(s) {
            d, found := lookup_item_def(view, s.item_id)
            return s, d, found
        }
    }
    main_hand := inv.slots[ct.SLOT_BODY_START + int(ct.Body_Slot.Main_Hand)]
    if !slot_is_empty(main_hand) {
        d, found := lookup_item_def(view, main_hand.item_id)
        return main_hand, d, found
    }
    return {}, {}, false
}