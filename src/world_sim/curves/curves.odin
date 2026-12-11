package curves

import "core:math"

// --- Базовые C2 / C_inf примитивы ---

sigmoid :: #force_inline proc(x: f32) -> f32 {
    xc := clamp(x, f32(-40.0), f32(40.0))
    if xc >= 0.0 do return 1.0 / (1.0 + math.exp(-xc))
    e := math.exp(xc)
    return e / (1.0 + e)
}

// Квинтичный сплайн Эрмита (C2-гладкий, с нулевой производной и точным 0.0 до lo!)
smooth5 :: #force_inline proc(x, lo, hi: f32) -> f32 {
    if hi <= lo do return 1.0 if x >= hi else 0.0
    t := clamp((x - lo) / (hi - lo), f32(0.0), f32(1.0))
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
}

// Гладкая замена max(0, x) без излома в нуле
softplus :: #force_inline proc(x, sharp: f32) -> f32 {
    z := clamp(x * sharp, f32(-40.0), f32(40.0))
    if z > 20.0 do return x
    return math.ln(1.0 + math.exp(z)) / sharp
}

// Кривая насыщения Хилла (0 -> 0, x=k -> 0.5, inf -> 1.0), без math.pow для целых степеней 2..4
hill2 :: #force_inline proc(x, k: f32) -> f32 {
    xp := max(f32(0.0), x); x2 := xp * xp; k2 := k * k
    return x2 / max(f32(1e-12), x2 + k2)
}

hill3 :: #force_inline proc(x, k: f32) -> f32 {
    xp := max(f32(0.0), x); x3 := xp * xp * xp; k3 := k * k * k
    return x3 / max(f32(1e-12), x3 + k3)
}

hill4 :: #force_inline proc(x, k: f32) -> f32 {
    xp := max(f32(0.0), x); x2 := xp * xp; x4 := x2 * x2
    k2 := k * k; k4 := k2 * k2
    return x4 / max(f32(1e-12), x4 + k4)
}

hill_n :: #force_inline proc(x, k, n: f32) -> f32 {
    xp := max(f32(0.0), x)
    if xp <= 0.0 do return 0.0
    xn := math.pow(xp, n)
    kn := math.pow(max(f32(1e-6), k), n)
    return xn / (xn + kn)
}

// Плавное затухание Хилла (0 -> 1.0, x=k -> 0.5, inf -> 0.0)
hill_decay2 :: #force_inline proc(x, k: f32) -> f32 {
    return 1.0 - hill2(x, k)
}

// Гауссово "окно" с пиком 1.0 в точке center
bell :: #force_inline proc(x, center, width: f32) -> f32 {
    d := (x - center) / max(f32(1e-4), width)
    return math.exp(-0.5 * d * d)
}

// Перевод годовой интенсивности событий (events/year) в точную вероятность шага dt_days
rate_to_prob :: #force_inline proc(annual_rate, dt_days: f32) -> f32 {
    if annual_rate <= 0.0 || dt_days <= 0.0 do return 0.0
    return clamp(1.0 - math.exp(-annual_rate * (dt_days / 360.0)), f32(0.0), f32(0.99))
}

// =========================================================================
// Откалиброванные предметные кривые симуляции (замена порогов)
// =========================================================================

// 1. Двухслойная горная добыча (плавный уход с 5% поверхности на сотни метров вглубь)
mining_depth_mult :: proc(dep_frac, tech_f, magic_f, input_support: f32, is_mana: bool) -> f32 {
    dep := clamp(dep_frac, f32(0.0), f32(0.99))
    w_deep := sigmoid(110.0 * (dep - 0.05))
    shallow_part := 1.0 - 0.15 * min(dep / 0.05, f32(1.2))

    deep_excess := softplus(dep - 0.05, 40.0)
    req_tech := 0.42 + 0.68 * deep_excess
    skill := (magic_f * 0.85 + tech_f * 0.25) if is_mana else tech_f
    tech_ready := 0.15 + 1.20 * hill_n(skill / max(f32(0.1), req_tech), 1.0, 2.5)
    deep_part := (0.85 / (1.0 + 3.0 * deep_excess)) * tech_ready * input_support

    return clamp((1.0 - w_deep) * shallow_part + w_deep * deep_part, f32(0.04), f32(1.25))
}

// 2. Биологический стресс голода (0..1 без скачка на 0.91)
famine_stress :: #force_inline proc(w_real: f32) -> f32 {
    return smooth5(1.02 - w_real, 0.0, 0.42)
}

// 3. Влияние перепроизводства элит на легитимность (без жёсткого пола 0.05)
elite_legit_factor :: #force_inline proc(elite_overprod: f32) -> f32 {
    excess := softplus(elite_overprod - 0.95, 6.0)
    return clamp(hill_decay2(excess, 1.6), f32(0.05), f32(1.0))
}

// 4. Гниение и тоталитаризм (возвращают годовую интенсивность / вероятность тика)
kleptocracy_prob_day :: #force_inline proc(rot_index: f32) -> f32 {
    return rate_to_prob(0.28 * smooth5(rot_index, 0.28, 0.68), 1.0)
}

klepto_recovery_prob_day :: #force_inline proc(rot_index, ruler_comp: f32) -> f32 {
    clean := smooth5(0.42 - rot_index, 0.0, 0.30) * smooth5(ruler_comp, 0.85, 1.35)
    return rate_to_prob(0.35 * clean, 1.0)
}

totalitarian_prob_15d :: #force_inline proc(rot_mil_score: f32) -> f32 {
    return rate_to_prob(0.45 * hill4(rot_mil_score, 0.55), 15.0)
}

oligarch_flight_prob_15d :: #force_inline proc(flee_urgency: f32) -> f32 {
    return rate_to_prob(0.35 * hill_n(flee_urgency, 0.45, 3.5), 15.0)
}

// 5. Дефолт и порча монеты
bank_default_prob_day :: #force_inline proc(debt_ratio, credit_trust: f32) -> f32 {
    lo := 0.45 + 0.45 * credit_trust
    hi := lo + 1.10
    return rate_to_prob(0.40 * smooth5(debt_ratio, lo, hi), 1.0)
}

debasement_prob_day :: #force_inline proc(fiscal_stress: f32) -> f32 {
    return rate_to_prob(1.20 * smooth5(fiscal_stress, 0.90, 2.00), 1.0)
}

// 6. Перевороты, сепаратизм, конституционные реформы
palace_coup_prob_15d :: #force_inline proc(plot_ratio, throne_value: f32) -> f32 {
    lam := 0.85 * smooth5(plot_ratio, 0.30, 0.68) * (0.25 + 0.75 * clamp(throne_value, 0.0, 1.2))
    return rate_to_prob(lam, 15.0)
}

separatism_prob_15d :: #force_inline proc(sep_drive: f32) -> f32 {
    return rate_to_prob(0.35 * hill3(max(f32(0.0), sep_drive - 0.25), 0.45), 15.0)
}

reform_prob_15d :: #force_inline proc(reform_share, leg_stress: f32) -> f32 {
    lam := 0.40 * smooth5(reform_share, 0.32, 0.70) * smooth5(leg_stress, 0.20, 0.75)
    return rate_to_prob(lam, 15.0)
}

// 7. Дипломатия и Война
alliance_form_prob_7d :: #force_inline proc(affinity: f32, ally_cnt: int) -> f32 {
    sat := math.exp(-0.85 * f32(max(0, ally_cnt)))
    return rate_to_prob(0.25 * smooth5(affinity, 0.05, 0.55) * sat, 7.0)
}

alliance_break_prob_7d :: #force_inline proc(affinity: f32, is_tot_mismatch: bool) -> f32 {
    lam := 0.60 * smooth5(-affinity, -0.05, 0.40) + (0.25 if is_tot_mismatch else 0.0)
    return rate_to_prob(lam, 7.0)
}

war_init_prob_7d :: #force_inline proc(drive, power_ratio, psi: f32) -> f32 {
    feas := smooth5(power_ratio, 0.50, 1.35)
    stab := 1.0 - 0.75 * smooth5(psi, 0.35, 0.75)
    return rate_to_prob(0.32 * hill3(drive, 0.45) * feas * stab, 7.0)
}

peace_treaty_prob_day :: #force_inline proc(exhaustion: f32) -> f32 {
    return rate_to_prob(5.0 * hill_n(exhaustion, 1.35, 3.5), 1.0)
}

// 8. Армия: голод и мародёрство (без скачков на 0.25 и 0.35)
army_starvation_factor :: #force_inline proc(supply: f32) -> f32 {
    return smooth5(0.38 - supply, 0.0, 0.36)
}

army_looting_intensity :: #force_inline proc(cohesion: f32) -> f32 {
    return smooth5(0.45 - cohesion, 0.0, 0.35)
}

// 9. Старение Гомперца-Вейбулла и Религиозные расколы
aging_health_loss_mean :: #force_inline proc(age, max_lifespan: u8) -> f32 {
    a := f32(age) / f32(max(u8(20), max_lifespan))
    a2 := a * a
    return 2.0 + 22.0 * a2 * a2
}

schism_spark_prob_day :: #force_inline proc(schism_drive: f32) -> f32 {
    return rate_to_prob(0.008 * hill_n(schism_drive, 0.55, 3.5), 1.0)
}
// 10. Эффективность медицины (0..1): алхимия/травы Reagents + технологии + академии + магия
medicine_effect :: #force_inline proc(reag_ratio, tech_f, acad_f, magic_f: f32) -> f32 {
    supply    := clamp(reag_ratio, 0.0, 1.5)
    knowledge := clamp(0.50 * tech_f + 0.30 * acad_f + 0.20 * magic_f, 0.05, 1.40)
    return hill2(0.55 * supply + 0.45 * knowledge, 0.65)
}

// 11. Покрытие социальной политики (0..1): местная помощь провинции + дотации центра
social_welfare_effect :: #force_inline proc(local_spend_ratio, state_support: f32) -> f32 {
    return hill2(max(f32(0.0), local_spend_ratio) + max(f32(0.0), state_support), 0.55)
}