//! Springs for the notch. The open/close motion is one spring on a 0–1 "reveal" value that
//! every size and fade is derived from, so the shape and its content always move together.

/// Stiffness and damping ratio (1.0 = critically damped, below 1 overshoots a little).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Feel {
    pub stiffness: f32,
    pub damping_ratio: f32,
}

impl Feel {
    /// A SwiftUI-style spring: `response` is the period in seconds of the undamped
    /// oscillation, `damping` the damping fraction. The macOS notch's springs are given this
    /// way (`apps/macos/UsageTray/Notch/NotchMotion.swift`); the constants below are theirs,
    /// worked out with this and checked by the tests.
    #[cfg(test)]
    pub fn response(response: f32, damping: f32) -> Feel {
        let w = std::f32::consts::TAU / response;
        Feel {
            stiffness: w * w,
            damping_ratio: damping,
        }
    }

    /// Opening: the notch dropping into its panel (macOS `notch`, 0.46 s / 0.86).
    pub const OPEN: Feel = Feel {
        stiffness: 186.6,
        damping_ratio: 0.86,
    };
    /// Closing: macOS's `notchClose` response (0.4 s), critically damped so it never
    /// dips past closed.
    pub const CLOSE: Feel = Feel {
        stiffness: 246.7,
        damping_ratio: 1.0,
    };
    /// One page giving way to another, and the shape following it (macOS `notchTab`,
    /// 0.38 s / 0.9): quick, with no overshoot to speak of.
    pub const TAB: Feel = Feel {
        stiffness: 273.4,
        damping_ratio: 0.9,
    };
    /// Height changes while open (new data): the same as a page change.
    pub const RESIZE: Feel = Feel::TAB;
    /// The closed notch widening for what is playing (macOS `notchActivityGrow`).
    pub const GROW: Feel = Feel {
        stiffness: 157.9,
        damping_ratio: 0.86,
    };
    /// And narrowing back (macOS `notchActivityShrink`).
    pub const SHRINK: Feel = Feel {
        stiffness: 194.9,
        damping_ratio: 0.86,
    };
    /// Numbers and rings moving to a new value.
    pub const VALUE: Feel = Feel {
        stiffness: 120.0,
        damping_ratio: 1.0,
    };
    /// Hover swell: macOS `notchHover` (0.25 s / 0.78).
    pub const HOVER: Feel = Feel {
        stiffness: 631.7,
        damping_ratio: 0.78,
    };
    /// Hover settle back to closed: macOS `notchUnhover` (0.4 s / 0.85).
    pub const UNHOVER: Feel = Feel {
        stiffness: 246.7,
        damping_ratio: 0.85,
    };
    /// Press squash: macOS `notchPress` (0.3 s / 0.71).
    pub const PRESS: Feel = Feel {
        stiffness: 438.6,
        damping_ratio: 0.71,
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
        assert!(peak > 1.0 && peak < 1.02, "peak {peak}");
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
    fn mac_springs_match_their_response() {
        let f = Feel::response(0.46, 0.86);
        assert!((f.stiffness - Feel::OPEN.stiffness).abs() < 0.5);
        assert!((Feel::response(0.38, 0.9).stiffness - Feel::TAB.stiffness).abs() < 0.5);
        assert!((Feel::response(0.5, 0.86).stiffness - Feel::GROW.stiffness).abs() < 0.5);
        assert!((Feel::response(0.45, 0.86).stiffness - Feel::SHRINK.stiffness).abs() < 0.5);
        assert!((Feel::response(0.4, 1.0).stiffness - Feel::CLOSE.stiffness).abs() < 0.5);
        assert!((Feel::response(0.25, 0.78).stiffness - Feel::HOVER.stiffness).abs() < 0.5);
        assert!((Feel::response(0.4, 0.85).stiffness - Feel::UNHOVER.stiffness).abs() < 0.5);
        assert!((Feel::response(0.3, 0.71).stiffness - Feel::PRESS.stiffness).abs() < 0.5);
    }

    #[test]
    fn a_long_frame_does_not_explode() {
        let mut s = Spring::dips(32.0);
        s.set(600.0, Feel::RESIZE);
        s.step(0.5);
        assert!(s.value.is_finite() && s.value < 700.0);
    }
}
