package noise

import "base:intrinsics"
import "core:math"
import "core:simd"
import "core:sys/info"

@(private = "file") PRIME_X  :: u32(501125321)
@(private = "file") PRIME_Y  :: u32(1136930381)
@(private = "file") PRIME_Z  :: u32(1720413743)
@(private = "file") HASH_MUL :: u32(0x27d4eb2d)

@(private = "file")
grad3_simd :: #force_inline proc "contextless" (
h: #simd[$W]u32,
x, y, z: #simd[W]f32,
) -> #simd[W]f32 {
    VecF :: #simd[W]f32
    VecU :: #simd[W]u32

    h15 := h & VecU(15)
    u := simd.select(simd.lanes_lt(h15, VecU(8)), x, y)
    m_12_14 := simd.lanes_eq(h15, VecU(12)) | simd.lanes_eq(h15, VecU(14))
    v_hi := simd.select(m_12_14, x, z)
    v := simd.select(simd.lanes_lt(h15, VecU(4)), y, v_hi)

    sign_u := simd.shl(h15 & VecU(1), VecU(31))
    sign_v := simd.shl(h15 & VecU(2), VecU(30))
    u_s := transmute(VecF)(transmute(VecU)u ~ sign_u)
    v_s := transmute(VecF)(transmute(VecU)v ~ sign_v)
    return u_s + v_s
}

@(private = "file")
hash3_simd :: #force_inline proc "contextless" (
seed_v, ix, iy, iz: #simd[$W]u32,
) -> #simd[W]u32 {
    VecU :: #simd[W]u32
    h := seed_v ~ (ix * VecU(PRIME_X)) ~ (iy * VecU(PRIME_Y)) ~ (iz * VecU(PRIME_Z))
    h *= VecU(HASH_MUL)
    return h ~ simd.shr(h, VecU(15))
}

@(private = "file")
simplex3_eval_simd :: #force_inline proc "contextless" (
x, y, z: #simd[$W]f32,
seed: i32,
) -> #simd[W]f32 {
    VecF :: #simd[W]f32
    VecI :: #simd[W]i32
    VecU :: #simd[W]u32

    F3     :: VecF(1.0 / 3.0)
    G3     :: VecF(1.0 / 6.0)
    G3_2   :: VecF(2.0 / 6.0)
    G3_3   :: VecF(3.0 / 6.0)
    ONE_F  :: VecF(1.0)
    ZERO_F :: VecF(0.0)
    R2_MAX :: VecF(0.6)
    SCALE  :: VecF(32.0)
    SEED_V := VecU(u32(seed))

    s := (x + y + z) * F3
    i_f := simd.floor(x + s)
    j_f := simd.floor(y + s)
    k_f := simd.floor(z + s)

    t := (i_f + j_f + k_f) * G3
    x0 := x - (i_f - t)
    y0 := y - (j_f - t)
    z0 := z - (k_f - t)

    x_ge_y := simd.lanes_ge(x0, y0)
    y_ge_z := simd.lanes_ge(y0, z0)
    x_ge_z := simd.lanes_ge(x0, z0)

    not_xy := simd.bit_not(x_ge_y)
    not_yz := simd.bit_not(y_ge_z)
    not_xz := simd.bit_not(x_ge_z)

    m_i1 := x_ge_y & x_ge_z
    m_j1 := not_xy & y_ge_z
    m_k1 := not_xz & not_yz

    m_i2 := x_ge_y | x_ge_z
    m_j2 := not_xy | y_ge_z
    m_k2 := not_xz | not_yz

    x1 := x0 - simd.select(m_i1, ONE_F, ZERO_F) + G3
    y1 := y0 - simd.select(m_j1, ONE_F, ZERO_F) + G3
    z1 := z0 - simd.select(m_k1, ONE_F, ZERO_F) + G3

    x2 := x0 - simd.select(m_i2, ONE_F, ZERO_F) + G3_2
    y2 := y0 - simd.select(m_j2, ONE_F, ZERO_F) + G3_2
    z2 := z0 - simd.select(m_k2, ONE_F, ZERO_F) + G3_2

    x3 := x0 - ONE_F + G3_3
    y3 := y0 - ONE_F + G3_3
    z3 := z0 - ONE_F + G3_3

    i_u := transmute(VecU)(cast(VecI)i_f)
    j_u := transmute(VecU)(cast(VecI)j_f)
    k_u := transmute(VecU)(cast(VecI)k_f)

    c0 := simd.max(ZERO_F, R2_MAX - (x0*x0 + y0*y0 + z0*z0))
    c0 *= c0
    n0 := (c0 * c0) * grad3_simd(hash3_simd(SEED_V, i_u, j_u, k_u), x0, y0, z0)

    c1 := simd.max(ZERO_F, R2_MAX - (x1*x1 + y1*y1 + z1*z1))
    c1 *= c1
    n1 := (c1 * c1) * grad3_simd(hash3_simd(SEED_V, i_u + (m_i1 & VecU(1)), j_u + (m_j1 & VecU(1)), k_u + (m_k1 & VecU(1))), x1, y1, z1)

    c2 := simd.max(ZERO_F, R2_MAX - (x2*x2 + y2*y2 + z2*z2))
    c2 *= c2
    n2 := (c2 * c2) * grad3_simd(hash3_simd(SEED_V, i_u + (m_i2 & VecU(1)), j_u + (m_j2 & VecU(1)), k_u + (m_k2 & VecU(1))), x2, y2, z2)

    c3 := simd.max(ZERO_F, R2_MAX - (x3*x3 + y3*y3 + z3*z3))
    c3 *= c3
    n3 := (c3 * c3) * grad3_simd(hash3_simd(SEED_V, i_u + VecU(1), j_u + VecU(1), k_u + VecU(1)), x3, y3, z3)

    return (n0 + n1 + n2 + n3) * SCALE
}

@(private = "file")
grad3_scalar :: #force_inline proc "contextless" (h: u32, x, y, z: f32) -> f32 {
    h15 := h & 15
    u := x if h15 < 8 else y
    v := y if h15 < 4 else (x if (h15 == 12 || h15 == 14) else z)
    return (u if (h15 & 1) == 0 else -u) + (v if (h15 & 2) == 0 else -v)
}

@(private = "file")
hash3_scalar :: #force_inline proc "contextless" (seed: u32, ix, iy, iz: u32) -> u32 {
    h := seed ~ (ix * PRIME_X) ~ (iy * PRIME_Y) ~ (iz * PRIME_Z)
    h *= HASH_MUL
    return h ~ (h >> 15)
}

simplex3_scalar :: #force_inline proc "contextless" (x, y, z: f32, seed: i32) -> f32 {
    F3 :: f32(1.0 / 3.0)
    G3 :: f32(1.0 / 6.0)

    s := (x + y + z) * F3
    i_f := math.floor(x + s)
    j_f := math.floor(y + s)
    k_f := math.floor(z + s)

    t := (i_f + j_f + k_f) * G3
    x0 := x - (i_f - t)
    y0 := y - (j_f - t)
    z0 := z - (k_f - t)

    x_ge_y := x0 >= y0
    y_ge_z := y0 >= z0
    x_ge_z := x0 >= z0

    i1 := u32(x_ge_y && x_ge_z)
    j1 := u32(!x_ge_y && y_ge_z)
    k1 := u32(!x_ge_z && !y_ge_z)
    i2 := u32(x_ge_y || x_ge_z)
    j2 := u32(!x_ge_y || y_ge_z)
    k2 := u32(!x_ge_z || !y_ge_z)

    x1, y1, z1 := x0 - f32(i1) + G3,       y0 - f32(j1) + G3,       z0 - f32(k1) + G3
    x2, y2, z2 := x0 - f32(i2) + 2.0 * G3, y0 - f32(j2) + 2.0 * G3, z0 - f32(k2) + 2.0 * G3
    x3, y3, z3 := x0 - 1.0 + 3.0 * G3,     y0 - 1.0 + 3.0 * G3,     z0 - 1.0 + 3.0 * G3

    iu, ju, ku := u32(i32(i_f)), u32(i32(j_f)), u32(i32(k_f))
    su := u32(seed)

    sum: f32 = 0.0
    if c := 0.6 - (x0*x0 + y0*y0 + z0*z0); c > 0.0 { c *= c; sum += c*c * grad3_scalar(hash3_scalar(su, iu,      ju,      ku),      x0, y0, z0) }
    if c := 0.6 - (x1*x1 + y1*y1 + z1*z1); c > 0.0 { c *= c; sum += c*c * grad3_scalar(hash3_scalar(su, iu + i1, ju + j1, ku + k1), x1, y1, z1) }
    if c := 0.6 - (x2*x2 + y2*y2 + z2*z2); c > 0.0 { c *= c; sum += c*c * grad3_scalar(hash3_scalar(su, iu + i2, ju + j2, ku + k2), x2, y2, z2) }
    if c := 0.6 - (x3*x3 + y3*y3 + z3*z3); c > 0.0 { c *= c; sum += c*c * grad3_scalar(hash3_scalar(su, iu + 1,  ju + 1,  ku + 1),  x3, y3, z3) }
    return sum * 32.0
}

@(private = "file")
simplex3_pos_batch :: #force_inline proc "contextless" (
$W: int,
out, px, py, pz: []f32,
seed: i32,
freq: f32,
) {
    VecF :: #simd[W]f32
    n := min(len(out), min(len(px), min(len(py), len(pz))))
    if n <= 0 do return

    p_out := raw_data(out)
    p_x   := raw_data(px)
    p_y   := raw_data(py)
    p_z   := raw_data(pz)
    fv    := VecF(freq)

    i := 0
    for ; i + W <= n; i += W {
        vx := intrinsics.unaligned_load((^VecF)(&p_x[i])) * fv
        vy := intrinsics.unaligned_load((^VecF)(&p_y[i])) * fv
        vz := intrinsics.unaligned_load((^VecF)(&p_z[i])) * fv
        intrinsics.unaligned_store((^VecF)(&p_out[i]), simplex3_eval_simd(vx, vy, vz, seed))
    }
    for ; i < n; i += 1 {
        p_out[i] = simplex3_scalar(p_x[i] * freq, p_y[i] * freq, p_z[i] * freq, seed)
    }
}

when ODIN_ARCH == .amd64 {
    @(private = "file", enable_target_feature = "avx2,fma")
    simplex3_pos_avx2 :: proc "contextless" (out, px, py, pz: []f32, seed: i32, freq: f32) {
        simplex3_pos_batch(8, out, px, py, pz, seed, freq)
    }
}

@(private = "file")
simplex3_pos_base :: proc "contextless" (out, px, py, pz: []f32, seed: i32, freq: f32) {
    simplex3_pos_batch(4, out, px, py, pz, seed, freq)
}

simplex3_pos_array :: proc "contextless" (out, px, py, pz: []f32, seed: i32, freq: f32 = 1.0) {
    when ODIN_ARCH == .amd64 {
        feats := info.cpu_features()
        if .avx2 in feats && .fma in feats {
            simplex3_pos_avx2(out, px, py, pz, seed, freq)
            return
        }
    }
    simplex3_pos_base(out, px, py, pz, seed, freq)
}

simplex2_scalar :: #force_inline proc "contextless" (x, y: f32, seed: i32) -> f32 {
    F2 :: f32(0.3660254037844386)
    G2 :: f32(0.21132486540518713)

    s := (x + y) * F2
    i_f, j_f := math.floor(x + s), math.floor(y + s)
    t := (i_f + j_f) * G2
    x0, y0 := x - (i_f - t), y - (j_f - t)

    i1 := u32(x0 > y0)
    j1 := u32(1) - i1

    x1, y1 := x0 - f32(i1) + G2,   y0 - f32(j1) + G2
    x2, y2 := x0 - 1.0 + 2.0 * G2, y0 - 1.0 + 2.0 * G2

    grad2 :: #force_inline proc "contextless" (ix, iy, su: u32, dx, dy: f32) -> f32 {
        c := 0.5 - (dx*dx + dy*dy)
        if c <= 0.0 do return 0.0
        h := (su ~ (ix * PRIME_X) ~ (iy * PRIME_Y)) * HASH_MUL
        h = (h ~ (h >> 15)) & 7
        gx, gy: f32
        switch h {
        case 0: gx, gy =  1,  1
        case 1: gx, gy = -1,  1
        case 2: gx, gy =  1, -1
        case 3: gx, gy = -1, -1
        case 4: gx, gy =  1,  0
        case 5: gx, gy = -1,  0
        case 6: gx, gy =  0,  1
        case:   gx, gy =  0, -1
        }
        c *= c
        return c * c * (gx * dx + gy * dy)
    }

    iu, ju, su := u32(i32(i_f)), u32(i32(j_f)), u32(seed)
    return (grad2(iu, ju, su, x0, y0) + grad2(iu + i1, ju + j1, su, x1, y1) + grad2(iu + 1, ju + 1, su, x2, y2)) * 70.0
}

simplex2_grid :: proc "contextless" (
out: []f32,
x_start, y_start: f32,
nx, ny: int,
x_step, y_step: f32,
seed: i32,
) {
    idx := 0
    for gy in 0 ..< ny {
        py := y_start + f32(gy) * y_step
        for gx in 0 ..< nx {
            out[idx] = simplex2_scalar(x_start + f32(gx) * x_step, py, seed)
            idx += 1
        }
    }
}