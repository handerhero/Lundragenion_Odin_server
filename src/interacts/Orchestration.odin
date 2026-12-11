package interact

import ck "../chunk"
import ct "../contracts"
import "../world"

@(private = "file")
get_block_at_4d :: proc(store: ^ck.Chunk_Store, c: ct.Block_Coord_4D) -> (blk: ct.Block, hdr: ^ck.Chunk_Header, ok: bool) {
    coord := ck.Chunk_Coord{
        i32(c.x >> ct.CHUNK_SHIFT),
        i32(c.y >> ct.CHUNK_SHIFT),
        i32(c.z >> ct.CHUNK_SHIFT),
        i32(c.w >> ct.CHUNK_SHIFT),
    }
    hdr = ck.chunk_find(store, coord)
    if hdr == nil do return 0, nil, false
    blk = ck.chunk_get_block(hdr, int(c.x & ct.CHUNK_MASK), int(c.y & ct.CHUNK_MASK), int(c.z & ct.CHUNK_MASK))
    return blk, hdr, true
}

@(private = "file")
set_block_at_4d :: proc(store: ^ck.Chunk_Store, c: ct.Block_Coord_4D, blk: ct.Block) -> bool {
    coord := ck.Chunk_Coord{
        i32(c.x >> ct.CHUNK_SHIFT),
        i32(c.y >> ct.CHUNK_SHIFT),
        i32(c.z >> ct.CHUNK_SHIFT),
        i32(c.w >> ct.CHUNK_SHIFT),
    }
    hdr := ck.chunk_find(store, coord)
    if hdr == nil do return false
    // Запись в тайлы чанка (при наличии ck.chunk_set_block замените на вызов сеттера)
    idx := int(c.x & ct.CHUNK_MASK) + int(c.z & ct.CHUNK_MASK) * ct.CHUNK_EDGE + int(c.y & ct.CHUNK_MASK) * ct.CHUNK_EDGE * ct.CHUNK_EDGE
    ([^]ct.Block)(hdr.tiles)[idx] = blk
    return true
}

@(private = "file")
push_changed :: proc(out: ^Interact_Outcome, c: ct.Block_Coord_4D) {
    if out.changed_count < len(out.changed_coords) {
        out.changed_coords[out.changed_count] = c
        out.changed_count += 1
    }
}

@(private = "file")
tag_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

// 1. КОПАНИЕ / ЛОМАНИЕ (включая 2-блочные двери и расстыковку двойных сундуков)
interact_mine_step :: proc(
store: ^ck.Chunk_Store,
ext_store: ^Extended_Store,
blocks_view: ct.Blocks_Read_View,
gp_view: ct.Block_Gameplay_View,
tracker: ^Mining_Tracker,
target_raw: ct.Block_Coord_4D,
player_eye: ct.Quant_Pos,
dig_power: f32,
dig_tier: u8,
dt: f32,
) -> (out: Interact_Outcome) {
    target, ok := op_normalize_coord_4d(target_raw.x, target_raw.y, target_raw.z, target_raw.w)
    if !ok do return

    if !op_check_reach_4d(player_eye, target) {
        out.kind = .Denied_Reach
        return
    }

    blk, _, found := get_block_at_4d(store, target)
    if !found || blk == blocks_view.core_ids.air do return

    dig := gp_view.dig[blk] if int(blk) < len(gp_view.dig) else ct.Dig_Props{}
    if dig.unbreakable do return

    // Базовая твёрдость; если есть отдельный массив hardness в view — подставьте его
    hardness := f32(1.5)
    done, prog := op_step_mining(tracker, target, hardness, dig_power, dig_tier, dig.required_tier, dt)
    if !done {
        out.kind            = .Mining_Progress
        out.mining_progress = prog
        return
    }

    // Блок сломан: заменяем на воздух
    set_block_at_4d(store, target, blocks_view.core_ids.air)
    push_changed(&out, target)
    out.kind = .Block_Broken

    if dig_tier >= dig.required_tier && dig.drop_item_id != 0 {
        out.drop_item_id = dig.drop_item_id
        out.drop_count   = max(u16(1), dig.drop_count)
    }

    // А) Если сломали половинку 2-блочной двери — убираем парную половину
    if int(blk) < len(gp_view.active) {
        act := gp_view.active[blk]
        if act.partner_offset != {0, 0, 0} {
            if p_coord, p_ok := op_normalize_coord_4d(
            target.x + i64(act.partner_offset[0]),
            target.y + i64(act.partner_offset[1]),
            target.z + i64(act.partner_offset[2]),
            target.w,
            ); p_ok {
                set_block_at_4d(store, p_coord, blocks_view.core_ids.air)
                push_changed(&out, p_coord)
            }
        }
    }

    // Б) Если сломали сундук (одиночный или половину двойного) — выгружаем ровно его 27 слотов
    if rec, has_rec := ext_store_get(ext_store, target); has_rec {
        for s in rec.bank {
            if s.item_id != 0 && s.count > 0 && out.extra_drop_count < len(out.extra_drops) {
                out.extra_drops[out.extra_drop_count] = s
                out.extra_drop_count += 1
            }
        }
        // Если это была часть двойного сундука — возвращаем партнёра в одиночный режим
        if rec.is_paired {
            if p_rec, p_has := ext_store_get(ext_store, rec.partner); p_has {
                p_rec.is_paired  = false
                p_rec.is_primary = true
                p_rec.partner    = {}
                if p_blk, _, p_ok := get_block_at_4d(store, rec.partner); p_ok && int(p_blk) < len(gp_view.extended) {
                    p_ext := gp_view.extended[p_blk]
                    if p_ext.single_variant != 0 {
                        set_block_at_4d(store, rec.partner, p_ext.single_variant)
                        push_changed(&out, rec.partner)
                    }
                }
            }
        }
        ext_store_remove(ext_store, target)
    }

    // В) Проверка опоры для двери/активного блока над сломанным блоком
    if above, a_ok := op_normalize_coord_4d(target.x, target.y + 1, target.z, target.w); a_ok {
        if ab_blk, _, ab_found := get_block_at_4d(store, above); ab_found && int(ab_blk) < len(gp_view.active) {
            ab_act := gp_view.active[ab_blk]
            if ab_act.requires_support_below {
                set_block_at_4d(store, above, blocks_view.core_ids.air)
                push_changed(&out, above)
                if ab_act.partner_offset != {0, 0, 0} {
                    if ab_p, ab_pok := op_normalize_coord_4d(
                    above.x + i64(ab_act.partner_offset[0]),
                    above.y + i64(ab_act.partner_offset[1]),
                    above.z + i64(ab_act.partner_offset[2]),
                    above.w,
                    ); ab_pok {
                        set_block_at_4d(store, ab_p, blocks_view.core_ids.air)
                        push_changed(&out, ab_p)
                    }
                }
            }
        }
    }

    return
}

// 2. СТРОИТЕЛЬСТВО (с авто-спариванием двойных сундуков и проверкой 2-блочных дверей)
interact_place_block :: proc(
store: ^ck.Chunk_Store,
ext_store: ^Extended_Store,
blocks_view: ct.Blocks_Read_View,
gp_view: ct.Block_Gameplay_View,
base_coord: ct.Block_Coord_4D,
hit_face: ct.Block_Face,
place_blk: ct.Block,
player_pos: ct.Quant_Pos,
player_eye: ct.Quant_Pos,
player_size: [4]i64,
) -> (out: Interact_Outcome) {
    if place_blk == 0 do return
    off := op_face_offset(hit_face)
    target, ok := op_normalize_coord_4d(
    base_coord.x + off[0],
    base_coord.y + off[1],
    base_coord.z + off[2],
    base_coord.w,
    )
    if !ok || !op_check_reach_4d(player_eye, target) {
        out.kind = .Denied_Reach
        return
    }

    cur_blk, _, found := get_block_at_4d(store, target)
    if !found do return
    is_replaceable := cur_blk == blocks_view.core_ids.air ||
    (int(cur_blk) < len(blocks_view.hot) && tag_has(blocks_view.hot[cur_blk].tags, blocks_view.core_tags.replaceable))
    if !is_replaceable do return

    // Проверка коллизии с телом игрока (анти-удушье)
    if int(place_blk) < len(blocks_view.hot) && tag_has(blocks_view.hot[place_blk].tags, blocks_view.core_tags.solid) {
        if op_block_overlaps_body(player_pos, player_size, target) {
            out.kind = .Denied_Blocked_By_Entity
            return
        }
    }

    // А) Если ставится 2-блочная дверь — проверяем верхнюю клетку и опору снизу
    if int(place_blk) < len(gp_view.active) {
        act := gp_view.active[place_blk]
        if act.partner_offset != {0, 0, 0} {
            partner_pos, p_ok := op_normalize_coord_4d(
            target.x + i64(act.partner_offset[0]),
            target.y + i64(act.partner_offset[1]),
            target.z + i64(act.partner_offset[2]),
            target.w,
            )
            if !p_ok do return
            p_cur, _, p_found := get_block_at_4d(store, partner_pos)
            if !p_found || p_cur != blocks_view.core_ids.air do return
            if op_block_overlaps_body(player_pos, player_size, partner_pos) {
                out.kind = .Denied_Blocked_By_Entity
                return
            }
            // Верхний блок двери — это toggle/partner; здесь предполагается что variant_top = place_blk + 1 или задан отдельно
            set_block_at_4d(store, target, place_blk)
            set_block_at_4d(store, partner_pos, place_blk + 1)
            push_changed(&out, target)
            push_changed(&out, partner_pos)
            out.kind              = .Block_Placed
            out.consume_held_item = true
            return
        }
    }

    // Б) Если ставится расширенный блок (сундук) — проверяем авто-спаривание с соседом
    if int(place_blk) < len(gp_view.extended) && gp_view.extended[place_blk].kind != .None {
        ext := gp_view.extended[place_blk]
        final_blk := ext.single_variant if ext.single_variant != 0 else place_blk
        rec := Extended_Block_Record{
            kind       = ext.kind,
            pair_group = ext.pair_group,
            facing     = ext.facing,
            is_primary = true,
        }

        if ext.can_pair_horizontal {
            l_off, r_off := op_chest_side_offsets(ext.facing)
            sides := [2][3]i64{l_off, r_off}
            for s_idx in 0 ..< 2 {
                n_pos, n_ok := op_normalize_coord_4d(
                target.x + sides[s_idx][0],
                target.y,
                target.z + sides[s_idx][2],
                target.w,
                )
                if !n_ok do continue
                n_rec, n_has := ext_store_get(ext_store, n_pos)
                if n_has && !n_rec.is_paired && n_rec.pair_group == ext.pair_group && n_rec.facing == ext.facing {
                // Сдваиваем! Левая половинка всегда primary
                    new_is_left := (s_idx == 1) // сосед справа -> мы слева
                    rec.is_paired  = true
                    rec.is_primary = new_is_left
                    rec.partner    = n_pos

                    n_rec.is_paired  = true
                    n_rec.is_primary = !new_is_left
                    n_rec.partner    = target

                    final_blk    = ext.left_variant  if new_is_left else ext.right_variant
                    partner_blk := ext.right_variant if new_is_left else ext.left_variant

                    set_block_at_4d(store, n_pos, partner_blk)
                    push_changed(&out, n_pos)
                    break
                }
            }
        }

        set_block_at_4d(store, target, final_blk)
        ext_store_put(ext_store, target, rec)
        push_changed(&out, target)
        out.kind              = .Block_Placed
        out.consume_held_item = true
        return
    }

    // В) Обычный блок
    set_block_at_4d(store, target, place_blk)
    push_changed(&out, target)
    out.kind              = .Block_Placed
    out.consume_held_item = true
    return
}

// 3. АКТИВАЦИЯ (ПКМ по двери, люку или сундуку)
interact_activate_block :: proc(
store: ^ck.Chunk_Store,
ext_store: ^Extended_Store,
blocks_view: ct.Blocks_Read_View,
gp_view: ct.Block_Gameplay_View,
target_raw: ct.Block_Coord_4D,
player_pos: ct.Quant_Pos,
player_eye: ct.Quant_Pos,
player_size: [4]i64,
) -> (out: Interact_Outcome) {
    target, ok := op_normalize_coord_4d(target_raw.x, target_raw.y, target_raw.z, target_raw.w)
    if !ok || !op_check_reach_4d(player_eye, target) {
        out.kind = .Denied_Reach
        return
    }

    blk, _, found := get_block_at_4d(store, target)
    if !found || blk == blocks_view.core_ids.air do return

    // А) Если это сундук / тигель -> возвращаем команду открыть UI и координату primary
    if rec, is_ext := ext_store_get(ext_store, target); is_ext {
        out.kind       = .Open_Extended_UI
        out.open_coord = rec.partner if (rec.is_paired && !rec.is_primary) else target
        return
    }

    // Б) Если это дверь или люк -> переключаем в toggle_target (+ парную створку)
    if int(blk) < len(gp_view.active) {
        act := gp_view.active[blk]
        if !act.is_active || act.toggle_target == 0 do return

        // Проверка анти-зажатия при закрытии
        if act.check_crush_on_toggle && int(act.toggle_target) < len(blocks_view.hot) {
            if tag_has(blocks_view.hot[act.toggle_target].tags, blocks_view.core_tags.solid) {
                if op_block_overlaps_body(player_pos, player_size, target) {
                    out.kind = .Denied_Blocked_By_Entity
                    return
                }
            }
        }

        set_block_at_4d(store, target, act.toggle_target)
        push_changed(&out, target)

        if act.partner_offset != {0, 0, 0} {
            if p_pos, p_ok := op_normalize_coord_4d(
            target.x + i64(act.partner_offset[0]),
            target.y + i64(act.partner_offset[1]),
            target.z + i64(act.partner_offset[2]),
            target.w,
            ); p_ok {
                if p_blk, _, p_found := get_block_at_4d(store, p_pos); p_found && int(p_blk) < len(gp_view.active) {
                    p_act := gp_view.active[p_blk]
                    if p_act.toggle_target != 0 {
                        set_block_at_4d(store, p_pos, p_act.toggle_target)
                        push_changed(&out, p_pos)
                    }
                }
            }
        }

        out.kind = .Active_Toggled
    }
    return
}