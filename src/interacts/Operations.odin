package interact

import "core:math"
import "../world"
import ct "../contracts"
import cr "../core"

get_block_at_4d :: proc(store: ^ct.Chunk_Store, c: ct.Block_Coord_4D) -> (blk: ct.Block, hdr: ^ct.Chunk_Header, ok: bool) {
    coord := ct.Chunk_Coord{
        i32(c.x >> ct.CHUNK_SHIFT),
        i32(c.y >> ct.CHUNK_SHIFT),
        i32(c.z >> ct.CHUNK_SHIFT),
        i32(c.w >> ct.CHUNK_SHIFT),
    }
    hdr = cr.chunk_find(store, coord)
    if hdr == nil do return 0, nil, false
    blk = cr.chunk_get_block(hdr, int(c.x & ct.CHUNK_MASK), int(c.y & ct.CHUNK_MASK), int(c.z & ct.CHUNK_MASK))
    return blk, hdr, true
}

set_block_at_4d :: proc(store: ^ct.Chunk_Store, c: ct.Block_Coord_4D, blk: ct.Block) -> bool {
    coord := ct.Chunk_Coord{
        i32(c.x >> ct.CHUNK_SHIFT),
        i32(c.y >> ct.CHUNK_SHIFT),
        i32(c.z >> ct.CHUNK_SHIFT),
        i32(c.w >> ct.CHUNK_SHIFT),
    }
    hdr := cr.chunk_find(store, coord)
    if hdr == nil do return false
    // Запись в тайлы чанка (при наличии cr.chunk_set_block замените на вызов сеттера)
    idx := int(c.x & ct.CHUNK_MASK) + int(c.z & ct.CHUNK_MASK) * ct.CHUNK_EDGE + int(c.y & ct.CHUNK_MASK) * ct.CHUNK_EDGE * ct.CHUNK_EDGE
    ([^]ct.Block)(hdr.tiles)[idx] = blk
    return true
}

push_changed :: proc(out: ^Interact_Outcome, c: ct.Block_Coord_4D) {
    if out.changed_count < len(out.changed_coords) {
        out.changed_coords[out.changed_count] = c
        out.changed_count += 1
    }
}

op_normalize_coord_4d :: proc "contextless" (bx, by, bz, bw: i64) -> (ct.Block_Coord_4D, bool) {
    cy := i32(by >> ct.CHUNK_SHIFT)
    if cy < ct.WORLD_MIN_CHUNK_Y || cy > ct.WORLD_MAX_CHUNK_Y {
        return {}, false
    }
    w := world.cube_wrap_block_4d(bx, bz, bw)
    if !w.ok do return {}, false
    return ct.Block_Coord_4D{w.x, by, w.z, w.bw}, true
}

op_face_offset :: proc "contextless" (face: ct.Block_Face) -> [3]i64 {
    switch face {
    case .Neg_X: return {-1,  0,  0}
    case .Pos_X: return { 1,  0,  0}
    case .Neg_Y: return { 0, -1,  0}
    case .Pos_Y: return { 0,  1,  0}
    case .Neg_Z: return { 0,  0, -1}
    case .Pos_Z: return { 0,  0,  1}
    }
    return {0, 0, 0}
}

// Смещение «влево» и «вправо» относительно лицевой стороны сундука (для спаривания в 2 блока)
op_chest_side_offsets :: proc "contextless" (facing: ct.Facing_4) -> (left: [3]i64, right: [3]i64) {
    switch facing {
    case .North: return {-1, 0,  0}, { 1, 0,  0}
    case .South: return { 1, 0,  0}, {-1, 0,  0}
    case .East:  return { 0, 0, -1}, { 0, 0,  1}
    case .West:  return { 0, 0,  1}, { 0, 0, -1}
    }
    return {}, {}
}

op_check_reach_4d :: proc "contextless" (player_eye: ct.Quant_Pos, target: ct.Block_Coord_4D) -> bool {
// Для 4D-сферы считаем с учётом центра блока; при переходе через грань можно передавать развёрнутые локальные dx/dz
    tx := (target.x << ct.QUANT_SHIFT) + ct.QUANTS_PER_BLOCK / 2
    ty := (target.y << ct.QUANT_SHIFT) + ct.QUANTS_PER_BLOCK / 2
    tz := (target.z << ct.QUANT_SHIFT) + ct.QUANTS_PER_BLOCK / 2

    dx := f64(tx - player_eye[0]) * ct.BLOCKS_PER_QUANT
    dy := f64(ty - player_eye[1]) * ct.BLOCKS_PER_QUANT
    dz := f64(tz - player_eye[2]) * ct.BLOCKS_PER_QUANT

    // Если координаты на одной грани, прямая дистанция точна
    if target.w == (player_eye[3] >> ct.QUANT_SHIFT) {
        return (dx * dx + dy * dy + dz * dz) <= MAX_INTERACT_REACH_BLOCKS * MAX_INTERACT_REACH_BLOCKS
    }
    // На стыке граней допускаем проверку через локальную развёртку (упрощённый предел по Y и W-шагу)
    return abs(dy) <= MAX_INTERACT_REACH_BLOCKS
}

// Анти-застревание: проверяет, не пересекает ли ставящийся блок AABB игрока
op_block_overlaps_body :: proc "contextless" (
body_pos: ct.Quant_Pos,
body_size: [4]i64,
b: ct.Block_Coord_4D,
) -> bool {
    if (body_pos[3] >> ct.QUANT_SHIFT) != b.w do return false

    half_x := body_size[0] / 2
    half_z := body_size[2] / 2
    p_min_x := body_pos[0] - half_x
    p_max_x := body_pos[0] + (body_size[0] - half_x)
    p_min_y := body_pos[1]
    p_max_y := body_pos[1] + body_size[1]
    p_min_z := body_pos[2] - half_z
    p_max_z := body_pos[2] + (body_size[2] - half_z)

    b_min_x := b.x << ct.QUANT_SHIFT
    b_max_x := (b.x + 1) << ct.QUANT_SHIFT
    b_min_y := b.y << ct.QUANT_SHIFT
    b_max_y := (b.y + 1) << ct.QUANT_SHIFT
    b_min_z := b.z << ct.QUANT_SHIFT
    b_max_z := (b.z + 1) << ct.QUANT_SHIFT

    return p_min_x < b_max_x && p_max_x > b_min_x &&
    p_min_y < b_max_y && p_max_y > b_min_y &&
    p_min_z < b_max_z && p_max_z > b_min_z
}

op_step_mining :: proc "contextless" (
tracker: ^Mining_Tracker,
target: ct.Block_Coord_4D,
hardness: f32,
dig_power: f32,
player_tier: u8,
required_tier: u8,
dt: f32,
) -> (completed: bool, progress: f32) {
    if hardness < 0 do return false, 0 // Неразрушимый блок

    if !tracker.active || tracker.target != target {
        tracker.active   = true
        tracker.target   = target
        tracker.progress = 0
    }

    eff_power := max(f32(0.1), dig_power)
    if player_tier < required_tier {
        eff_power *= 0.15 // Штраф при неподходящем инструменте
    }

    base_time := max(f32(0.05), hardness * 0.65 / eff_power)
    tracker.progress += dt / base_time

    if tracker.progress >= 1.0 {
        tracker.active   = false
        tracker.progress = 0
        return true, 1.0
    }
    return false, tracker.progress
}

op_chest_transfer_slot :: proc "contextless" (
primary_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot,
secondary_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot,
chest_slot: int,
player_slot_ptr: ^ct.Item_Slot,
max_stack: u16,
to_player: bool,
) -> bool {
    if primary_bank == nil || player_slot_ptr == nil do return false

    max_chest := ct.EXTENDED_BANK_SLOTS * (2 if secondary_bank != nil else 1)
    if chest_slot < 0 || chest_slot >= max_chest do return false

    c_ptr: ^ct.Item_Slot
    if chest_slot < ct.EXTENDED_BANK_SLOTS {
        c_ptr = &primary_bank[chest_slot]
    } else {
        c_ptr = &secondary_bank[chest_slot - ct.EXTENDED_BANK_SLOTS]
    }

    src := c_ptr if to_player else player_slot_ptr
    dst := player_slot_ptr if to_player else c_ptr
    if src.item_id == 0 || src.count == 0 do return false

    if dst.item_id == 0 || dst.count == 0 {
        dst^ = src^
        src^ = {}
        return true
    }
    cap_s := max(max_stack, u16(1))
    if src.meta > 0 do cap_s = 1
    if dst.item_id == src.item_id && dst.durability == src.durability && dst.meta == src.meta && dst.count < cap_s {
        move := min(src.count, cap_s - dst.count)
        dst.count += move
        src.count -= move
        if src.count == 0 do src^ = {}
        return true
    }
    src^, dst^ = dst^, src^
    return true
}

chest_peek_slot :: proc "contextless" (
ext: ^Extended_Store,
coord: ct.Block_Coord_4D,
chest_slot: int,
) -> (item: ct.Item_Slot, ok: bool) {
    rec, has := ext_store_get(ext, coord)
    if !has || chest_slot < 0 do return {}, false
    if chest_slot < ct.EXTENDED_BANK_SLOTS {
        return rec.bank[chest_slot], true
    }
    if rec.is_paired && chest_slot < ct.EXTENDED_BANK_SLOTS * 2 {
        if p_rec, p_has := ext_store_get(ext, rec.partner); p_has {
            return p_rec.bank[chest_slot - ct.EXTENDED_BANK_SLOTS], true
        }
    }
    return {}, false
}

chest_apply_slot_transfer :: proc(
ext: ^Extended_Store,
coord: ct.Block_Coord_4D,
chest_slot: int,
player_slot_ptr: ^ct.Item_Slot,
max_stack: u16,
to_player: bool,
) -> (new_chest_item: ct.Item_Slot, ok: bool) {
    rec, has := ext_store_get(ext, coord)
    if !has do return {}, false

    sec_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot = nil
    if rec.is_paired {
        if p_rec, p_has := ext_store_get(ext, rec.partner); p_has {
            sec_bank = &p_rec.bank
        }
    }

    if !op_chest_transfer_slot(&rec.bank, sec_bank, chest_slot, player_slot_ptr, max_stack, to_player) {
        return {}, false
    }

    if chest_slot < ct.EXTENDED_BANK_SLOTS {
        return rec.bank[chest_slot], true
    }
    if sec_bank != nil {
        return sec_bank[chest_slot - ct.EXTENDED_BANK_SLOTS], true
    }
    return {}, false
}

// Перенос предметов между инвентарём игрока и одинарным/двойным сундуком (0..53 слоты)
op_chest_transfer_to_player :: proc "contextless" (
primary_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot,
secondary_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot, // nil для одинарного сундука
chest_slot: int,
inv: ^ct.Inventory,
player_slot: int,
to_player: bool,
) -> bool {
    if primary_bank == nil || inv == nil do return false
    //if player_slot < 0 || player_slot >= ct.SLOT_BODY_START do return false

    max_chest := ct.EXTENDED_BANK_SLOTS * (2 if secondary_bank != nil else 1)
    if chest_slot < 0 || chest_slot >= max_chest do return false

    c_ptr: ^ct.Item_Slot
    if chest_slot < ct.EXTENDED_BANK_SLOTS {
        c_ptr = &primary_bank[chest_slot]
    } else {
        c_ptr = &secondary_bank[chest_slot - ct.EXTENDED_BANK_SLOTS]
    }
    p_ptr := &inv.slots[player_slot]

    src := c_ptr if to_player else p_ptr
    dst := p_ptr if to_player else c_ptr
    if src.item_id == 0 || src.count == 0 do return false

    if dst.item_id == 0 || dst.count == 0 {
        dst^ = src^
        src^ = {}
        return true
    }
    if dst.item_id == src.item_id && dst.durability == src.durability && dst.meta == src.meta && src.meta == 0 {
        cap_s := u16(64)
        if dst.count < cap_s {
            move := min(src.count, cap_s - dst.count)
            dst.count += move
            src.count -= move
            if src.count == 0 do src^ = {}
            return true
        }
    }
    src^, dst^ = dst^, src^
    return true
}

op_read_changed_blocks :: proc(store: ^ct.Chunk_Store, coords: []ct.Block_Coord_4D, dst_blocks: []u16) {
    for c, i in coords {
        blk, _, ok := get_block_at_4d(store, c)
        dst_blocks[i] = u16(blk) if ok else 0
    }
}

op_fill_chest_open_slots :: proc(
ext: ^Extended_Store,
coord: ct.Block_Coord_4D,
dst: []ct.Item_Slot,
) -> (kind: ct.Extended_Kind, is_paired: bool, count: int, ok: bool) {
    rec, has := ext_store_get(ext, coord)
    if !has do return .None, false, 0, false

    total := ct.EXTENDED_BANK_SLOTS * (2 if rec.is_paired else 1)
    if len(dst) < total do return .None, false, 0, false

    copy(dst[:ct.EXTENDED_BANK_SLOTS], rec.bank[:])
    if rec.is_paired {
        if p_rec, p_has := ext_store_get(ext, rec.partner); p_has {
            copy(dst[ct.EXTENDED_BANK_SLOTS:total], p_rec.bank[:])
        }
    }
    return rec.kind, rec.is_paired, total, true
}

chest_apply_transfer :: proc(
ext: ^Extended_Store,
coord: ct.Block_Coord_4D,
chest_slot: int,
inventory: ^ct.Inventory,
player_slot: int,
to_player: bool,
) -> (new_chest_item: ct.Item_Slot, ok: bool) {
    rec, has := ext_store_get(ext, coord)
    if !has do return {}, false

    sec_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot = nil
    if rec.is_paired {
        if p_rec, p_has := ext_store_get(ext, rec.partner); p_has {
            sec_bank = &p_rec.bank
        }
    }

    if !op_chest_transfer_to_player(&rec.bank, sec_bank, chest_slot, inventory, player_slot, to_player) {
        return {}, false
    }

    if chest_slot < ct.EXTENDED_BANK_SLOTS {
        return rec.bank[chest_slot], true
    }
    if sec_bank != nil {
        return sec_bank[chest_slot - ct.EXTENDED_BANK_SLOTS], true
    }
    return {}, false
}
