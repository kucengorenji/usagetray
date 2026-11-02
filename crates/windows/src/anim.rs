//! Springs for the notch's size. Slightly underdamped, so opening has a small, physical
//! settle instead of a linear slide.

#[derive(Clone, Copy, Debug)]
pub struct Spring {
    pub value: f32,
    velocity: f32,
    pub target: f32,
}

const STIFFNESS: f32 = 520.0;
/// 0.78 of critical damping: one soft overshoot, no wobble.
const DAMPING: f32 = 2.0 * 22.8 * 0.78;

impl Spring {
    pub fn new(v: f32) -> Self {
        Spring {
            value: v,
            velocity: 0.0,
            target: v,
        }
    }

    pub fn set(&mut self, target: f32) {
        self.target = target;
    }

    pub fn jump(&mut self, v: f32) {
        *self = Spring::new(v);
    }

    /// Advance by `dt` seconds in small fixed steps, so a slow frame stays stable.
    pub fn step(&mut self, dt: f32) {
        let mut left = dt.min(0.1);
        while left > 0.0 {
            let h = left.min(1.0 / 240.0);
            let accel = -STIFFNESS * (self.value - self.target) - DAMPING * self.velocity;
            self.velocity += accel * h;
            self.value += self.velocity * h;
            left -= h;
        }
        if self.settled() {
            self.value = self.target;
            self.velocity = 0.0;
        }
    }

    pub fn settled(&self) -> bool {
        (self.value - self.target).abs() < 0.4 && self.velocity.abs() < 6.0
    }
}

/// Moves toward a target at a fixed rate per second; for fades.
#[derive(Clone, Copy, Debug)]
pub struct Fade {
    pub value: f32,
    pub target: f32,
    per_sec: f32,
}

impl Fade {
    pub fn new(v: f32, per_sec: f32) -> Self {
        Fade {
            value: v,
            target: v,
            per_sec,
        }
    }

    pub fn step(&mut self, dt: f32) {
        let d = self.target - self.value;
        let max = self.per_sec * dt;
        self.value += d.clamp(-max, max);
    }

    pub fn settled(&self) -> bool {
        self.value == self.target
    }
}

pub fn smoothstep(edge0: f32, edge1: f32, x: f32) -> f32 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spring_settles_on_target_with_a_small_overshoot() {
        let mut s = Spring::new(32.0);
        s.set(400.0);
        let mut peak = 0.0f32;
        for _ in 0..120 {
            s.step(1.0 / 60.0);
            peak = peak.max(s.value);
        }
        assert!(s.settled());
        assert_eq!(s.value, 400.0);
        assert!(peak > 400.0 && peak < 420.0, "peak {peak}");
    }

    #[test]
    fn fade_is_linear_and_clamped() {
        let mut f = Fade::new(0.0, 4.0);
        f.target = 1.0;
        f.step(0.125);
        assert!((f.value - 0.5).abs() < 1e-6);
        f.step(1.0);
        assert!(f.settled());
    }
}
