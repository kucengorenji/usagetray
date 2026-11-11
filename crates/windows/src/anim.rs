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
    /// Pointer arriving on a control: settles in about 125 ms, so it reads as instant.
    pub const HOVER_IN: Feel = Feel {
        stiffness: 1400.0,
        damping_ratio: 1.0,
    };
    /// Pointer leaving: about 190 ms, so sweeping across controls leaves a soft trail.
    pub const HOVER_OUT: Feel = Feel {
        stiffness: 600.0,
        damping_ratio: 1.0,
    };
    /// Press feedback: about 105 ms down.
    pub const PRESS: Feel = Feel {
        stiffness: 2000.0,
        damping_ratio: 1.0,
    };
    /// Things that move on screen (page indicator, switch knob, scrolling): about 240 ms.
    pub const GLIDE: Feel = Feel {
        stiffness: 520.0,
        damping_ratio: 1.0,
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

/// Animated values for the immediate-mode painter. Painting asks for a value with its target;
/// the first request starts it at the target, later ones retarget the spring, and
/// `step` advances every value and forgets those no painted frame asked for.
#[derive(Default)]
pub struct Motion {
    /// Reduced motion: every value lands on its target at once.
    pub instant: bool,
    values: std::cell::RefCell<std::collections::HashMap<MotionKey, (Spring, bool)>>,
}

pub type MotionKey = (&'static str, u64);

impl Motion {
    pub fn to(&self, key: MotionKey, target: f32, feel: Feel) -> f32 {
        let mut map = self.values.borrow_mut();
        let (s, seen) = map
            .entry(key)
            .or_insert_with(|| (Spring::new(target, 0.002), true));
        s.set(target, feel);
        if self.instant {
            s.jump(target);
        }
        *seen = true;
        s.value
    }

    pub fn step(&mut self, dt: f32) {
        self.values.get_mut().retain(|_, (s, seen)| {
            s.step(dt);
            std::mem::replace(seen, false)
        });
    }

    pub fn settled(&self) -> bool {
        self.values.borrow().values().all(|(s, _)| s.settled())
    }
}

/// The strong UI ease-out, `cubic-bezier(0.23, 1, 0.32, 1)`: fast start, long soft landing.
pub fn ease_out(t: f32) -> f32 {
    cubic_bezier(0.23, 1.0, 0.32, 1.0, t)
}

fn cubic_bezier(x1: f32, y1: f32, x2: f32, y2: f32, x: f32) -> f32 {
    if x <= 0.0 || x >= 1.0 {
        return x.clamp(0.0, 1.0);
    }
    let at = |a: f32, b: f32, t: f32| {
        let u = 1.0 - t;
        3.0 * u * u * t * a + 3.0 * u * t * t * b + t * t * t
    };
    // Solve x(t) = x by bisection: monotonic in t, and exact enough in 20 steps.
    let (mut lo, mut hi) = (0.0f32, 1.0f32);
    for _ in 0..20 {
        let mid = (lo + hi) / 2.0;
        if at(x1, x2, mid) < x {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    at(y1, y2, (lo + hi) / 2.0)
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
    fn ease_out_is_fast_early_and_lands_exactly() {
        assert_eq!(ease_out(0.0), 0.0);
        assert!((ease_out(1.0) - 1.0).abs() < 1e-4);
        assert!(ease_out(0.25) > 0.75, "{}", ease_out(0.25));
        let mut prev = 0.0;
        for i in 1..=100 {
            let v = ease_out(i as f32 / 100.0);
            assert!(v >= prev);
            prev = v;
        }
    }

    #[test]
    fn motion_starts_at_target_then_animates_and_forgets_unpainted() {
        let mut m = Motion::default();
        assert_eq!(m.to(("hot", 1), 0.0, Feel::HOVER_IN), 0.0);
        assert_eq!(m.to(("hot", 1), 1.0, Feel::HOVER_IN), 0.0);
        m.step(1.0 / 60.0);
        let v = m.to(("hot", 1), 1.0, Feel::HOVER_IN);
        assert!(v > 0.0 && v < 1.0, "{v}");
        assert!(!m.settled());
        for _ in 0..30 {
            m.step(1.0 / 60.0);
            m.to(("hot", 1), 1.0, Feel::HOVER_IN);
        }
        assert!(m.settled());
        // Not painted for a frame: dropped, and back at its target when seen again.
        m.step(1.0 / 60.0);
        m.step(1.0 / 60.0);
        assert_eq!(m.to(("hot", 1), 0.0, Feel::HOVER_OUT), 0.0);
    }

    #[test]
    fn hover_in_settles_within_about_150ms() {
        let mut s = Spring::unit(0.0);
        s.set(1.0, Feel::HOVER_IN);
        run(&mut s, 9);
        assert!(s.value > 0.95, "{}", s.value);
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
