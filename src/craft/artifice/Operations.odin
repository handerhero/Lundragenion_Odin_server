package artifice

import "core:math"
import "../../contracts"

ops_load_default_catalog :: proc "contextless" (dst: []contracts.Material_Entry) -> int {
    n := min(len(dst), len(DEFAULT_MATERIALS))
    for i in 0 ..< n {
        dst[i] = DEFAULT_MATERIALS[i]
    }
    return n
}

ops_append_material :: proc "contextless" (
catalog: []contracts.Material_Entry,
count: ^int,
entry: contracts.Material_Entry,
) -> bool {
    if count == nil || count^ < 0 || count^ >= len(catalog) {
        return false
    }
    catalog[count^] = entry
    count^ += 1
    return true
}

ops_find_material :: proc "contextless" (
catalog: []contracts.Material_Entry,
id: contracts.Material_ID,
) -> (contracts.Material_Entry, bool) {
    for i in 0 ..< len(catalog) {
        if catalog[i].id == id {
            return catalog[i], true
        }
    }
    return {}, false
}

ops_project_haar_16 :: proc "contextless" (raw: [16]f32) -> [16]f32 {
    out: [16]f32
    for row in 0 ..< 16 {
        acc: f32 = 0
        for col in 0 ..< 16 {
            acc += HAAR_16[row][col] * raw[col]
        }
        out[row] = acc
    }
    return out
}

// Вычисляет взвешенное среднее и геометрический диссонанс сырья по осям Хаара
ops_compute_moments :: proc "contextless" (
haar_inputs: [][16]f32,
components: []contracts.Component_Input,
) -> (mean_w: [16]f32, delta_w: [16]f32, ok: bool) {
    n := len(haar_inputs)
    if n == 0 || n != len(components) {
        return {}, {}, false
    }

    total_weight: f32 = 0
    for c in components {
        if c.weight <= 0 {
            return {}, {}, false
        }
        total_weight += c.weight
    }
    if total_weight <= 1e-6 {
        return {}, {}, false
    }

    for i in 0 ..< n {
        w_norm := components[i].weight / total_weight
        for j in 0 ..< 16 {
            mean_w[j] += w_norm * haar_inputs[i][j]
        }
    }

    for i in 0 ..< n {
        w_norm := components[i].weight / total_weight
        for j in 0 ..< 16 {
            diff := haar_inputs[i][j] - mean_w[j]
            delta_w[j] += w_norm * diff * diff
        }
    }

    for j in 0 ..< 16 {
        delta_w[j] = math.sqrt(delta_w[j])
    }

    return mean_w, delta_w, true
}

ops_collapse_sigmas :: proc "contextless" (
delta_w: [16]f32,
skills: contracts.Branch_Skills,
) -> [16]f32 {
    sigmas: [16]f32
    for j in 0 ..< 16 {
        branch := AXIS_TO_BRANCH[j]
        s := max(f32(0), skills[branch])
        sigmas[j] = (SIGMA_BASE + ALPHA_DISSONANCE * delta_w[j]) / (1.0 + BETA_SKILL * s)
    }
    return sigmas
}

// Чистая аппроксимация erf(x) (Абрамовиц и Стиган, ошибка < 1.5e-7) без context
@(private = "file")
erf_f32 :: proc "contextless" (x: f32) -> f32 {
    sign := f32(1.0)
    ax := x
    if ax < 0 {
        sign = -1.0
        ax = -ax
    }
    t := f32(1.0) / (1.0 + 0.3275911 * ax)
    y := f32(1.0) - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * math.exp(-ax * ax)
    return sign * y
}

ops_estimate_clean_probability :: proc "contextless" (
sigmas: [16]f32,
depth: contracts.Artifice_Depth,
) -> f32 {
    dims := int(depth)
    p_total: f32 = 1.0
    for j in 0 ..< dims {
        p_axis := erf_f32(TOLERANCES[j] / (sigmas[j] * math.SQRT_TWO))
        p_total *= clamp(p_axis, 0.0, 1.0)
    }
    return p_total
}

@(private = "file")
next_u01 :: proc "contextless" (rng: ^u64) -> f32 {
// SplitMix64
    rng^ += 0x9E3779B97F4A7C15
    z := rng^
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    z = z ~ (z >> 31)
    // Используем старшие 24 бита для равномерного (0, 1]
    u := f32((z >> 40) + 1) / f32(1 << 24)
    return clamp(u, 1e-6, 1.0)
}

ops_sample_collapse :: proc "contextless" (
mean_w: [16]f32,
sigmas: [16]f32,
depth: contracts.Artifice_Depth,
rng: ^u64,
) -> (collapsed: [16]f32, breached_mask: u16, breach_count: int) {
    dims := int(depth)
    // Бокс-Мюллер попарно для всех активных осей
    for j := 0; j < dims; j += 2 {
        u1 := next_u01(rng)
        u2 := next_u01(rng)
        mag := math.sqrt(-2.0 * math.ln(u1))
        z0 := mag * math.cos(math.TAU * u2)
        z1 := mag * math.sin(math.TAU * u2)

        e0 := z0 * sigmas[j]
        collapsed[j] = mean_w[j] + e0
        if math.abs(e0) > TOLERANCES[j] {
            breached_mask |= u16(1) << u16(j)
            breach_count += 1
        }

        if j + 1 < dims {
            e1 := z1 * sigmas[j + 1]
            collapsed[j + 1] = mean_w[j + 1] + e1
            if math.abs(e1) > TOLERANCES[j + 1] {
                breached_mask |= u16(1) << u16(j + 1)
                breach_count += 1
            }
        }
    }
    return collapsed, breached_mask, breach_count
}

ops_compute_compasses :: proc "contextless" (
w: [16]f32,
sigmas: [16]f32,
) -> [4]contracts.Compass_Telemetry {
    out: [4]contracts.Compass_Telemetry
    rad_to_deg :: f32(180.0 / math.PI)

    for k in 0 ..< 4 {
        u := w[8 + 2 * k]
        v := w[9 + 2 * k]
        r := math.sqrt(u * u + v * v)
        sig_k := 0.5 * (sigmas[8 + 2 * k] + sigmas[9 + 2 * k])

        angle := f32(0)
        blur := f32(90.0)
        if r > 1e-5 {
            angle = math.atan2(v, u) * rad_to_deg
            blur = math.asin(min(f32(1.0), sig_k / r)) * rad_to_deg
        }
        out[k] = contracts.Compass_Telemetry{
            radius        = r,
            angle_deg     = angle,
            blur_half_deg = blur,
        }
    }
    return out
}

ops_evaluate_phenomena :: proc "contextless" (
w: [16]f32,
depth: contracts.Artifice_Depth,
) -> [24]f32 {
    out: [24]f32
    dims := int(depth)

    // Ступень I: 4 базовых потенциала
    for k in 0 ..< 4 {
        out[k] = max(f32(0), w[k] * 0.5)
    }

    // Ступень II: 8 полярных свойств
    if dims >= 8 {
        for k in 0 ..< 4 {
            p := w[4 + k]
            out[4 + 2 * k]     = max(f32(0),  p - 4.0)
            out[4 + 2 * k + 1] = max(f32(0), -p - 4.0)
        }
    }

    // Ступень III: 12 межаспектных фазовых резонансов
    if dims >= 16 {
        for idx in 0 ..< 6 {
            a := int(RESONANCE_PAIRS[idx][0])
            b := int(RESONANCE_PAIRS[idx][1])
            dot := (w[8 + 2 * a] * w[8 + 2 * b] + w[9 + 2 * a] * w[9 + 2 * b]) * 0.1
            out[12 + 2 * idx]     = max(f32(0),  dot - 2.5)
            out[12 + 2 * idx + 1] = max(f32(0), -dot - 2.5)
        }
    }
    return out
}