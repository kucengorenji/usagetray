//! What is playing, from Windows' own media controls (GSMTC,
//! `Windows.Media.Control`): the same session the volume flyout shows, so Spotify,
//! browsers (YouTube, YouTube Music), Media Player and anything else that reports to it.
//!
//! A worker thread owns every WinRT object. It reads the session once a second and right
//! after a command, decodes the cover and the app's icon to plain pixels, and posts
//! `WM_MEDIA` to the notch when anything it shows has changed. The UI thread never waits
//! on WinRT.
//!
//! YouTube Music's Up Next is cached as on the Mac: the last queue read survives a
//! failed read, another player taking over and a relaunch (`ytm-queue.json` beside the
//! settings), so showing it again shows tracks at once while a fresh read is under way.

use std::mem::ManuallyDrop;
use std::path::PathBuf;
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
    AutomationElementMode_Full, CUIAutomation, IUIAutomation, IUIAutomationCacheRequest,
    IUIAutomationElement, IUIAutomationInvokePattern, IUIAutomationLegacyIAccessiblePattern,
    IUIAutomationTreeWalker, IUIAutomationValuePattern, TreeScope_Descendants,
    UIA_AriaPropertiesPropertyId, UIA_AutomationIdPropertyId, UIA_ClassNamePropertyId,
    UIA_ControlTypePropertyId, UIA_DocumentControlTypeId, UIA_HyperlinkControlTypeId,
    UIA_InvokePatternId, UIA_LegacyIAccessiblePatternId, UIA_NamePropertyId, UIA_TextControlTypeId,
    UIA_ValuePatternId,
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

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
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
    /// Starts the worker; it posts `msg` to `hwnd` when what is playing changes. The
    /// YouTube Music queue is kept in `data_dir`.
    pub fn start(hwnd: HWND, msg: u32, data_dir: PathBuf) -> Self {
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
                w.load_queue(data_dir.join(QUEUE_FILE));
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
    /// YouTube Music's queue as last read: kept while another player plays, while the
    /// page can't be reached and through a couple of empty reads.
    queue: Vec<QueueItem>,
    /// Reads in a row that found the page but no queue.
    queue_failures: u32,
    /// Where `queue` is kept between runs.
    queue_file: Option<PathBuf>,
}

/// The cached queue, beside `windows.json`.
const QUEUE_FILE: &str = "ytm-queue.json";
/// Empty reads in a row before the queue shown is dropped: one slow answer from a busy
/// browser shouldn't empty it, but a queue closed in YouTube Music should go.
const QUEUE_FAILURES_BEFORE_CLEARING: u32 = 3;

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
            // Kept, not shown, while another player plays.
            queue: if self.is_ytm {
                self.queue.clone()
            } else {
                Vec::new()
            },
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
            // Another player: the queue stays cached for when YouTube Music is back.
            self.is_ytm = false;
            self.queue_for.clear();
            self.queue_at = None;
            return;
        }
        if track != self.queue_for {
            self.queue_for = track.to_string();
            self.queue_at = None;
            // Until the read below lands, the cached queue marks the new song.
            mark_current(&mut self.queue, title, artist);
        }
        let ttl = if self.queue.is_empty() || self.queue_failures > 0 {
            Duration::from_secs(1)
        } else {
            Duration::from_secs(3)
        };
        if self.queue_at.is_some_and(|t| t.elapsed() < ttl) {
            return;
        }
        self.queue_at = Some(Instant::now());
        let Some(uia) = self.uia() else {
            return;
        };
        if let Some((doc, _doc_name)) = find_ytm_document(&uia) {
            self.is_ytm = true;
            let items = read_ytm_items(&uia, &doc, title, artist);
            self.take_queue(items);
            return;
        }
        // The page can't be reached (window closed or not exposed yet): keep the cache,
        // and show it for a browser whose song is in it.
        self.is_ytm = is_ytm_app
            || (!title.is_empty()
                && self
                    .queue
                    .iter()
                    .any(|q| q.title.eq_ignore_ascii_case(title)));
    }

    /// A read of a page that answered: kept unless it is the third empty one in a row.
    fn take_queue(&mut self, items: Vec<QueueItem>) {
        if items.is_empty() {
            self.queue_failures += 1;
            if self.queue_failures >= QUEUE_FAILURES_BEFORE_CLEARING && !self.queue.is_empty() {
                self.queue.clear();
                self.save_queue();
            }
            return;
        }
        self.queue_failures = 0;
        if items != self.queue {
            self.queue = items;
            self.save_queue();
        }
    }

    fn load_queue(&mut self, file: PathBuf) {
        self.queue = std::fs::read(&file)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        self.queue_file = Some(file);
    }

    fn save_queue(&self) {
        let Some(file) = &self.queue_file else {
            return;
        };
        if self.queue.is_empty() {
            let _ = std::fs::remove_file(file);
            return;
        }
        if let Ok(j) = serde_json::to_vec(&self.queue) {
            let tmp = file.with_extension("json.tmp");
            if std::fs::write(&tmp, j).is_ok() {
                let _ = std::fs::rename(tmp, file);
            }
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
    let walker = unsafe { uia.ControlViewWalker() }.ok();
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
            let url =
                unsafe { doc.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId) }
                    .ok()
                    .and_then(|val| unsafe { val.CurrentValue() }.ok())
                    .map(|b| b.to_string())
                    .unwrap_or_default();
            let name = unsafe { doc.CurrentName() }
                .map(|b| b.to_string())
                .unwrap_or_default();
            if url.starts_with("https://music.youtube.com") || name.ends_with("YouTube Music") {
                if let Some(ref w) = walker {
                    let _ = unsafe { w.GetFirstChildElement(&doc) };
                }
                return Some((doc, name));
            }
        }
    }
    None
}

fn ytm_scope(uia: &IUIAutomation, doc: &IUIAutomationElement) -> IUIAutomationElement {
    let key = OwnedVariant::bstr("player-page");
    if let Ok(cond) = unsafe { uia.CreatePropertyCondition(UIA_AutomationIdPropertyId, &key.0) } {
        if let Ok(pp) = unsafe { doc.FindFirst(TreeScope_Descendants, &cond) } {
            let pkey = OwnedVariant::bstr("play-button");
            if let Ok(pcond) =
                unsafe { uia.CreatePropertyCondition(UIA_AutomationIdPropertyId, &pkey.0) }
            {
                if let Ok(found) = unsafe { pp.FindAll(TreeScope_Descendants, &pcond) } {
                    let len = unsafe { found.Length() }.unwrap_or(0);
                    for i in 0..len {
                        if let Ok(el) = unsafe { found.GetElement(i) } {
                            let cls = unsafe { el.CurrentClassName() }
                                .map(|b| b.to_string())
                                .unwrap_or_default();
                            if cls.contains("ytmusic-item-thumbnail-overlay-renderer") {
                                return pp;
                            }
                        }
                    }
                }
            }
        }
    }
    doc.clone()
}

fn ytm_play_buttons(uia: &IUIAutomation, doc: &IUIAutomationElement) -> Vec<IUIAutomationElement> {
    let scope = ytm_scope(uia, doc);
    let key = OwnedVariant::bstr("play-button");
    let Ok(cond) = (unsafe { uia.CreatePropertyCondition(UIA_AutomationIdPropertyId, &key.0) })
    else {
        return Vec::new();
    };
    let Ok(cache) = (unsafe { uia.CreateCacheRequest() }) else {
        return Vec::new();
    };
    unsafe {
        if cache.AddProperty(UIA_ClassNamePropertyId).is_err()
            || cache.AddProperty(UIA_NamePropertyId).is_err()
            || cache.AddProperty(UIA_AriaPropertiesPropertyId).is_err()
            || cache
                .SetAutomationElementMode(AutomationElementMode_Full)
                .is_err()
        {
            return Vec::new();
        }
    }
    let Ok(found) = (unsafe { scope.FindAllBuildCache(TreeScope_Descendants, &cond, &cache) })
    else {
        return Vec::new();
    };
    let len = unsafe { found.Length() }.unwrap_or(0);
    let mut out = Vec::new();
    for i in 0..len {
        let Ok(el) = (unsafe { found.GetElement(i) }) else {
            continue;
        };
        let cls = unsafe { el.CachedClassName() }
            .map(|b| b.to_string())
            .unwrap_or_default();
        if cls.contains("ytmusic-item-thumbnail-overlay-renderer") {
            out.push(el);
        }
    }
    out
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

fn read_ytm_items(
    uia: &IUIAutomation,
    doc: &IUIAutomationElement,
    playing_title: &str,
    playing_artist: &str,
) -> Vec<QueueItem> {
    let buttons = ytm_play_buttons(uia, doc);
    if buttons.is_empty() {
        return Vec::new();
    }
    let Ok(sib_cache) = (unsafe { uia.CreateCacheRequest() }) else {
        return Vec::new();
    };
    unsafe {
        let _ = sib_cache.AddProperty(UIA_ControlTypePropertyId);
        let _ = sib_cache.AddProperty(UIA_ClassNamePropertyId);
        let _ = sib_cache.AddProperty(UIA_AutomationIdPropertyId);
        let _ = sib_cache.AddProperty(UIA_NamePropertyId);
        let _ = sib_cache.AddProperty(UIA_AriaPropertiesPropertyId);
        let _ = sib_cache.SetAutomationElementMode(AutomationElementMode_Full);
    }
    let Ok(walker) = (unsafe { uia.ControlViewWalker() }) else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for (raw_idx, btn) in buttons.iter().enumerate().take(80) {
        let btn_name = unsafe { btn.CachedName() }
            .map(|b| b.to_string())
            .unwrap_or_default();
        let aria = unsafe { btn.CachedAriaProperties() }
            .map(|b| b.to_string())
            .unwrap_or_default();
        let low_btn = btn_name.to_ascii_lowercase();
        let mut is_current = low_btn.starts_with("pause ")
            || low_btn.contains("playing")
            || aria.contains("pressed=true");
        if !is_current {
            if let Ok(parent) = unsafe { walker.GetParentElementBuildCache(btn, &sib_cache) } {
                let pcls = unsafe { parent.CachedClassName() }
                    .map(|b| b.to_string())
                    .unwrap_or_default();
                let paria = unsafe { parent.CachedAriaProperties() }
                    .map(|b| b.to_string())
                    .unwrap_or_default();
                if pcls.contains("selected") || paria.contains("selected=true") {
                    is_current = true;
                }
            }
        }
        let mut title = String::new();
        let mut artist = String::new();
        let mut duration = String::new();
        let mut cur = unsafe { walker.GetNextSiblingElementBuildCache(btn, &sib_cache) }.ok();
        for _ in 0..8 {
            let Some(sib) = cur else {
                break;
            };
            let ct = unsafe { sib.CachedControlType() }.unwrap_or_default();
            let cls = unsafe { sib.CachedClassName() }
                .map(|b| b.to_string())
                .unwrap_or_default();
            let aid = unsafe { sib.CachedAutomationId() }
                .map(|b| b.to_string())
                .unwrap_or_default();
            let nm = unsafe { sib.CachedName() }
                .map(|b| b.to_string())
                .unwrap_or_default();
            if aid == "play-button" {
                break;
            }
            if cls.contains("duration") {
                duration = unsafe { walker.GetFirstChildElementBuildCache(&sib, &sib_cache) }
                    .ok()
                    .and_then(|kid| unsafe { kid.CachedName() }.ok())
                    .map(|b| b.to_string().trim().to_string())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| nm.trim().to_string());
                break;
            } else if cls.contains("byline") || cls.contains("secondary-flex-columns") {
                if artist.is_empty() {
                    let t = nm.trim();
                    artist = if !t.is_empty() {
                        t.to_string()
                    } else {
                        join_text(&walker, &sib_cache, &sib)
                    };
                }
            } else if cls.contains("menu") {
                // Skip action-menu wrapper between artist and duration.
            } else if ct == UIA_TextControlTypeId
                || ct == UIA_HyperlinkControlTypeId
                || cls.contains("title")
            {
                let t = nm.trim();
                let txt = if !t.is_empty() {
                    t.to_string()
                } else {
                    join_text(&walker, &sib_cache, &sib)
                };
                if !txt.is_empty() {
                    if title.is_empty() {
                        title = txt;
                    } else if artist.is_empty() {
                        artist = txt;
                    }
                }
            }
            cur = unsafe { walker.GetNextSiblingElementBuildCache(&sib, &sib_cache) }.ok();
        }
        if title.is_empty() {
            title = btn_name
                .strip_prefix("Play ")
                .or_else(|| btn_name.strip_prefix("Pause "))
                .unwrap_or(&btn_name)
                .trim()
                .to_string();
        }
        if title.is_empty() {
            continue;
        }
        items.push(QueueItem {
            index: raw_idx,
            title,
            artist,
            duration,
            is_current,
        });
    }
    if !items.iter().any(|x| x.is_current) {
        mark_current(&mut items, playing_title, playing_artist);
    }
    if let Some(cur_pos) = items.iter().position(|x| x.is_current) {
        if cur_pos > 0 {
            if items.len() - cur_pos >= 4 {
                items.drain(0..cur_pos);
            } else {
                items.rotate_left(cur_pos);
            }
        }
    }
    items.truncate(40);
    items
}

/// Marks the song playing by its title (and artist, where it tells two apart); leaves
/// the marks alone when it isn't in the list.
fn mark_current(items: &mut [QueueItem], title: &str, artist: &str) {
    if title.is_empty() {
        return;
    }
    let low_a = artist.to_ascii_lowercase();
    let idx = items
        .iter()
        .position(|x| {
            x.title.eq_ignore_ascii_case(title)
                && (low_a.is_empty() || x.artist.to_ascii_lowercase().contains(&low_a))
        })
        .or_else(|| {
            items
                .iter()
                .position(|x| x.title.eq_ignore_ascii_case(title))
        });
    if let Some(i) = idx {
        for (n, x) in items.iter_mut().enumerate() {
            x.is_current = n == i;
        }
    }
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
    let buttons = ytm_play_buttons(uia, doc);
    let Some(btn) = buttons.get(target_index) else {
        return false;
    };
    invoke_element(btn)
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

    fn song(index: usize, title: &str, artist: &str, is_current: bool) -> QueueItem {
        QueueItem {
            index,
            title: title.into(),
            artist: artist.into(),
            duration: "3:00".into(),
            is_current,
        }
    }

    #[test]
    fn the_queue_survives_a_couple_of_empty_reads_and_a_relaunch() {
        let dir = std::env::temp_dir().join(format!("usagetray-queue-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let file = dir.join(QUEUE_FILE);
        let _ = std::fs::remove_file(&file);
        let mut w = Worker::default();
        w.load_queue(file.clone());
        assert!(w.queue.is_empty());
        let q = vec![song(0, "One", "A", true), song(1, "Two", "B", false)];
        w.take_queue(q.clone());
        w.take_queue(Vec::new());
        w.take_queue(Vec::new());
        assert_eq!(w.queue, q);

        let mut again = Worker::default();
        again.load_queue(file.clone());
        assert_eq!(again.queue, q);

        w.take_queue(Vec::new());
        assert!(w.queue.is_empty());
        assert!(!file.exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_new_song_is_marked_in_the_cached_queue() {
        let mut q = vec![song(0, "One", "A", true), song(1, "Two", "B", false)];
        mark_current(&mut q, "two", "b");
        assert!(!q[0].is_current && q[1].is_current);
        mark_current(&mut q, "Elsewhere", "");
        assert!(q[1].is_current);
    }
}
