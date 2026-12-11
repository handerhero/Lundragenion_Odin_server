package rivers

import "core:math"
import geo "../geoologial"

@(private = "package")
smoothstep_f32 :: #force_inline proc "contextless" (edge0, edge1, x: f32) -> f32 {
    t := clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)
}

@(private = "package")
hydro_idx :: #force_inline proc "contextless" (face: geo.Cube_Face, hx, hz: i64) -> i32 {
    return i32(int(face) * HYDRO_FACE_COUNT + int(hz + HYDRO_HALF) * HYDRO_EDGE + int(hx + HYDRO_HALF))
}

@(private = "package")
hydro_coords :: #force_inline proc "contextless" (idx: i32) -> (face: geo.Cube_Face, hx, hz: i64) {
    fi := int(idx) / HYDRO_FACE_COUNT
    rem := int(idx) % HYDRO_FACE_COUNT
    face = geo.Cube_Face(fi)
    hz = i64(rem / HYDRO_EDGE - HYDRO_HALF)
    hx = i64(rem % HYDRO_EDGE - HYDRO_HALF)
    return
}

@(private = "package")
river_bucket_idx :: #force_inline proc "contextless" (face: geo.Cube_Face, bx, bz: i64) -> int {
    return int(face) * RIVER_BUCKET_FACE_COUNT + int(bz + RIVER_BUCKET_HALF) * RIVER_BUCKET_EDGE + int(bx + RIVER_BUCKET_HALF)
}

@(private = "package")
pf_less :: #force_inline proc "contextless" (a, b: PF_Node) -> bool {
    if a.spill != b.spill do return a.spill < b.spill
    return a.hops < b.hops
}

@(private = "package")
pf_push :: proc(heap: ^[dynamic]PF_Node, v: PF_Node) {
    append(heap, v)
    i := len(heap) - 1
    for i > 0 {
        p := (i - 1) >> 1
        if !pf_less(heap[i], heap[p]) do break
        heap[i], heap[p] = heap[p], heap[i]
        i = p
    }
}

@(private = "package")
pf_pop :: proc(heap: ^[dynamic]PF_Node) -> PF_Node {
    top := heap[0]
    last := pop(heap)
    n := len(heap)
    if n > 0 {
        heap[0] = last
        i := 0
        for {
            l := (i << 1) + 1
            if l >= n do break
            r := l + 1
            best := l
            if r < n && pf_less(heap[r], heap[l]) do best = r
            if !pf_less(heap[best], heap[i]) do break
            heap[i], heap[best] = heap[best], heap[i]
            i = best
        }
    }
    return top
}

@(private = "file")
bucket_index_at :: #force_inline proc "contextless" (net: ^River_Network, face: geo.Cube_Face, gx, gz: i64) -> (bi: int, ok: bool) {
    bx := geo.octa_floor_div(gx, net.bucket_blocks)
    bz := geo.octa_floor_div(gz, net.bucket_blocks)
    w := geo.cube_wrap_cell(face, bx, bz, RIVER_BUCKET_HALF)
    if !w.ok do return 0, false
    return river_bucket_idx(w.face, w.x, w.z), true
}

// Непрерывная развёртка вещественных координат соседней грани в касательную плоскость ref_face
@(private = "package")
river_unwrap_point :: proc "contextless" (
ref_face, target_face: geo.Cube_Face,
tx, tz, edge_f: f64,
) -> (ux, uz: f64, ok: bool) {
    if ref_face == target_face do return tx, tz, true
    for d in 0 ..< 4 {
        tr := geo.CUBE_EDGE_TABLE[ref_face][d]
        if tr.next_face != target_face do continue
        // Поворот непрерывной точки вокруг начала координат (0,0) грани на (4 - tr.rot90)
        rx, rz: f64
        switch (4 - tr.rot90) & 3 {
        case 0: rx, rz =  tx,  tz
        case 1: rx, rz = -tz,  tx
        case 2: rx, rz = -tx, -tz
        case:   rx, rz =  tz, -tx
        }
        switch d {
        case 0: rx += edge_f
        case 1: rz += edge_f
        case 2: rx -= edge_f
        case:   rz -= edge_f
        }
        return rx, rz, true
    }
    return 0, 0, false
}

river_chunk_may_have_rivers :: proc "contextless" (net: ^River_Network, face: geo.Cube_Face, world_x, world_z, chunk_edge: i64) -> bool {
    if net == nil || len(net.bucket_count) == 0 do return false
    corners := [4][2]i64{
        {world_x, world_z},
        {world_x + chunk_edge - 1, world_z},
        {world_x, world_z + chunk_edge - 1},
        {world_x + chunk_edge - 1, world_z + chunk_edge - 1},
    }
    for c in corners {
        if bi, ok := bucket_index_at(net, face, c[0], c[1]); ok && net.bucket_count[bi] > 0 {
            return true
        }
    }
    return false
}

// Выборка влияния рек в точке (face, gx, gz) со сферически-непрерывным меандром (без швов на рёбрах)
river_sample_at :: proc "contextless" (
net: ^River_Network,
face: geo.Cube_Face,
gx, gz: i64,
base_h: f32,
params := DEFAULT_RIVER_PARAMS,
) -> River_Sample {
    res := River_Sample{out_h = base_h}
    if net == nil || len(net.bucket_count) == 0 do return res

    w_pt := geo.cube_wrap_cell(face, gx, gz, net.half_edge)
    if !w_pt.ok do return res

    bi, ok := bucket_index_at(net, w_pt.face, w_pt.x, w_pt.z)
    if !ok do return res

    cnt := int(net.bucket_count[bi])
    if cnt == 0 do return res

    fx := f64(w_pt.x)
    fz := f64(w_pt.z)

    // 3D-меандр в касательной плоскости сферы — 100% инвариантен к поворотам граней на рёбрах
    px, pz := geo.cube_norm(fx + 0.5, fz + 0.5)
    v := geo.cube_decode(w_pt.face, px, pz)
    b := geo.CUBE_FACE_BASIS[w_pt.face]
    amp := params.meander_amp
    m3 := [3]f64{
        (math.sin(v[1] * 12800.0 + v[2] * 4200.0) + 0.30 * math.sin(v[1] * 45300.0 + v[0] * 11200.0)) * amp,
        (math.sin(v[2] * 12800.0 + v[0] * 4200.0) + 0.30 * math.sin(v[2] * 45300.0 + v[1] * 11200.0)) * amp,
        (math.sin(v[0] * 12800.0 + v[1] * 4200.0) + 0.30 * math.sin(v[0] * 45300.0 + v[2] * 11200.0)) * amp,
    }
    wx := fx + (m3[0]*b.u[0] + m3[1]*b.u[1] + m3[2]*b.u[2])
    wz := fz + (m3[0]*b.v[0] + m3[1]*b.v[1] + m3[2]*b.v[2])

    edge_f := f64(net.world_edge)
    start  := int(net.bucket_start[bi])
    best_wy: f32 = 0.0

    for k in 0 ..< cnt {
        seg := net.segments[net.bucket_items[start + k]]
        sx0, sz0, ok0 := river_unwrap_point(w_pt.face, seg.face, seg.x0, seg.z0, edge_f)
        sx1, sz1, ok1 := river_unwrap_point(w_pt.face, seg.face, seg.x1, seg.z1, edge_f)
        if !ok0 || !ok1 do continue

        dx := sx1 - sx0
        dz := sz1 - sz0
        len2 := dx*dx + dz*dz
        if len2 < 1e-6 do continue

        t := clamp(((wx - sx0)*dx + (wz - sz0)*dz) / len2, 0.0, 1.0)
        qpx := sx0 + dx * t
        qpz := sz0 + dz * t
        dist := f32(math.sqrt((wx - qpx)*(wx - qpx) + (wz - qpz)*(wz - qpz)))

        tf := f32(t)
        vs := seg.vs0 + (seg.vs1 - seg.vs0) * tf
        if dist >= vs do continue

        res.in_valley = true
        rw := seg.w0  + (seg.w1  - seg.w0)  * tf
        rd := seg.d0  + (seg.d1  - seg.d0)  * tf
        wy := seg.wy0 + (seg.wy1 - seg.wy0) * tf

        valley_t := smoothstep_f32(rw, vs, dist)
        bank_h := wy + 2.5
        if res.out_h > bank_h {
            res.out_h = bank_h + (res.out_h - bank_h) * valley_t
        }

        if dist < rw * 1.2 {
            bed_t := clamp(dist / (rw * 1.2), 0.0, 1.0)
            profile := 1.0 - bed_t * bed_t
            target_bed := wy - rd * profile
            if target_bed < res.out_h do res.out_h = target_bed

            if dist < rw && wy > 0.0 {
                if !res.has_water || wy > best_wy {
                    best_wy = wy
                    res.has_water = true
                }
            }
        }
    }

    res.water_y = best_wy
    return res
}