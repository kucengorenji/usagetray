//! What is playing, from Windows' own media controls (GSMTC,
//! `Windows.Media.Control`): the same session the volume flyout shows, so Spotify,
//! browsers (YouTube, YouTube Music), Media Player and anything else that reports to it.
//!
//! A worker thread owns every WinRT object. It reads the session once a second and right
//! after a command, decodes the cover and the app's icon to plain pixels, and posts
//! `WM_MEDIA` to the notch when anything it shows has changed. The UI thread never waits
//! on WinRT.

use std::mem::ManuallyDrop;
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use windows::core::{Interface, Result, BOOL, BSTR, HSTRING};
use windows::Media::Control::{
    GlobalSystemMediaTransportControlsSession as Session,
    GlobalSystemMediaTransportControlsSessionManager as Manager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus as Status,
};
use windows::Media::MediaPlaybackAutoRepeatMode;
use windows::Storage::Streams::{DataReader, IRandomAccessStreamReference};
use windows::Win32::Foundation::{HWND, LPARAM, SIZE, WPARAM};
use windows::Win32::Graphics::Gdi::{DeleteObject, HPALETTE};
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED,
};
use windows::Win32::System::Variant::{
    VariantClear, VARIANT, VARIANT_0, VARIANT_0_0, VARIANT_0_0_0, VT_BSTR, VT_I4,
};
use windows::Win32::UI::Accessibility::{
    AutomationElementMode_Full, AutomationElementMode_None, CUIAutomation, IUIAutomation,
    IUIAutomationCacheRequest, IUIAutomationElement, IUIAutomationInvokePattern,
    IUIAutomationLegacyIAccessiblePattern, IUIAutomationTreeWalker, IUIAutomationValuePattern,
    TreeScope_Children, TreeScope_Descendants, UIA_AriaPropertiesPropertyId,
    UIA_AutomationIdPropertyId, UIA_ButtonControlTypeId, UIA_ClassNamePropertyId,
    UIA_ControlTypePropertyId, UIA_DocumentControlTypeId, UIA_HyperlinkControlTypeId,
    UIA_InvokePatternId, UIA_LegacyIAccessiblePatternId, UIA_NamePropertyId, UIA_ValuePatternId,
};
use windows::Win32::UI::Shell::{
    IShellItem, IShellItemImageFactory, SHCreateItemFromParsingName, SIGDN_NORMALDISPLAY,
    SIIGBF_BIGGERSIZEOK, SIIGBF_ICONONLY,
};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetClassNameW, IsWindowVisible, PostMessageW,
};

/// Square images are decoded at this many pixels a side.
const ART_PX: u32 = 128;
const ICON_PX: i32 = 48;

/// Premultiplied BGRA pixels, ready for a Direct2D bitmap.
#[derive(Clone, Debug)]
pub struct Pixels {
    pub size: (u32, u32),
    pub data: Arc<Vec<u8>>,
    /// Changes whenever the picture does, so the UI rebuilds its bitmap only then.
    pub key: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Repeat {
    Off,
    One,
    All,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QueueItem {
    pub index: usize,
    pub title: String,
    pub artist: String,
    pub duration: String,
    pub is_current: bool,
}

#[derive(Clone, Debug)]
pub struct NowPlaying {
    pub title: String,
    pub artist: String,
    /// The app's name as the Start menu shows it ("Spotify", "YouTube Music").
    pub app: String,
    pub app_id: String,
    pub playing: bool,
    /// Seconds into the track when `at` was taken, and the track's length (0 if unknown).
    pub duration: f64,
    pub position: f64,
    pub at: Instant,
    pub can_seek: bool,
    pub can_prev: bool,
    pub can_next: bool,
    pub shuffle: Option<bool>,
    pub repeat: Option<Repeat>,
    pub art: Option<Pixels>,
    pub icon: Option<Pixels>,
    /// The cover's most vivid colour, lifted so it reads on black (r, g, b in 0–1).
    pub accent: Option<[f32; 3]>,
    pub is_youtube_music: bool,
    pub queue: Vec<QueueItem>,
}

impl NowPlaying {
    /// Seconds into the track now.
    pub fn position_now(&self) -> f64 {
        let run = if self.playing {
            self.at.elapsed().as_secs_f64()
        } else {
            0.0
        };
        let p = self.position + run;
        if self.duration > 0.0 {
            p.clamp(0.0, self.duration)
        } else {
            p.max(0.0)
        }
    }

    /// What the UI compares to decide whether to redraw.
    fn same_as(&self, o: &NowPlaying) -> bool {
        self.title == o.title
            && self.artist == o.artist
            && self.app_id == o.app_id
            && self.playing == o.playing
            && self.can_seek == o.can_seek
            && self.can_prev == o.can_prev
            && self.can_next == o.can_next
            && self.shuffle == o.shuffle
            && self.repeat == o.repeat
            && self.duration == o.duration
            && self.is_youtube_music == o.is_youtube_music
            && self.queue == o.queue
            && self.art.as_ref().map(|a| a.key) == o.art.as_ref().map(|a| a.key)
            && self.icon.as_ref().map(|a| a.key) == o.icon.as_ref().map(|a| a.key)
            // A jump, not the clock running on.
            && (self.position_now() - o.position_now()).abs() < 2.0
    }
}

/// `1:05`, `1:02:03`.
pub fn clock(secs: f64) -> String {
    let t = secs.max(0.0) as u64;
    if t >= 3600 {
        format!("{}:{:02}:{:02}", t / 3600, t / 60 % 60, t % 60)
    } else {
        format!("{}:{:02}", t / 60, t % 60)
    }
}

pub enum Cmd {
    Toggle,
    Next,
    Prev,
    Seek(f64),
    Shuffle,
    Repeat,
    PlayQueue(usize),
    RefreshQueue,
}

pub struct Media {
    tx: Sender<Cmd>,
    now: Arc<Mutex<Option<NowPlaying>>>,
}

impl Media {
    /// Starts the worker; it posts `msg` to `hwnd` when what is playing changes.
    pub fn start(hwnd: HWND, msg: u32) -> Self {
        let (tx, rx) = channel();
        let now = Arc::new(Mutex::new(None::<NowPlaying>));
        let shared = now.clone();
        let raw = hwnd.0 as isize;
        let _ = std::thread::Builder::new()
            .name("media".into())
            .spawn(move || {
                unsafe {
                    let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                }
                let mut w = Worker::default();
                let post = || unsafe {
                    let _ = PostMessageW(Some(HWND(raw as *mut _)), msg, WPARAM(0), LPARAM(0));
                };
                let mut wait = Duration::ZERO;
                loop {
                    match rx.recv_timeout(wait) {
                        Ok(cmd) => {
                            w.command(cmd);
                            // Let the player act on it before reading it back.
                            std::thread::sleep(Duration::from_millis(120));
                        }
                        Err(RecvTimeoutError::Timeout) => {}
                        Err(RecvTimeoutError::Disconnected) => return,
                    }
                    let read = w.poll();
                    let mut slot = shared.lock().unwrap_or_else(|e| e.into_inner());
                    let changed = match (&*slot, &read) {
                        (Some(a), Some(b)) => !a.same_as(b),
                        (None, None) => false,
                        _ => true,
                    };
                    *slot = read;
                    drop(slot);
                    if changed {
                        post();
                    }
                    wait = Duration::from_millis(1000);
                }
            });
        Media { tx, now }
    }

    pub fn now(&self) -> Option<NowPlaying> {
        self.now.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub fn send(&self, cmd: Cmd) {
        let _ = self.tx.send(cmd);
    }
}

#[derive(Default)]
struct Worker {
    manager: Option<Manager>,
    wic: Option<IWICImagingFactory>,
    uia: Option<IUIAutomation>,
    /// The track the cover was read for, the cover, and how often it was missing.
    art_for: String,
    art: Option<Pixels>,
    art_tries: u32,
    accent: Option<[f32; 3]>,
    /// The app id the name and icon were read for.
    app_for: String,
    app: (String, Option<Pixels>),
    session: Option<Session>,
    next_key: u64,
    queue_for: String,
    queue_at: Option<Instant>,
    is_ytm: bool,
    queue: Vec<QueueItem>,
}

impl Worker {
    fn manager(&mut self) -> Option<Manager> {
        if self.manager.is_none() {
            self.manager = Manager::RequestAsync().and_then(|op| op.join()).ok();
        }
        self.manager.clone()
    }

    /// The session to show: one that plays, else the one Windows calls current.
    fn session(&mut self) -> Option<Session> {
        let m = self.manager()?;
        let playing = m.GetSessions().ok().and_then(|list| {
            list.into_iter().find(|s| {
                s.GetPlaybackInfo()
                    .and_then(|i| i.PlaybackStatus())
                    .is_ok_and(|st| st == Status::Playing)
            })
        });
        playing.or_else(|| m.GetCurrentSession().ok())
    }

    fn poll(&mut self) -> Option<NowPlaying> {
        let s = self.session();
        self.session = s.clone();
        let s = s?;
        let props = s
            .TryGetMediaPropertiesAsync()
            .and_then(|op| op.join())
            .ok()?;
        let title = props.Title().map(|h| h.to_string()).unwrap_or_default();
        if title.is_empty() {
            return None;
        }
        let artist = props
            .Artist()
            .map(|h| h.to_string())
            .ok()
            .filter(|a| !a.is_empty())
            .or_else(|| props.AlbumArtist().ok().map(|h| h.to_string()))
            .unwrap_or_default();
        let app_id = s
            .SourceAppUserModelId()
            .map(|h| h.to_string())
            .unwrap_or_default();
        let info = s.GetPlaybackInfo().ok();
        let playing = info
            .as_ref()
            .and_then(|i| i.PlaybackStatus().ok())
            .is_some_and(|st| st == Status::Playing);
        let controls = info.as_ref().and_then(|i| i.Controls().ok());
        let flag = |f: fn(
            &windows::Media::Control::GlobalSystemMediaTransportControlsSessionPlaybackControls,
        ) -> Result<bool>| {
            controls.as_ref().and_then(|c| f(c).ok()).unwrap_or(false)
        };
        let shuffle = flag(|c| c.IsShuffleEnabled())
            .then(|| {
                info.as_ref()
                    .and_then(|i| i.IsShuffleActive().ok())
                    .and_then(|r| r.Value().ok())
            })
            .flatten();
        let repeat = flag(|c| c.IsRepeatEnabled())
            .then(|| {
                info.as_ref()
                    .and_then(|i| i.AutoRepeatMode().ok())
                    .and_then(|r| r.Value().ok())
                    .map(|m| match m {
                        MediaPlaybackAutoRepeatMode::Track => Repeat::One,
                        MediaPlaybackAutoRepeatMode::List => Repeat::All,
                        _ => Repeat::Off,
                    })
            })
            .flatten();

        let (mut position, mut duration) = (0.0, 0.0);
        if let Ok(t) = s.GetTimelineProperties() {
            let secs = |ticks: i64| ticks as f64 / 1e7;
            let start = t.StartTime().map(|d| secs(d.Duration)).unwrap_or(0.0);
            let end = t.EndTime().map(|d| secs(d.Duration)).unwrap_or(0.0);
            duration = (end - start).max(0.0);
            position = t.Position().map(|d| secs(d.Duration)).unwrap_or(0.0) - start;
            // The position is as of `LastUpdatedTime`; players report it only now and then.
            if playing {
                if let Ok(u) = t.LastUpdatedTime() {
                    let ago = winrt_now() - u.UniversalTime;
                    if ago > 0 && ago < 6 * 3600 * 10_000_000 {
                        position += secs(ago);
                    }
                }
            }
            if duration > 0.0 {
                position = position.clamp(0.0, duration);
            }
        }

        let track = format!("{app_id}\u{1}{title}\u{1}{artist}");
        if track != self.art_for {
            self.art_for = track.clone();
            self.art = None;
            self.accent = None;
            self.art_tries = 0;
        }
        // Browsers hand the cover over a moment after the title, so keep asking a while.
        if self.art.is_none() && self.art_tries < 8 {
            self.art_tries += 1;
            if let Some(px) = props
                .Thumbnail()
                .ok()
                .and_then(|r| self.decode_thumbnail(&r))
            {
                self.accent = Some(accent(&px));
                self.art = Some(px);
            }
        }
        if app_id != self.app_for {
            self.app_for = app_id.clone();
            self.app = self.app_info(&app_id);
        }
        self.sync_ytm_queue(&track, &app_id, &title, &artist);
        Some(NowPlaying {
            title,
            artist,
            app: self.app.0.clone(),
            app_id,
            playing,
            position,
            duration,
            at: Instant::now(),
            can_seek: flag(|c| c.IsPlaybackPositionEnabled()) && duration > 0.0,
            can_prev: flag(|c| c.IsPreviousEnabled()),
            can_next: flag(|c| c.IsNextEnabled()),
            shuffle,
            repeat,
            art: self.art.clone(),
            icon: self.app.1.clone(),
            accent: self.accent,
            is_youtube_music: self.is_ytm,
            queue: self.queue.clone(),
        })
    }

    fn command(&mut self, cmd: Cmd) {
        match cmd {
            Cmd::PlayQueue(index) => {
                self.play_ytm_queue(index);
                self.queue_at = None;
                return;
            }
            Cmd::RefreshQueue => {
                self.queue_at = None;
                return;
            }
            _ => {}
        }
        let Some(s) = self.session.clone().or_else(|| self.session()) else {
            return;
        };
        let _ = match cmd {
            Cmd::Toggle => s.TryTogglePlayPauseAsync().and_then(|op| op.join()),
            Cmd::Next => {
                self.queue_at = None;
                s.TrySkipNextAsync().and_then(|op| op.join())
            }
            Cmd::Prev => {
                self.queue_at = None;
                s.TrySkipPreviousAsync().and_then(|op| op.join())
            }
            Cmd::Seek(secs) => {
                let start = s
                    .GetTimelineProperties()
                    .and_then(|t| t.StartTime())
                    .map(|d| d.Duration)
                    .unwrap_or(0);
                s.TryChangePlaybackPositionAsync(start + (secs * 1e7) as i64)
                    .and_then(|op| op.join())
            }
            Cmd::Shuffle => {
                let on = s
                    .GetPlaybackInfo()
                    .and_then(|i| i.IsShuffleActive())
                    .and_then(|r| r.Value())
                    .unwrap_or(false);
                s.TryChangeShuffleActiveAsync(!on).and_then(|op| op.join())
            }
            Cmd::Repeat => {
                let mode = s
                    .GetPlaybackInfo()
                    .and_then(|i| i.AutoRepeatMode())
                    .and_then(|r| r.Value())
                    .unwrap_or(MediaPlaybackAutoRepeatMode::None);
                let next = match mode {
                    MediaPlaybackAutoRepeatMode::None => MediaPlaybackAutoRepeatMode::List,
                    MediaPlaybackAutoRepeatMode::List => MediaPlaybackAutoRepeatMode::Track,
                    _ => MediaPlaybackAutoRepeatMode::None,
                };
                s.TryChangeAutoRepeatModeAsync(next)
                    .and_then(|op| op.join())
            }
            Cmd::PlayQueue(_) | Cmd::RefreshQueue => return,
        };
    }

    fn uia(&mut self) -> Option<IUIAutomation> {
        if self.uia.is_none() {
            self.uia = unsafe { CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER) }.ok();
        }
        self.uia.clone()
    }

    fn sync_ytm_queue(&mut self, track: &str, app_id: &str, title: &str, artist: &str) {
        let lower_id = app_id.to_ascii_lowercase();
        let lower_app = self.app.0.to_ascii_lowercase();
        let is_ytm_app = lower_id.contains("cinhimbnkk") || lower_app.contains("youtube music");
        let is_chromium = is_ytm_app
            || [
                "chrome", "msedge", "edge", "brave", "vivaldi", "opera", "chromium",
            ]
            .iter()
            .any(|b| lower_id.contains(b) || lower_app.contains(b));
        if !is_chromium {
            self.is_ytm = false;
            self.queue.clear();
            self.queue_for.clear();
            self.queue_at = None;
            return;
        }
        if track != self.queue_for {
            self.queue_for = track.to_string();
            self.queue_at = None;
        }
        if self
            .queue_at
            .is_some_and(|t| t.elapsed() < Duration::from_secs(3))
        {
            return;
        }
        self.queue_at = Some(Instant::now());
        let Some(uia) = self.uia() else {
            return;
        };
        if let Some((doc, doc_name)) = find_ytm_document(&uia) {
            let items = read_ytm_items(&uia, &doc, title, artist);
            let title_match = doc_name
                .to_ascii_lowercase()
                .contains(&title.to_ascii_lowercase())
                || items.iter().any(|q| q.title.eq_ignore_ascii_case(title));
            if is_ytm_app || title_match {
                self.is_ytm = true;
                self.queue = items;
                return;
            }
        }
        self.is_ytm = is_ytm_app;
        if !is_ytm_app {
            self.queue.clear();
        }
    }

    fn play_ytm_queue(&mut self, index: usize) {
        let Some(uia) = self.uia() else {
            return;
        };
        let Some((doc, _)) = find_ytm_document(&uia) else {
            return;
        };
        let _ = invoke_ytm_item(&uia, &doc, index);
    }

    fn wic(&mut self) -> Option<IWICImagingFactory> {
        if self.wic.is_none() {
            self.wic =
                unsafe { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER) }
                    .ok();
        }
        self.wic.clone()
    }

    fn key(&mut self) -> u64 {
        self.next_key += 1;
        self.next_key
    }

    fn decode_thumbnail(&mut self, r: &IRandomAccessStreamReference) -> Option<Pixels> {
        let stream = r.OpenReadAsync().and_then(|op| op.join()).ok()?;
        let size = stream.Size().ok()? as u32;
        if size == 0 || size > 16 << 20 {
            return None;
        }
        let reader = DataReader::CreateDataReader(&stream).ok()?;
        reader.LoadAsync(size).and_then(|op| op.join()).ok()?;
        let mut bytes = vec![0u8; size as usize];
        reader.ReadBytes(&mut bytes).ok()?;
        let wic = self.wic()?;
        let px = unsafe { decode_square(&wic, &bytes) }.ok()?;
        let key = self.key();
        Some(Pixels { key, ..px })
    }

    /// The app's display name and icon, from its Start menu entry.
    fn app_info(&mut self, app_id: &str) -> (String, Option<Pixels>) {
        let fallback = fallback_name(app_id);
        if app_id.is_empty() {
            return (fallback, None);
        }
        let name = HSTRING::from(format!(r"shell:AppsFolder\{app_id}"));
        let item: Option<IShellItem> = unsafe { SHCreateItemFromParsingName(&name, None) }.ok();
        let Some(item) = item else {
            return (fallback, None);
        };
        let display = unsafe {
            item.GetDisplayName(SIGDN_NORMALDISPLAY).ok().map(|p| {
                let s = p.to_string().unwrap_or_default();
                CoTaskMemFree(Some(p.0 as *const _));
                s
            })
        }
        .filter(|s| !s.is_empty())
        .unwrap_or(fallback);
        let icon = self.wic().and_then(|wic| unsafe {
            let f: IShellItemImageFactory = item.cast().ok()?;
            let hbm = f
                .GetImage(
                    SIZE {
                        cx: ICON_PX,
                        cy: ICON_PX,
                    },
                    SIIGBF_ICONONLY | SIIGBF_BIGGERSIZEOK,
                )
                .ok()?;
            let bmp = wic.CreateBitmapFromHBITMAP(
                hbm,
                HPALETTE::default(),
                WICBitmapUsePremultipliedAlpha,
            );
            let _ = DeleteObject(hbm.into());
            let px = to_pixels(&wic, &bmp.ok()?.cast().ok()?, ICON_PX as u32).ok()?;
            Some(px)
        });
        let icon = icon.map(|p| Pixels {
            key: self.key(),
            ..p
        });
        (display, icon)
    }
}

/// `Spotify.exe` → "Spotify", `Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic` →
/// "ZuneMusic"; used when the Start menu has no entry for the app.
fn fallback_name(app_id: &str) -> String {
    let base = app_id.rsplit('!').next().unwrap_or(app_id);
    let base = base.rsplit('\\').next().unwrap_or(base);
    let base = base.strip_suffix(".exe").unwrap_or(base);
    let base = base.rsplit('.').next().unwrap_or(base);
    match base.to_ascii_lowercase().as_str() {
        "chrome" => "Chrome".into(),
        "msedge" => "Edge".into(),
        "firefox" => "Firefox".into(),
        "zunemusic" => "Media Player".into(),
        _ => {
            let mut c = base.chars();
            c.next()
                .map(|f| f.to_uppercase().collect::<String>() + c.as_str())
                .unwrap_or_default()
        }
    }
}

/// 100-ns ticks since 1601, WinRT's `DateTime`.
fn winrt_now() -> i64 {
    let unix = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    (unix.as_secs() as i64 + 11_644_473_600) * 10_000_000 + unix.subsec_nanos() as i64 / 100
}

/// Decode an image and crop it to a centred square (videos give 16:9 covers).
unsafe fn decode_square(wic: &IWICImagingFactory, bytes: &[u8]) -> Result<Pixels> {
    let stream = wic.CreateStream()?;
    stream.InitializeFromMemory(bytes)?;
    let dec =
        wic.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnLoad)?;
    let frame = dec.GetFrame(0)?;
    to_pixels(wic, &frame.cast()?, ART_PX)
}

unsafe fn to_pixels(wic: &IWICImagingFactory, src: &IWICBitmapSource, side: u32) -> Result<Pixels> {
    let (mut w, mut h) = (0u32, 0u32);
    src.GetSize(&mut w, &mut h)?;
    let (w, h) = (w.max(1), h.max(1));
    // Scale so the short side is `side`, then copy out the middle square.
    let k = side as f64 / w.min(h) as f64;
    let (sw, sh) = (
        ((w as f64 * k).round() as u32).max(side),
        ((h as f64 * k).round() as u32).max(side),
    );
    let scaler = wic.CreateBitmapScaler()?;
    scaler.Initialize(src, sw, sh, WICBitmapInterpolationModeFant)?;
    let conv = wic.CreateFormatConverter()?;
    conv.Initialize(
        &scaler,
        &GUID_WICPixelFormat32bppPBGRA,
        WICBitmapDitherTypeNone,
        None,
        0.0,
        WICBitmapPaletteTypeMedianCut,
    )?;
    let rect = WICRect {
        X: ((sw - side) / 2) as i32,
        Y: ((sh - side) / 2) as i32,
        Width: side as i32,
        Height: side as i32,
    };
    let stride = side * 4;
    let mut data = vec![0u8; (stride * side) as usize];
    conv.CopyPixels(&rect, stride, &mut data)?;
    Ok(Pixels {
        size: (side, side),
        data: Arc::new(data),
        key: 0,
    })
}

/// The cover's most vivid colour: an average weighted toward saturated, bright pixels,
/// then lifted to a colour that reads on the black notch.
fn accent(px: &Pixels) -> [f32; 3] {
    let (mut r, mut g, mut b, mut wsum) = (0.0f64, 0.0f64, 0.0f64, 0.0f64);
    for p in px.data.chunks_exact(4).step_by(3) {
        let a = p[3] as f64 / 255.0;
        if a < 0.5 {
            continue;
        }
        let (pb, pg, pr) = (
            p[0] as f64 / 255.0 / a,
            p[1] as f64 / 255.0 / a,
            p[2] as f64 / 255.0 / a,
        );
        let max = pr.max(pg).max(pb);
        let min = pr.min(pg).min(pb);
        let sat = if max > 0.0 { (max - min) / max } else { 0.0 };
        let w = 0.02 + sat * sat * max;
        r += pr * w;
        g += pg * w;
        b += pb * w;
        wsum += w;
    }
    if wsum <= 0.0 {
        return [0.85, 0.85, 0.9];
    }
    lift([(r / wsum) as f32, (g / wsum) as f32, (b / wsum) as f32])
}

/// Same hue, at least moderately saturated and bright.
fn lift(c: [f32; 3]) -> [f32; 3] {
    let max = c[0].max(c[1]).max(c[2]);
    let min = c[0].min(c[1]).min(c[2]);
    if max <= 0.0 {
        return [0.85, 0.85, 0.9];
    }
    let sat = (max - min) / max;
    // A grey cover stays grey, just lighter.
    let target_sat = if sat < 0.08 { sat } else { sat.max(0.55) };
    let v = max.max(0.9);
    let hue = c.map(|x| {
        if max > min {
            (x - min) / (max - min)
        } else {
            1.0
        }
    });
    hue.map(|h| v * (1.0 - target_sat * (1.0 - h)))
}

fn var_i4(v: i32) -> VARIANT {
    VARIANT {
        Anonymous: VARIANT_0 {
            Anonymous: ManuallyDrop::new(VARIANT_0_0 {
                vt: VT_I4,
                wReserved1: 0,
                wReserved2: 0,
                wReserved3: 0,
                Anonymous: VARIANT_0_0_0 { lVal: v },
            }),
        },
    }
}

struct OwnedVariant(VARIANT);

impl OwnedVariant {
    fn bstr(s: &str) -> Self {
        OwnedVariant(VARIANT {
            Anonymous: VARIANT_0 {
                Anonymous: ManuallyDrop::new(VARIANT_0_0 {
                    vt: VT_BSTR,
                    wReserved1: 0,
                    wReserved2: 0,
                    wReserved3: 0,
                    Anonymous: VARIANT_0_0_0 {
                        bstrVal: ManuallyDrop::new(BSTR::from(s)),
                    },
                }),
            },
        })
    }
}

impl Drop for OwnedVariant {
    fn drop(&mut self) {
        unsafe {
            let _ = VariantClear(&mut self.0);
        }
    }
}

unsafe extern "system" fn collect_chrome_hwnd(hwnd: HWND, lp: LPARAM) -> BOOL {
    if unsafe { IsWindowVisible(hwnd) }.as_bool() {
        let mut buf = [0u16; 32];
        let n = unsafe { GetClassNameW(hwnd, &mut buf) } as usize;
        if String::from_utf16_lossy(&buf[..n]) == "Chrome_WidgetWin_1" {
            let list = unsafe { &mut *(lp.0 as *mut Vec<HWND>) };
            list.push(hwnd);
        }
    }
    BOOL(1)
}

fn chrome_windows() -> Vec<HWND> {
    let mut list = Vec::new();
    unsafe {
        let _ = EnumWindows(
            Some(collect_chrome_hwnd),
            LPARAM(&mut list as *mut Vec<HWND> as isize),
        );
    }
    list
}

fn find_ytm_document(uia: &IUIAutomation) -> Option<(IUIAutomationElement, String)> {
    let doc_cond = unsafe {
        uia.CreatePropertyCondition(
            UIA_ControlTypePropertyId,
            &var_i4(UIA_DocumentControlTypeId.0),
        )
    }
    .ok()?;
    for hwnd in chrome_windows() {
        let Ok(win) = (unsafe { uia.ElementFromHandle(hwnd) }) else {
            continue;
        };
        let Ok(docs) = (unsafe { win.FindAll(TreeScope_Descendants, &doc_cond) }) else {
            continue;
        };
        let len = unsafe { docs.Length() }.unwrap_or(0);
        for i in 0..len {
            let Ok(doc) = (unsafe { docs.GetElement(i) }) else {
                continue;
            };
            let Ok(val) = (unsafe {
                doc.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
            }) else {
                continue;
            };
            let url = unsafe { val.CurrentValue() }
                .map(|b| b.to_string())
                .unwrap_or_default();
            if url.starts_with("https://music.youtube.com") {
                let name = unsafe { doc.CurrentName() }
                    .map(|b| b.to_string())
                    .unwrap_or_default();
                return Some((doc, name));
            }
        }
    }
    None
}

fn ytm_container(
    uia: &IUIAutomation,
    doc: &IUIAutomationElement,
) -> Option<(IUIAutomationElement, bool)> {
    let key = OwnedVariant::bstr("contents");
    let cond = unsafe { uia.CreatePropertyCondition(UIA_AutomationIdPropertyId, &key.0) }.ok()?;
    let cache = unsafe { uia.CreateCacheRequest() }.ok()?;
    unsafe {
        cache.AddProperty(UIA_ClassNamePropertyId).ok()?;
        cache
            .SetAutomationElementMode(AutomationElementMode_Full)
            .ok()?;
    }
    let found = unsafe { doc.FindAllBuildCache(TreeScope_Descendants, &cond, &cache) }.ok()?;
    let true_cond = unsafe { uia.CreateTrueCondition() }.ok()?;
    let len = unsafe { found.Length() }.unwrap_or(0);
    let mut playlist_fallback = None;
    for i in 0..len {
        let Ok(el) = (unsafe { found.GetElement(i) }) else {
            continue;
        };
        let cls = unsafe { el.CachedClassName() }
            .map(|b| b.to_string())
            .unwrap_or_default();
        let has_kids = unsafe { el.FindFirst(TreeScope_Children, &true_cond) }.is_ok();
        if !has_kids {
            continue;
        }
        if cls.contains("ytmusic-player-queue") {
            return Some((el, true));
        }
        if playlist_fallback.is_none()
            && (cls.contains("ytmusic-playlist-shelf-renderer")
                || cls.contains("ytmusic-shelf-renderer"))
        {
            playlist_fallback = Some((el, false));
        }
    }
    playlist_fallback
}

fn collect_uia_text(
    walker: &IUIAutomationTreeWalker,
    cache: &IUIAutomationCacheRequest,
    el: &IUIAutomationElement,
    depth: usize,
    out: &mut Vec<String>,
) {
    if depth > 6 {
        return;
    }
    if let Ok(name) = unsafe { el.CachedName() } {
        let s = name.to_string();
        let t = s.trim();
        if !t.is_empty() && !out.iter().any(|x| x == t) {
            out.push(t.to_string());
        }
    }
    let mut cur = unsafe { walker.GetFirstChildElementBuildCache(el, cache) }.ok();
    while let Some(kid) = cur {
        collect_uia_text(walker, cache, &kid, depth + 1, out);
        cur = unsafe { walker.GetNextSiblingElementBuildCache(&kid, cache) }.ok();
    }
}

fn join_text(
    walker: &IUIAutomationTreeWalker,
    cache: &IUIAutomationCacheRequest,
    el: &IUIAutomationElement,
) -> String {
    let mut parts = Vec::new();
    collect_uia_text(walker, cache, el, 0, &mut parts);
    parts.join(" ")
}

#[derive(Default)]
struct ExtractedItem {
    title: String,
    artist: String,
    duration: String,
    is_current: bool,
}

fn scan_ytm_item(
    walker: &IUIAutomationTreeWalker,
    cache: &IUIAutomationCacheRequest,
    el: &IUIAutomationElement,
    is_queue: bool,
    depth: usize,
    out: &mut ExtractedItem,
) {
    if depth > 6 {
        return;
    }
    let cls = unsafe { el.CachedClassName() }
        .map(|b| b.to_string())
        .unwrap_or_default();
    let aid = unsafe { el.CachedAutomationId() }
        .map(|b| b.to_string())
        .unwrap_or_default();
    let aria = unsafe { el.CachedAriaProperties() }
        .map(|b| b.to_string())
        .unwrap_or_default();
    let name = unsafe { el.CachedName() }
        .map(|b| b.to_string())
        .unwrap_or_default();
    if cls.contains("selected") || aria.contains("selected=true") {
        out.is_current = true;
    }
    if aid == "play-button" || cls.contains("ytmusic-play-button-renderer") {
        let low = name.to_ascii_lowercase();
        if low.starts_with("pause") || low.contains("playing") || aria.contains("pressed=true") {
            out.is_current = true;
        }
    }
    if is_queue {
        if cls.contains("song-title") && out.title.is_empty() {
            out.title = join_text(walker, cache, el);
            return;
        }
        if cls.contains("byline") && out.artist.is_empty() {
            out.artist = join_text(walker, cache, el);
            return;
        }
        if cls.contains("duration") && out.duration.is_empty() {
            out.duration = join_text(walker, cache, el);
            return;
        }
    } else {
        if (cls.contains("title-column") || (cls.contains("title") && !cls.contains("subtitle")))
            && out.title.is_empty()
        {
            out.title = join_text(walker, cache, el);
            return;
        }
        if cls.contains("secondary-flex-columns") && out.artist.is_empty() {
            out.artist = join_text(walker, cache, el);
            return;
        }
        if cls.contains("fixed-columns") && out.duration.is_empty() {
            out.duration = join_text(walker, cache, el);
            return;
        }
    }
    let mut cur = unsafe { walker.GetFirstChildElementBuildCache(el, cache) }.ok();
    while let Some(kid) = cur {
        scan_ytm_item(walker, cache, &kid, is_queue, depth + 1, out);
        cur = unsafe { walker.GetNextSiblingElementBuildCache(&kid, cache) }.ok();
    }
}

fn read_ytm_items(
    uia: &IUIAutomation,
    doc: &IUIAutomationElement,
    playing_title: &str,
    playing_artist: &str,
) -> Vec<QueueItem> {
    let Some((container, is_queue)) = ytm_container(uia, doc) else {
        return Vec::new();
    };
    let Ok(cache) = (unsafe { uia.CreateCacheRequest() }) else {
        return Vec::new();
    };
    unsafe {
        let _ = cache.AddProperty(UIA_ControlTypePropertyId);
        let _ = cache.AddProperty(UIA_ClassNamePropertyId);
        let _ = cache.AddProperty(UIA_AutomationIdPropertyId);
        let _ = cache.AddProperty(UIA_NamePropertyId);
        let _ = cache.AddProperty(UIA_AriaPropertiesPropertyId);
        let _ = cache.SetAutomationElementMode(AutomationElementMode_None);
    }
    let Ok(full_cache) = (unsafe { cache.Clone() }) else {
        return Vec::new();
    };
    unsafe {
        let _ = full_cache.SetAutomationElementMode(AutomationElementMode_Full);
    }
    let Ok(true_cond) = (unsafe { uia.CreateTrueCondition() }) else {
        return Vec::new();
    };
    let Ok(walker) = (unsafe { uia.ControlViewWalker() }) else {
        return Vec::new();
    };
    let Ok(children) =
        (unsafe { container.FindAllBuildCache(TreeScope_Children, &true_cond, &full_cache) })
    else {
        return Vec::new();
    };
    let len = unsafe { children.Length() }.unwrap_or(0).min(60);
    let mut items = Vec::new();
    for i in 0..len {
        let Ok(child) = (unsafe { children.GetElement(i) }) else {
            continue;
        };
        let mut parsed = ExtractedItem::default();
        scan_ytm_item(&walker, &full_cache, &child, is_queue, 0, &mut parsed);
        if parsed.title.is_empty() {
            continue;
        }
        items.push(QueueItem {
            index: i as usize,
            title: parsed.title,
            artist: parsed.artist,
            duration: parsed.duration,
            is_current: parsed.is_current,
        });
    }
    if !items.iter().any(|x| x.is_current) && !playing_title.is_empty() {
        let low_t = playing_title.to_ascii_lowercase();
        let low_a = playing_artist.to_ascii_lowercase();
        let idx = items
            .iter()
            .position(|x| {
                x.title.eq_ignore_ascii_case(playing_title)
                    && (low_a.is_empty() || x.artist.to_ascii_lowercase().contains(&low_a))
            })
            .or_else(|| {
                items
                    .iter()
                    .position(|x| x.title.to_ascii_lowercase() == low_t)
            });
        if let Some(i) = idx {
            items[i].is_current = true;
        }
    }
    items
}

fn invoke_element(el: &IUIAutomationElement) -> bool {
    if let Ok(p) =
        unsafe { el.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId) }
    {
        if unsafe { p.Invoke() }.is_ok() {
            return true;
        }
    }
    if let Ok(p) = unsafe {
        el.GetCurrentPatternAs::<IUIAutomationLegacyIAccessiblePattern>(
            UIA_LegacyIAccessiblePatternId,
        )
    } {
        if unsafe { p.DoDefaultAction() }.is_ok() {
            return true;
        }
    }
    false
}

fn invoke_ytm_item(uia: &IUIAutomation, doc: &IUIAutomationElement, target_index: usize) -> bool {
    let Some((container, _)) = ytm_container(uia, doc) else {
        return false;
    };
    let Ok(true_cond) = (unsafe { uia.CreateTrueCondition() }) else {
        return false;
    };
    let Ok(children) = (unsafe { container.FindAll(TreeScope_Children, &true_cond) }) else {
        return false;
    };
    let len = unsafe { children.Length() }.unwrap_or(0);
    if target_index as i32 >= len {
        return false;
    }
    let Ok(item) = (unsafe { children.GetElement(target_index as i32) }) else {
        return false;
    };
    let key = OwnedVariant::bstr("play-button");
    if let Ok(cond) = unsafe { uia.CreatePropertyCondition(UIA_AutomationIdPropertyId, &key.0) } {
        if let Ok(btn) = unsafe { item.FindFirst(TreeScope_Descendants, &cond) } {
            if invoke_element(&btn) {
                return true;
            }
        }
    }
    if let Ok(cond) = unsafe {
        uia.CreatePropertyCondition(
            UIA_ControlTypePropertyId,
            &var_i4(UIA_ButtonControlTypeId.0),
        )
    } {
        if let Ok(btn) = unsafe { item.FindFirst(TreeScope_Descendants, &cond) } {
            if invoke_element(&btn) {
                return true;
            }
        }
    }
    if let Ok(cond) = unsafe {
        uia.CreatePropertyCondition(
            UIA_ControlTypePropertyId,
            &var_i4(UIA_HyperlinkControlTypeId.0),
        )
    } {
        if let Ok(link) = unsafe { item.FindFirst(TreeScope_Descendants, &cond) } {
            if invoke_element(&link) {
                return true;
            }
        }
    }
    invoke_element(&item)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clocks() {
        assert_eq!(clock(65.4), "1:05");
        assert_eq!(clock(3723.0), "1:02:03");
        assert_eq!(clock(-3.0), "0:00");
    }

    #[test]
    fn app_names_without_a_start_menu_entry() {
        assert_eq!(fallback_name("Spotify.exe"), "Spotify");
        assert_eq!(fallback_name("Chrome"), "Chrome");
        assert_eq!(fallback_name("MSEdge"), "Edge");
        assert_eq!(
            fallback_name("Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic"),
            "Media Player"
        );
    }

    #[test]
    fn accents_read_on_black() {
        let navy = lift([0.05, 0.08, 0.3]);
        assert!(navy.iter().cloned().fold(0.0, f32::max) >= 0.89);
        assert!(navy[2] > navy[0]);
        let grey = lift([0.3, 0.3, 0.3]);
        assert!((grey[0] - grey[2]).abs() < 1e-4);
    }

    #[test]
    fn position_runs_only_while_playing() {
        let mut np = NowPlaying {
            title: "t".into(),
            artist: String::new(),
            app: String::new(),
            app_id: String::new(),
            playing: false,
            position: 10.0,
            duration: 100.0,
            at: Instant::now() - Duration::from_secs(5),
            can_seek: true,
            can_prev: true,
            can_next: true,
            shuffle: None,
            repeat: None,
            art: None,
            icon: None,
            accent: None,
            is_youtube_music: false,
            queue: Vec::new(),
        };
        assert_eq!(np.position_now(), 10.0);
        np.playing = true;
        assert!((np.position_now() - 15.0).abs() < 0.1);
    }
}
