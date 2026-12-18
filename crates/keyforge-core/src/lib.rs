#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Core typing geometry, adaptive spatial tap hitboxes, geometric swipe decoder,
//! smart autocorrect suppression, autocorrect revert, and extension-local undo ring.

/// Normalized 2D point in keyboard coordinates (`x` in 0.0..=1.0, `y` in 0.0..=1.0).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TouchPoint {
    pub x: f32,
    pub y: f32,
    pub timestamp_ms: u64,
}

/// Logical key definition on the active keyboard layout.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct KeyAnchor {
    pub codepoint: u32,
    pub center_x: f32,
    pub center_y: f32,
}

/// Ranked candidate produced by spatial tap scoring.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TapCandidate {
    pub codepoint: u32,
    pub distance_sq: f32,
}

/// Adaptive hitbox engine that tracks rolling per-key touch-centroid drift.
#[derive(Debug, Clone)]
pub struct AdaptiveHitboxModel {
    anchors: Vec<KeyAnchor>,
    drift_x: Vec<f32>,
    drift_y: Vec<f32>,
    smoothing: f32,
    max_drift: f32,
}

impl AdaptiveHitboxModel {
    /// Create a new adaptive hitbox model for a QWERTY layout.
    pub fn qwerty_default() -> Self {
        let rows: [&str; 3] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"];
        let mut anchors = Vec::with_capacity(26);
        for (row_idx, row) in rows.iter().enumerate() {
            let count = row.chars().count();
            let row_offset = match row_idx {
                0 => 0.0_f32,
                1 => 0.05_f32,
                _ => 0.15_f32,
            };
            let y = match row_idx {
                0 => 0.2_f32,
                1 => 0.5_f32,
                _ => 0.8_f32,
            };
            let step = if count > 0 {
                (1.0_f32 - row_offset * 2.0_f32) / (count as f32)
            } else {
                0.1_f32
            };
            for (col_idx, ch) in row.chars().enumerate() {
                let x = row_offset + step * (col_idx as f32 + 0.5_f32);
                anchors.push(KeyAnchor {
                    codepoint: ch as u32,
                    center_x: x,
                    center_y: y,
                });
            }
        }
        let len = anchors.len();
        Self {
            anchors,
            drift_x: vec![0.0; len],
            drift_y: vec![0.0; len],
            smoothing: 0.15,
            max_drift: 0.04,
        }
    }

    /// Look up the effective `(x, y)` center for an ASCII lowercase letter.
    pub fn key_center(&self, ch: char) -> Option<(f32, f32)> {
        let cp = ch.to_ascii_lowercase() as u32;
        for (idx, anchor) in self.anchors.iter().enumerate() {
            if anchor.codepoint == cp {
                let dx = self.drift_x.get(idx).copied().unwrap_or(0.0);
                let dy = self.drift_y.get(idx).copied().unwrap_or(0.0);
                return Some((anchor.center_x + dx, anchor.center_y + dy));
            }
        }
        None
    }

    /// Resolve the closest key codepoint to a normalized touch point.
    pub fn resolve_tap(&self, x: f32, y: f32) -> Option<TapCandidate> {
        let mut best: Option<TapCandidate> = None;
        for (idx, anchor) in self.anchors.iter().enumerate() {
            let dx_offset = self.drift_x.get(idx).copied().unwrap_or(0.0);
            let dy_offset = self.drift_y.get(idx).copied().unwrap_or(0.0);
            let dx = x - (anchor.center_x + dx_offset);
            let dy = y - (anchor.center_y + dy_offset);
            let dist_sq = dx * dx + dy * dy;
            let is_better = match best {
                None => true,
                Some(current) => dist_sq < current.distance_sq,
            };
            if is_better {
                best = Some(TapCandidate {
                    codepoint: anchor.codepoint,
                    distance_sq: dist_sq,
                });
            }
        }
        best
    }

    /// Return up to `limit` nearest keys sorted by squared distance.
    pub fn resolve_tap_top_k(&self, x: f32, y: f32, limit: usize) -> Vec<TapCandidate> {
        let mut all = Vec::with_capacity(self.anchors.len());
        for (idx, anchor) in self.anchors.iter().enumerate() {
            let dx_offset = self.drift_x.get(idx).copied().unwrap_or(0.0);
            let dy_offset = self.drift_y.get(idx).copied().unwrap_or(0.0);
            let dx = x - (anchor.center_x + dx_offset);
            let dy = y - (anchor.center_y + dy_offset);
            all.push(TapCandidate {
                codepoint: anchor.codepoint,
                distance_sq: dx * dx + dy * dy,
            });
        }
        all.sort_by(|a, b| a.distance_sq.total_cmp(&b.distance_sq));
        all.truncate(limit);
        all
    }

    /// Update rolling touch drift when a tap is confirmed for a given codepoint.
    pub fn record_confirmed_tap(&mut self, codepoint: u32, x: f32, y: f32) {
        for (idx, anchor) in self.anchors.iter().enumerate() {
            if anchor.codepoint == codepoint {
                if let (Some(dx_slot), Some(dy_slot)) =
                    (self.drift_x.get_mut(idx), self.drift_y.get_mut(idx))
                {
                    let target_dx = (x - anchor.center_x).clamp(-self.max_drift, self.max_drift);
                    let target_dy = (y - anchor.center_y).clamp(-self.max_drift, self.max_drift);
                    *dx_slot += (target_dx - *dx_slot) * self.smoothing;
                    *dy_slot += (target_dy - *dy_slot) * self.smoothing;
                }
                break;
            }
        }
    }

    /// Classify whether a touch travel distance (in points) is a tap or a glide gesture.
    pub fn is_glide_gesture(travel_points: f32) -> bool {
        travel_points >= 15.0
    }

    pub fn shrink_to_fit(&mut self) {
        self.anchors.shrink_to_fit();
        self.drift_x.shrink_to_fit();
        self.drift_y.shrink_to_fit();
    }

    /// Export non-zero per-key touch-centroid drift offsets for persistence.
    pub fn export_drift(&self) -> Vec<(u32, f32, f32)> {
        let mut out = Vec::new();
        for (idx, anchor) in self.anchors.iter().enumerate() {
            let dx = self.drift_x.get(idx).copied().unwrap_or(0.0);
            let dy = self.drift_y.get(idx).copied().unwrap_or(0.0);
            if dx.abs() > 1e-5 || dy.abs() > 1e-5 {
                out.push((anchor.codepoint, dx, dy));
            }
        }
        out
    }

    /// Restore persisted per-key touch-centroid drift offsets (clamped safely).
    pub fn import_drift(&mut self, entries: &[(u32, f32, f32)]) {
        for &(cp, dx, dy) in entries {
            for (idx, anchor) in self.anchors.iter().enumerate() {
                if anchor.codepoint == cp {
                    if let (Some(dx_slot), Some(dy_slot)) =
                        (self.drift_x.get_mut(idx), self.drift_y.get_mut(idx))
                    {
                        *dx_slot = dx.clamp(-self.max_drift, self.max_drift);
                        *dy_slot = dy.clamp(-self.max_drift, self.max_drift);
                    }
                    break;
                }
            }
        }
    }

    /// Reset all learned per-key touch-centroid drift offsets back to zero.
    pub fn reset_drift(&mut self) {
        self.drift_x.fill(0.0);
        self.drift_y.fill(0.0);
    }
}

/// Quantize a normalized swipe path into a compact 32-byte (16 `(x, y)` pairs) template.
pub fn quantize_swipe_template(points: &[(f32, f32)]) -> Option<[u8; 32]> {
    let sampled = resample_path(points, 16);
    if sampled.len() != 16 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, &(x, y)) in sampled.iter().enumerate() {
        let qx = (x.clamp(0.0, 1.0) * 255.0).round() as u8;
        let qy = (y.clamp(0.0, 1.0) * 255.0).round() as u8;
        if let Some(sx) = out.get_mut(i * 2) {
            *sx = qx;
        }
        if let Some(sy) = out.get_mut(i * 2 + 1) {
            *sy = qy;
        }
    }
    Some(out)
}

/// Compute endpoint-guarded distance between a 16-point resampled user swipe and a quantized template.
///
/// Rejects templates whose start or end point differs by more than `0.16` normalized distance
/// so a learned template for one word (like `is`) can never hijack a different gesture (like `dude`).
pub fn score_quantized_template(user_16: &[(f32, f32)], template: &[u8]) -> Option<f32> {
    if user_16.len() != 16 || template.len() != 32 {
        return None;
    }
    let &(u_sx, u_sy) = user_16.first()?;
    let &(u_ex, u_ey) = user_16.last()?;
    let t_sx = f32::from(template.first().copied()?) / 255.0;
    let t_sy = f32::from(template.get(1).copied()?) / 255.0;
    let t_ex = f32::from(template.get(30).copied()?) / 255.0;
    let t_ey = f32::from(template.get(31).copied()?) / 255.0;

    let start_dist = ((u_sx - t_sx).powi(2) + (u_sy - t_sy).powi(2)).sqrt();
    let end_dist = ((u_ex - t_ex).powi(2) + (u_ey - t_ey).powi(2)).sqrt();
    if start_dist > 0.16 || end_dist > 0.16 {
        return None;
    }

    let mut sum = 0.0_f32;
    for (i, &(ux, uy)) in user_16.iter().enumerate() {
        let tx = f32::from(template.get(i * 2).copied()?) / 255.0;
        let ty = f32::from(template.get(i * 2 + 1).copied()?) / 255.0;
        sum += ((ux - tx).powi(2) + (uy - ty).powi(2)).sqrt();
    }
    Some((sum / 16.0) + 0.65 * (start_dist + end_dist))
}

/// Resample a 2D polyline into `samples` evenly spaced points along arc length.
pub fn resample_path(points: &[(f32, f32)], samples: usize) -> Vec<(f32, f32)> {
    if points.is_empty() || samples == 0 {
        return Vec::new();
    }
    if points.len() == 1 || samples == 1 {
        return points.first().copied().into_iter().collect();
    }

    let mut cumulative = Vec::with_capacity(points.len());
    cumulative.push(0.0_f32);
    let mut total_len = 0.0_f32;
    for pair in points.windows(2) {
        if let (Some(&(x0, y0)), Some(&(x1, y1))) = (pair.first(), pair.get(1)) {
            let seg = ((x1 - x0).powi(2) + (y1 - y0).powi(2)).sqrt();
            total_len += seg;
            cumulative.push(total_len);
        }
    }

    if total_len <= 1e-6 {
        let p = points.first().copied().unwrap_or((0.5, 0.5));
        return vec![p; samples];
    }

    let mut out = Vec::with_capacity(samples);
    let denom = (samples.saturating_sub(1)) as f32;
    let mut seg_idx = 0usize;
    for i in 0..samples {
        let target = total_len * (i as f32 / denom);
        while seg_idx + 1 < cumulative.len() {
            let next_dist = cumulative.get(seg_idx + 1).copied().unwrap_or(total_len);
            if next_dist >= target {
                break;
            }
            seg_idx += 1;
        }
        let d0 = cumulative.get(seg_idx).copied().unwrap_or(0.0);
        let d1 = cumulative.get(seg_idx + 1).copied().unwrap_or(d0);
        let p0 = points.get(seg_idx).copied().unwrap_or((0.5, 0.5));
        let p1 = points.get(seg_idx + 1).copied().unwrap_or(p0);
        let span = d1 - d0;
        let t = if span > 1e-6 {
            ((target - d0) / span).clamp(0.0, 1.0)
        } else {
            0.0
        };
        out.push((p0.0 + (p1.0 - p0.0) * t, p0.1 + (p1.1 - p0.1) * t));
    }
    out
}

/// Build the ideal swipe template polyline for a candidate word on the active layout.
///
/// Consecutive duplicate letters (such as `ll` in `hello` or `oo` in `book`) collapse
/// to a single anchor point so normal finger glides match repeated-letter words naturally.
pub fn word_ideal_path(model: &AdaptiveHitboxModel, word: &str) -> Vec<(f32, f32)> {
    let mut raw = Vec::with_capacity(word.len());
    let mut prev_ch: Option<char> = None;
    for ch in word.chars() {
        let lc = ch.to_ascii_lowercase();
        if !lc.is_ascii_alphabetic() {
            continue;
        }
        if prev_ch == Some(lc) {
            continue;
        }
        if let Some(center) = model.key_center(lc) {
            raw.push(center);
            prev_ch = Some(lc);
        }
    }
    raw
}

/// Score a resampled user swipe path against a candidate word's ideal path (lower is better).
///
/// Combines endpoint anchor distance (weighted heavily) with mean polyline Euclidean distance.
pub fn score_swipe_word(
    model: &AdaptiveHitboxModel,
    user_resampled: &[(f32, f32)],
    word: &str,
) -> Option<f32> {
    if user_resampled.len() < 2 {
        return None;
    }
    let ideal_raw = word_ideal_path(model, word);
    if ideal_raw.is_empty() {
        return None;
    }
    let (u_start, u_end) = (user_resampled.first()?, user_resampled.last()?);
    let (i_start, i_end) = (ideal_raw.first()?, ideal_raw.last()?);

    let start_dist = ((u_start.0 - i_start.0).powi(2) + (u_start.1 - i_start.1).powi(2)).sqrt();
    let end_dist = ((u_end.0 - i_end.0).powi(2) + (u_end.1 - i_end.1).powi(2)).sqrt();

    // Fast spatial rejection if start or end key is too far from the user's endpoints.
    if start_dist > 0.24 || end_dist > 0.24 {
        return None;
    }

    let ideal_resampled = resample_path(&ideal_raw, user_resampled.len());
    let mut sum_dist = 0.0_f32;
    let mut count = 0usize;
    for (u, v) in user_resampled.iter().zip(ideal_resampled.iter()) {
        sum_dist += ((u.0 - v.0).powi(2) + (u.1 - v.1).powi(2)).sqrt();
        count += 1;
    }
    if count == 0 {
        return None;
    }
    let mean_dist = sum_dist / (count as f32);
    // Gentle dwell bonus for consecutive duplicate letters (e.g. "too" vs "to", "off" vs "of")
    // when the user's swipe path lingers near the repeated key anchor.
    let mut dwell_bonus = 0.0_f32;
    let mut prev_c: Option<char> = None;
    for ch in word.chars() {
        let lc = ch.to_ascii_lowercase();
        if prev_c == Some(lc)
            && let Some((kx, ky)) = model.key_center(lc)
        {
            let near_count = user_resampled
                .iter()
                .filter(|(ux, uy)| ((ux - kx).powi(2) + (uy - ky).powi(2)).sqrt() <= 0.045)
                .count();
            if near_count >= 4 {
                dwell_bonus = 0.055;
                break;
            }
        }
        prev_c = Some(lc);
    }
    Some(mean_dist + 0.65 * (start_dist + end_dist) - dwell_bonus)
}

/// Suppress autocorrect for URLs, emails, paths, code identifiers, and numeric tokens.
pub fn should_suppress_autocorrect(token: &str) -> bool {
    if token.is_empty() {
        return true;
    }
    let has_digit = token.chars().any(|c| c.is_ascii_digit());
    let has_code_punct = token.contains('.')
        || token.contains('-')
        || token.contains('_')
        || token.contains('/')
        || token.contains('\\')
        || token.contains('@')
        || token.contains(':');
    let has_internal_caps = token.chars().skip(1).any(|c| c.is_ascii_uppercase())
        && token.chars().any(|c| c.is_ascii_lowercase());
    has_digit || has_code_punct || has_internal_caps
}

/// Tracks the most recent autocorrect so a single Backspace restores the raw user word.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AutocorrectRevert {
    pub raw_word: String,
    pub replaced_word: String,
}

/// Extension-local bounded undo entry for keyboard-owned edits.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LocalEditKind {
    Autocorrect { raw: String, replaced: String },
    SwipeWordDelete { deleted: String },
}

/// Bounded ring buffer for keyboard-owned undo/restore actions.
#[derive(Debug, Clone)]
pub struct LocalUndoRing {
    entries: Vec<LocalEditKind>,
    capacity: usize,
}

impl LocalUndoRing {
    pub fn new(capacity: usize) -> Self {
        Self {
            entries: Vec::with_capacity(capacity),
            capacity: capacity.max(1),
        }
    }

    pub fn push(&mut self, entry: LocalEditKind) {
        if self.entries.len() >= self.capacity {
            let _ = self.entries.remove(0);
        }
        self.entries.push(entry);
    }

    pub fn pop(&mut self) -> Option<LocalEditKind> {
        self.entries.pop()
    }

    pub fn clear(&mut self) {
        self.entries.clear();
        self.entries.shrink_to_fit();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_q_top_left() {
        let model = AdaptiveHitboxModel::qwerty_default();
        let hit = model.resolve_tap(0.05, 0.20).expect("hit");
        assert_eq!(hit.codepoint, 'q' as u32);
    }

    #[test]
    fn adapts_hitbox_center_within_clamp() {
        let mut model = AdaptiveHitboxModel::qwerty_default();
        for _ in 0..20 {
            model.record_confirmed_tap('a' as u32, 0.14, 0.50);
        }
        let hit = model.resolve_tap(0.14, 0.50).expect("hit");
        assert_eq!(hit.codepoint, 'a' as u32);
    }

    #[test]
    fn disambiguates_tap_vs_glide() {
        assert!(!AdaptiveHitboxModel::is_glide_gesture(14.9));
        assert!(AdaptiveHitboxModel::is_glide_gesture(15.0));
    }

    #[test]
    fn swipe_scores_hello_with_double_letter_better_than_world() {
        let model = AdaptiveHitboxModel::qwerty_default();
        let raw_hello = word_ideal_path(&model, "hello");
        let sampled = resample_path(&raw_hello, 32);
        let s_hello = score_swipe_word(&model, &sampled, "hello").expect("hello score");
        assert!(s_hello < 0.05, "expected near-zero score, got {s_hello}");
        assert!(score_swipe_word(&model, &sampled, "world").is_none());
    }

    #[test]
    fn suppresses_urls_code_and_camel_case() {
        assert!(should_suppress_autocorrect("foo_bar"));
        assert!(should_suppress_autocorrect("localhost:8080"));
        assert!(should_suppress_autocorrect("josh@example.com"));
        assert!(should_suppress_autocorrect("KeyForge"));
        assert!(!should_suppress_autocorrect("hello"));
        assert!(!should_suppress_autocorrect("don't"));
    }

    #[test]
    fn local_undo_ring_respects_capacity() {
        let mut ring = LocalUndoRing::new(2);
        ring.push(LocalEditKind::SwipeWordDelete {
            deleted: "one".into(),
        });
        ring.push(LocalEditKind::SwipeWordDelete {
            deleted: "two".into(),
        });
        ring.push(LocalEditKind::SwipeWordDelete {
            deleted: "three".into(),
        });
        assert_eq!(
            ring.pop(),
            Some(LocalEditKind::SwipeWordDelete {
                deleted: "three".into()
            })
        );
        assert_eq!(
            ring.pop(),
            Some(LocalEditKind::SwipeWordDelete {
                deleted: "two".into()
            })
        );
        assert_eq!(ring.pop(), None);
    }
}
