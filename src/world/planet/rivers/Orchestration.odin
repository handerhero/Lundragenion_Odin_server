package rivers

import "core:fmt"
import "core:math"
import geo "../geoologial"

@(private = "file")
Hydro_Source :: struct {
    idx:  i32,
    elev: f32,
}

@(private = "file")
Path_Node :: struct {
    face: geo.Cube_Face,
    x, z: f64,
    wy:   f32,
    flow: f32,
}

@(private = "file")
sort_sources_desc :: proc(arr: []Hydro_Source) {
    if len(arr) < 2 do return
    pivot := arr[len(arr) / 2].elev
    l, r := 0, len(arr) - 1
    for l <= r {
        for arr[l].elev > pivot do l += 1
        for arr[r].elev < pivot do r -= 1
        if l <= r {
            arr[l], arr[r] = arr[r], arr[l]
            l += 1
            r -= 1
        }
    }
    if r > 0 do sort_sources_desc(arr[:r + 1])
    if l < len(arr) - 1 do sort_sources_desc(arr[l:])
}

@(private = "file")
append_river_seg :: proc(net: ^River_Network, face: geo.Cube_Face, p0, p1: Path_Node) {
    w0 := clamp(9.0 + math.sqrt(max(p0.flow, 1.0)) * 4.2, 9.0, 95.0)
    w1 := clamp(9.0 + math.sqrt(max(p1.flow, 1.0)) * 4.2, 9.0, 95.0)
    d0 := clamp(4.0 + math.sqrt(max(p0.flow, 1.0)) * 0.65, 4.0, 16.0)
    d1 := clamp(4.0 + math.sqrt(max(p1.flow, 1.0)) * 0.65, 4.0, 16.0)
    append(&net.segments, River_Segment{
        face = face,
        x0 = p0.x, z0 = p0.z,
        x1 = p1.x, z1 = p1.z,
        wy0 = p0.wy, wy1 = p1.wy,
        w0 = w0, w1 = w1,
        d0 = d0, d1 = d1,
        vs0 = w0 * 4.2 + 90.0,
        vs1 = w1 * 4.2 + 90.0,
    })
}

river_network_generate :: proc(
net: ^River_Network,
hydro: []Hydro_Cell,
seed: i32,
params := DEFAULT_RIVER_PARAMS,
) -> bool {
    if net == nil || len(hydro) != HYDRO_COUNT do return false
    river_network_clear(net)

    elev_work := make([]f32, HYDRO_COUNT)
    visited   := make([]bool, HYDRO_COUNT)
    parent    := make([]i32, HYDRO_COUNT)
    flow_acc  := make([]f32, HYDRO_COUNT)
    defer {
        delete(elev_work)
        delete(visited)
        delete(parent)
        delete(flow_acc)
    }

    pop_order := make([dynamic]i32, 0, HYDRO_COUNT)
    pq        := make([dynamic]PF_Node, 0, 65536)
    defer {
        delete(pop_order)
        delete(pq)
    }

    for i in 0 ..< HYDRO_COUNT {
        cf, hx, hz := hydro_coords(i32(i))
        h_hash := u32(cf) * 2654435761 ~ u32(hx) * 73856093 ~ u32(hz) * 19349663 ~ u32(seed) * 83492791
        jitter := (f32(h_hash & 0x3FF) / 1023.0 - 0.5) * 1.4

        elev_work[i] = hydro[i].elev + jitter
        parent[i]    = -1

        if hydro[i].is_sea {
            visited[i] = true
            pf_push(&pq, PF_Node{spill = 0.0, hops = 0, idx = i32(i)})
        } else if hydro[i].elev >= 0.0 {
            flow_acc[i] = 0.35 + hydro[i].humid * 1.30
        }
    }

    DX   := [8]i64{-1, 1, 0, 0, -1, -1, 1, 1}
    DZ   := [8]i64{0, 0, -1, 1, -1, 1, -1, 1}
    COST := [8]u32{10, 10, 10, 10, 14, 14, 14, 14}

    for len(pq) > 0 {
        cur := pf_pop(&pq)
        append(&pop_order, cur.idx)
        cf, cx, cz := hydro_coords(cur.idx)

        for dir in 0 ..< 8 {
            w := geo.cube_wrap_cell(cf, cx + DX[dir], cz + DZ[dir], HYDRO_HALF)
            if !w.ok do continue
            nid := hydro_idx(w.face, w.x, w.z)
            if visited[nid] do continue

            visited[nid] = true
            parent[nid]  = cur.idx
            new_spill := max(cur.spill + 0.004, elev_work[nid])
            pf_push(&pq, PF_Node{
                spill = new_spill,
                hops  = cur.hops + COST[dir],
                idx   = nid,
            })
        }
    }

    for i := len(pop_order) - 1; i >= 0; i -= 1 {
        id := pop_order[i]
        p := parent[id]
        if p >= 0 do flow_acc[p] += flow_acc[id]
    }

    sources := make([dynamic]Hydro_Source, 0, 3072)
    taken   := make([]bool, HYDRO_COUNT)
    claimed := make([]bool, HYDRO_COUNT)
    defer {
        delete(sources)
        delete(taken)
        delete(claimed)
    }

    for i in 0 ..< HYDRO_COUNT {
        if !hydro[i].is_sea && elev_work[i] > params.min_source_elev && hydro[i].humid > params.min_source_humid {
            append(&sources, Hydro_Source{idx = i32(i), elev = elev_work[i]})
        }
    }
    sort_sources_desc(sources[:])

    raw_path   := make([dynamic]i32, 0, 256)
    smooth_pts := make([dynamic]Path_Node, 0, 1024)
    tmp_pts    := make([dynamic]Path_Node, 0, 1024)
    defer {
        delete(raw_path)
        delete(smooth_pts)
        delete(tmp_pts)
    }

    edge_f  := f64(net.world_edge)
    r_space := params.source_spacing

    for src in sources {
        if taken[src.idx] do continue
        sf, sx, sz := hydro_coords(src.idx)

        for dz in -r_space ..= r_space {
            for dx in -r_space ..= r_space {
                w := geo.cube_wrap_cell(sf, sx + i64(dx), sz + i64(dz), HYDRO_HALF)
                if w.ok do taken[hydro_idx(w.face, w.x, w.z)] = true
            }
        }

        clear(&raw_path)
        cur := src.idx
        hit_sea := false
        for step in 0 ..< 800 {
            append(&raw_path, cur)
            if hydro[cur].is_sea {
                hit_sea = true
                break
            }
            if step > 0 && claimed[cur] {
                hit_sea = true
                break
            }

            cf, cx, cz := hydro_coords(cur)
            next_id := parent[cur]
            for dir in 0 ..< 8 {
                w := geo.cube_wrap_cell(cf, cx + DX[dir], cz + DZ[dir], HYDRO_HALF)
                if !w.ok do continue
                nid := hydro_idx(w.face, w.x, w.z)
                if claimed[nid] && elev_work[nid] <= elev_work[cur] + 15.0 {
                    next_id = nid
                    break
                }
            }
            if next_id < 0 do break
            cur = next_id
        }

        if !hit_sea || len(raw_path) < params.min_path_cells do continue
        for id in raw_path do claimed[id] = true

        n_pts := len(raw_path)
        wy := make([]f32, n_pts, context.temp_allocator)

        cur_wy := max(f32(2.0), elev_work[raw_path[0]] - 2.0)
        for k in 0 ..< n_pts {
            id := raw_path[k]
            if hydro[id].is_sea {
                wy[k] = 0.0
            } else {
                cur_wy = min(cur_wy, max(f32(1.0), elev_work[id] - 2.0))
                wy[k] = cur_wy
            }
        }
        for k := n_pts - 2; k >= 0; k -= 1 {
            if !hydro[raw_path[k]].is_sea {
                wy[k] = max(wy[k], wy[k + 1] + 1.2)
            }
        }

        seg_start := 0
        for seg_start < n_pts - 1 {
            clear(&smooth_pts)
            run_face, ax, az := hydro_coords(raw_path[seg_start])
            append(&smooth_pts, Path_Node{
                face = run_face,
                x    = (f64(ax) + 0.5) * net.cell_blocks,
                z    = (f64(az) + 0.5) * net.cell_blocks,
                wy   = wy[seg_start],
                flow = flow_acc[raw_path[seg_start]],
            })

            k := seg_start + 1
            crossed_edge := false
            cross_node: Path_Node
            for k < n_pts {
                bf, bx, bz := hydro_coords(raw_path[k])
                if bf != run_face {
                // Сшиваем стык через ребро куба: дотягиваем ветку до граничной точки соседней грани
                    if ux, uz, uok := river_unwrap_point(run_face, bf, (f64(bx) + 0.5) * net.cell_blocks, (f64(bz) + 0.5) * net.cell_blocks, edge_f); uok {
                        cross_node = Path_Node{
                            face = run_face,
                            x = ux, z = uz,
                            wy = wy[k],
                            flow = flow_acc[raw_path[k]],
                        }
                        append(&smooth_pts, cross_node)
                        crossed_edge = true
                    }
                    break
                }
                append(&smooth_pts, Path_Node{
                    face = bf,
                    x    = (f64(bx) + 0.5) * net.cell_blocks,
                    z    = (f64(bz) + 0.5) * net.cell_blocks,
                    wy   = wy[k],
                    flow = flow_acc[raw_path[k]],
                })
                k += 1
            }
            seg_start = k

            if len(smooth_pts) < 2 do continue

            for _ in 0 ..< 2 {
                clear(&tmp_pts)
                append(&tmp_pts, smooth_pts[0])
                for pi in 0 ..< len(smooth_pts) - 1 {
                    a := smooth_pts[pi]
                    b := smooth_pts[pi + 1]
                    append(&tmp_pts, Path_Node{
                        face = run_face,
                        x = a.x * 0.75 + b.x * 0.25, z = a.z * 0.75 + b.z * 0.25,
                        wy = a.wy * 0.75 + b.wy * 0.25, flow = a.flow * 0.75 + b.flow * 0.25,
                    })
                    append(&tmp_pts, Path_Node{
                        face = run_face,
                        x = a.x * 0.25 + b.x * 0.75, z = a.z * 0.25 + b.z * 0.75,
                        wy = a.wy * 0.25 + b.wy * 0.75, flow = a.flow * 0.25 + b.flow * 0.75,
                    })
                }
                append(&tmp_pts, smooth_pts[len(smooth_pts) - 1])
                clear(&smooth_pts)
                for pt in tmp_pts do append(&smooth_pts, pt)
            }

            for pi in 0 ..< len(smooth_pts) - 1 {
                append_river_seg(net, run_face, smooth_pts[pi], smooth_pts[pi + 1])
            }
            _ = crossed_edge
        }
    }

    // 5. Индексируем сегменты в CSR бакет-сетку (6 x 256x256) со сквозным выходом на соседние грани
    pad_extra := params.meander_amp * 1.45
    for seg in net.segments {
        pad := f64(max(seg.vs0, seg.vs1)) + pad_extra
        min_bx := geo.octa_floor_div(i64(math.floor(min(seg.x0, seg.x1) - pad)), net.bucket_blocks)
        max_bx := geo.octa_floor_div(i64(math.floor(max(seg.x0, seg.x1) + pad)), net.bucket_blocks)
        min_bz := geo.octa_floor_div(i64(math.floor(min(seg.z0, seg.z1) - pad)), net.bucket_blocks)
        max_bz := geo.octa_floor_div(i64(math.floor(max(seg.z0, seg.z1) + pad)), net.bucket_blocks)

        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                w := geo.cube_wrap_cell(seg.face, bx, bz, RIVER_BUCKET_HALF)
                if !w.ok do continue
                bi := river_bucket_idx(w.face, w.x, w.z)
                net.bucket_count[bi] += 1
            }
        }
    }

    total_refs: i32 = 0
    for i in 0 ..< RIVER_BUCKET_COUNT {
        net.bucket_start[i] = total_refs
        total_refs += i32(net.bucket_count[i])
        net.bucket_count[i] = 0
    }
    resize(&net.bucket_items, int(total_refs))

    for seg, si in net.segments {
        pad := f64(max(seg.vs0, seg.vs1)) + pad_extra
        min_bx := geo.octa_floor_div(i64(math.floor(min(seg.x0, seg.x1) - pad)), net.bucket_blocks)
        max_bx := geo.octa_floor_div(i64(math.floor(max(seg.x0, seg.x1) + pad)), net.bucket_blocks)
        min_bz := geo.octa_floor_div(i64(math.floor(min(seg.z0, seg.z1) - pad)), net.bucket_blocks)
        max_bz := geo.octa_floor_div(i64(math.floor(max(seg.z0, seg.z1) + pad)), net.bucket_blocks)

        for bz in min_bz ..= max_bz {
            for bx in min_bx ..= max_bx {
                w := geo.cube_wrap_cell(seg.face, bx, bz, RIVER_BUCKET_HALF)
                if !w.ok do continue
                bi := river_bucket_idx(w.face, w.x, w.z)
                pos := net.bucket_start[bi] + i32(net.bucket_count[bi])
                net.bucket_items[pos] = i32(si)
                net.bucket_count[bi] += 1
            }
        }
    }

    fmt.println("[rivers] сгенерировано сегментов:", len(net.segments), "| ссылок в бакетах:", total_refs)
    return true
}