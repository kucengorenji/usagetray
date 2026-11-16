//! The visualizer's levels: what the speakers play right now, captured with WASAPI
//! loopback (no permission prompt, nothing recorded), split into four bands with a small
//! FFT. The capture runs only while something plays and the bars are on screen; otherwise
//! the thread holds no audio client at all.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use windows::core::Result;
use windows::Win32::Media::Audio::*;
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_MULTITHREADED,
};

pub const BARS: usize = 4;
const N: usize = 1024;
/// Band edges in Hz: bass, low mids, high mids, treble.
const EDGES: [f32; BARS + 1] = [40.0, 160.0, 640.0, 2500.0, 10000.0];

#[derive(Default)]
struct Shared {
    levels: [f32; BARS],
    /// When the capture last delivered sound; the bars fall back to their own motion
    /// when it never does (no device, or capture refused).
    heard: Option<Instant>,
}

#[derive(Clone)]
pub struct Audio {
    want: Arc<AtomicBool>,
    shared: Arc<Mutex<Shared>>,
}

impl Audio {
    pub fn start() -> Self {
        let a = Audio {
            want: Arc::new(AtomicBool::new(false)),
            shared: Arc::new(Mutex::new(Shared::default())),
        };
        let (want, shared) = (a.want.clone(), a.shared.clone());
        let _ = std::thread::Builder::new()
            .name("audio".into())
            .spawn(move || {
                unsafe {
                    let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                }
                loop {
                    if !want.load(Ordering::Relaxed) {
                        std::thread::sleep(Duration::from_millis(150));
                        continue;
                    }
                    // Returns when no longer wanted, or when the device goes away; then
                    // the default device is opened again.
                    if capture(&want, &shared).is_err() {
                        std::thread::sleep(Duration::from_millis(1000));
                    }
                }
            });
        a
    }

    /// Capture while `on`; levels fall to zero when it stops.
    pub fn set_active(&self, on: bool) {
        if self.want.swap(on, Ordering::Relaxed) != on && !on {
            let mut s = self.shared.lock().unwrap_or_else(|e| e.into_inner());
            s.levels = [0.0; BARS];
        }
    }

    /// The four bands, 0–1, or `None` when the capture has delivered nothing lately.
    pub fn levels(&self) -> Option<[f32; BARS]> {
        let s = self.shared.lock().unwrap_or_else(|e| e.into_inner());
        s.heard
            .filter(|t| t.elapsed() < Duration::from_millis(1500))
            .map(|_| s.levels)
    }
}

fn capture(want: &AtomicBool, shared: &Mutex<Shared>) -> Result<()> {
    unsafe {
        let en: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let dev = en.GetDefaultAudioEndpoint(eRender, eConsole)?;
        let client: IAudioClient = dev.Activate(CLSCTX_ALL, None)?;
        let fmt = client.GetMixFormat()?;
        let (channels, rate, bits, float) = {
            let f = &*fmt;
            let tag = f.wFormatTag as u32;
            let float = tag == 3 // WAVE_FORMAT_IEEE_FLOAT
                || (tag == 0xFFFE && f.wBitsPerSample == 32); // extensible: the mix format is float
            (
                f.nChannels as usize,
                f.nSamplesPerSec as f32,
                f.wBitsPerSample,
                float,
            )
        };
        let init = client.Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK,
            1_000_000,
            0,
            fmt,
            None,
        );
        CoTaskMemFree(Some(fmt as *const _));
        init?;
        let cap: IAudioCaptureClient = client.GetService()?;
        client.Start()?;
        let mut ring = vec![0f32; N];
        let mut head = 0usize;
        let mut fresh = 0usize;
        let mut analyzer = Analyzer::new(rate);
        let mut last = Instant::now();
        let result = (|| -> Result<()> {
            while want.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(12));
                loop {
                    let n = cap.GetNextPacketSize()?;
                    if n == 0 {
                        break;
                    }
                    let mut data = std::ptr::null_mut();
                    let mut frames = 0u32;
                    let mut flags = 0u32;
                    cap.GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
                    let silent = flags & (AUDCLNT_BUFFERFLAGS_SILENT.0 as u32) != 0;
                    for i in 0..frames as usize {
                        let mut sum = 0.0f32;
                        if !silent && !data.is_null() && channels > 0 {
                            for ch in 0..channels {
                                let k = i * channels + ch;
                                sum += match (float, bits) {
                                    (true, 32) => *(data as *const f32).add(k),
                                    (false, 16) => *(data as *const i16).add(k) as f32 / 32768.0,
                                    (false, 32) => {
                                        *(data as *const i32).add(k) as f32 / 2_147_483_648.0
                                    }
                                    _ => 0.0,
                                };
                            }
                            sum /= channels as f32;
                        }
                        ring[head] = sum;
                        head = (head + 1) % N;
                    }
                    fresh += frames as usize;
                    cap.ReleaseBuffer(frames)?;
                }
                // About 40 updates a second; the UI samples them at its own pace.
                if fresh > 0 && last.elapsed() >= Duration::from_millis(25) {
                    let dt = last.elapsed().as_secs_f32();
                    last = Instant::now();
                    fresh = 0;
                    let mut buf = [0f32; N];
                    for (i, b) in buf.iter_mut().enumerate() {
                        *b = ring[(head + i) % N];
                    }
                    let levels = analyzer.levels(&buf, dt);
                    let mut s = shared.lock().unwrap_or_else(|e| e.into_inner());
                    s.levels = levels;
                    s.heard = Some(Instant::now());
                }
            }
            Ok(())
        })();
        let _ = client.Stop();
        result
    }
}

/// Band levels with automatic gain: each band is shown against its own recent peak, so
/// quiet and loud tracks both fill the bars.
struct Analyzer {
    rate: f32,
    window: Vec<f32>,
    peak: [f32; BARS],
    out: [f32; BARS],
}

impl Analyzer {
    fn new(rate: f32) -> Self {
        let window = (0..N)
            .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / (N - 1) as f32).cos())
            .collect();
        Analyzer {
            rate: rate.max(8000.0),
            window,
            peak: [1e-4; BARS],
            out: [0.0; BARS],
        }
    }

    fn levels(&mut self, samples: &[f32; N], dt: f32) -> [f32; BARS] {
        let mut re: Vec<f32> = samples
            .iter()
            .zip(&self.window)
            .map(|(s, w)| s * w)
            .collect();
        let mut im = vec![0f32; N];
        fft(&mut re, &mut im);
        let hz = self.rate / N as f32;
        let mut mags = [0f32; BARS];
        for (b, m) in mags.iter_mut().enumerate() {
            let lo = ((EDGES[b] / hz) as usize).max(1);
            let hi = ((EDGES[b + 1] / hz) as usize).clamp(lo + 1, N / 2);
            let e = (lo..hi).map(|k| re[k] * re[k] + im[k] * im[k]).sum::<f32>() / (hi - lo) as f32;
            *m = e.sqrt();
            // The gain follows a louder peak at once and a quieter one over a few seconds.
            self.peak[b] = m.max(self.peak[b] * (1.0 - 0.35 * dt)).max(1e-4);
        }
        // A band is measured against its own peak, but never against less than a share of
        // the loudest one, so a band with next to nothing in it stays low.
        let loudest = self.peak.iter().cloned().fold(0.0, f32::max);
        for ((m, peak), out) in mags.iter().zip(self.peak).zip(self.out.iter_mut()) {
            let target = if *m < 1e-5 {
                0.0
            } else {
                (m / peak.max(0.3 * loudest)).clamp(0.0, 1.0).powf(0.8)
            };
            // Rise quickly, fall a little slower, like a meter.
            let k = if target > *out { 0.65 } else { 0.25 };
            *out += (target - *out) * k;
        }
        self.out
    }
}

/// In-place iterative radix-2 FFT; `re.len()` must be a power of two.
fn fft(re: &mut [f32], im: &mut [f32]) {
    let n = re.len();
    let mut j = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        let ang = -std::f32::consts::TAU / len as f32;
        let (wr, wi) = (ang.cos(), ang.sin());
        for start in (0..n).step_by(len) {
            let (mut cr, mut ci) = (1.0f32, 0.0f32);
            for k in 0..len / 2 {
                let (a, b) = (start + k, start + k + len / 2);
                let tr = re[b] * cr - im[b] * ci;
                let ti = re[b] * ci + im[b] * cr;
                re[b] = re[a] - tr;
                im[b] = im[a] - ti;
                re[a] += tr;
                im[a] += ti;
                let nr = cr * wr - ci * wi;
                ci = cr * wi + ci * wr;
                cr = nr;
            }
        }
        len <<= 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fft_finds_a_tone() {
        let mut re: Vec<f32> = (0..64)
            .map(|i| (std::f32::consts::TAU * 5.0 * i as f32 / 64.0).sin())
            .collect();
        let mut im = vec![0.0; 64];
        fft(&mut re, &mut im);
        let mags: Vec<f32> = (0..32)
            .map(|k| (re[k] * re[k] + im[k] * im[k]).sqrt())
            .collect();
        let top = (0..32)
            .max_by(|a, b| mags[*a].total_cmp(&mags[*b]))
            .unwrap();
        assert_eq!(top, 5);
    }

    #[test]
    fn a_bass_tone_lights_the_first_bar() {
        let mut a = Analyzer::new(48000.0);
        let mut s = [0f32; N];
        for (i, v) in s.iter_mut().enumerate() {
            *v = 0.5 * (std::f32::consts::TAU * 80.0 * i as f32 / 48000.0).sin();
        }
        let mut l = [0.0; BARS];
        for _ in 0..10 {
            l = a.levels(&s, 0.025);
        }
        assert!(l[0] > 0.9, "{l:?}");
        assert!(l[3] < l[0], "{l:?}");
    }

    #[test]
    fn silence_is_flat() {
        let mut a = Analyzer::new(48000.0);
        let l = a.levels(&[0.0; N], 0.025);
        assert_eq!(l, [0.0; BARS]);
    }
}
