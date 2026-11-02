//! Springs for the notch. The open/close motion is one spring on a 0–1 "reveal" value that
//! every size and fade is derived from, so the shape and its content always move together.

/// Stiffness and damping ratio (1.0 = critically damped, below 1 overshoots a little).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Feel {
    pub stiffness: f32,
    pub damping_ratio: f32,
}

impl Feel {
    /// Opening: quick, with one soft overshoot that settles without wobbling.
    pub const OPEN: Feel = Feel {
        stiffness: 290.0,
        damping_ratio: 0.8,
    };
    /// Closing: a little faster and critically damped, so it never dips below closed.
    pub const CLOSE: Feel = Feel {
        stiffness: 420.0,
        damping_ratio: 1.0,
    };
    /// Height changes while open (another page, new data): firm, no bounce.
    pub const RESIZE: Feel = Feel {
        stiffness: 380.0,
        damping_ratio: 0.95,
    };
}

#[derive(Clone, Copy, Debug)]
pub struct Spring {
    pub value: f32,
    velocity: f32,
    pub target: f32,
    feel: Feel,
    /// Distance that counts as arrived; velocity threshold scales with it.
    eps: f32,
}

impl Spring {
    /// A spring for a 0–1 progress value.
    pub fn unit(v: f32) -> Self {
        Spring::new(v, 0.001)
    }

    /// A spring for a length in DIPs.
    pub fn dips(v: f32) -> Self {
        Spring::new(v, 0.3)
    }

    fn new(v: f32, eps: f32) -> Self {
        Spring {
            value: v,
            velocity: 0.0,
            target: v,
            feel: Feel::OPEN,
            eps,
        }
    }

    pub fn set(&mut self, target: f32, feel: Feel) {
        self.target = target;
        self.feel = feel;
    }

    pub fn jump(&mut self, v: f32) {
        self.value = v;
        self.target = v;
        self.velocity = 0.0;
    }

    /// Advance by `dt` seconds in small fixed steps, so a slow frame stays stable.
    pub fn step(&mut self, dt: f32) {
        let k = self.feel.stiffness;
        let c = 2.0 * k.sqrt() * self.feel.damping_ratio;
        let mut left = dt.min(0.1);
        while left > 0.0 {
            let h = left.min(1.0 / 240.0);
            let accel = -k * (self.value - self.target) - c * self.velocity;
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
        (self.value - self.target).abs() < self.eps && self.velocity.abs() < self.eps * 15.0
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

    fn run(s: &mut Spring, frames: usize) -> (f32, f32) {
        let (mut lo, mut hi) = (f32::MAX, f32::MIN);
        for _ in 0..frames {
            s.step(1.0 / 60.0);
            lo = lo.min(s.value);
            hi = hi.max(s.value);
        }
        (lo, hi)
    }

    #[test]
    fn opening_overshoots_softly_and_settles() {
        let mut s = Spring::unit(0.0);
        s.set(1.0, Feel::OPEN);
        let (_, peak) = run(&mut s, 90);
        assert!(s.settled());
        assert_eq!(s.value, 1.0);
        assert!(peak > 1.0 && peak < 1.05, "peak {peak}");
    }

    #[test]
    fn closing_never_goes_below_closed() {
        let mut s = Spring::unit(1.0);
        s.set(0.0, Feel::CLOSE);
        let (lo, _) = run(&mut s, 60);
        assert!(s.settled());
        assert!(lo >= 0.0, "dipped to {lo}");
    }

    #[test]
    fn a_long_frame_does_not_explode() {
        let mut s = Spring::dips(32.0);
        s.set(600.0, Feel::RESIZE);
        s.step(0.5);
        assert!(s.value.is_finite() && s.value < 700.0);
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
