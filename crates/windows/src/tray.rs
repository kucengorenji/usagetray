//! Notification-area icon. It shows the lowest percent left as a number, coloured like the
//! bars, drawn at the exact pixel size Windows asks for. Left click opens the notch; right
//! click shows a menu.

use usagetray_core::StateDto;
use windows::core::{w, Result, PCWSTR};
use windows::Win32::Foundation::{HWND, POINT};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::HiDpi::GetSystemMetricsForDpi;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::gfx::{Align, Canvas, Color, Factories, Font, Offscreen, TextCache};
use crate::paint::tone;

pub const WM_TRAY: u32 = WM_APP + 10;
const ID: u32 = 1;

pub const CMD_OPEN: u32 = 1;
pub const CMD_REFRESH: u32 = 2;
pub const CMD_AUTOSTART: u32 = 3;
pub const CMD_FULLSCREEN: u32 = 4;
pub const CMD_MINIMAL: u32 = 5;
pub const CMD_SETTINGS: u32 = 6;
pub const CMD_QUIT: u32 = 9;

pub struct Tray {
    hwnd: HWND,
    icon: Option<HICON>,
    shown: Option<(Option<i64>, bool, u32)>,
    added: bool,
}

/// Light taskbars need dark digits.
fn taskbar_is_light() -> bool {
    windows_registry::CURRENT_USER
        .open(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        .and_then(|k| k.get_u32("SystemUsesLightTheme"))
        .is_ok_and(|v| v == 1)
}

fn tip(s: &StateDto) -> [u16; 128] {
    let mut text = s.title();
    if s.refreshing {
        text.push_str(" · updating");
    }
    let mut out = [0u16; 128];
    for (i, c) in text.encode_utf16().take(127).enumerate() {
        out[i] = c;
    }
    out
}

impl Tray {
    pub fn new(hwnd: HWND) -> Self {
        Tray {
            hwnd,
            icon: None,
            shown: None,
            added: false,
        }
    }

    fn data(&self) -> NOTIFYICONDATAW {
        NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: self.hwnd,
            uID: ID,
            uCallbackMessage: WM_TRAY,
            ..Default::default()
        }
    }

    /// Add (or, after Explorer restarts, re-add) the icon and bring it up to date.
    pub fn add(&mut self, f: &Factories, s: &StateDto, dpi: u32) {
        self.added = false;
        self.shown = None;
        self.update(f, s, dpi);
    }

    pub fn update(&mut self, f: &Factories, s: &StateDto, dpi: u32) {
        let left = s.lowest.as_ref().map(|l| l.percent_left.round() as i64);
        let light = taskbar_is_light();
        let px = unsafe { GetSystemMetricsForDpi(SM_CXSMICON, dpi) }.max(16) as u32;
        let key = (left, light, px);
        let mut nid = self.data();
        nid.uFlags = NIF_TIP | NIF_SHOWTIP | NIF_MESSAGE;
        nid.szTip = tip(s);
        if self.shown != Some(key) {
            if let Ok(icon) = render(f, left, light, px) {
                if let Some(old) = self.icon.replace(icon) {
                    unsafe {
                        let _ = DestroyIcon(old);
                    }
                }
                self.shown = Some(key);
            }
        }
        if let Some(i) = self.icon {
            nid.hIcon = i;
            nid.uFlags |= NIF_ICON;
        }
        unsafe {
            if self.added {
                let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
            } else if Shell_NotifyIconW(NIM_ADD, &nid).as_bool() {
                nid.Anonymous.uVersion = NOTIFYICON_VERSION_4;
                let _ = Shell_NotifyIconW(NIM_SETVERSION, &nid);
                self.added = true;
            }
        }
    }

    pub fn remove(&mut self) {
        if self.added {
            unsafe {
                let _ = Shell_NotifyIconW(NIM_DELETE, &self.data());
            }
            self.added = false;
        }
    }

    /// Right-click menu at the cursor. Returns the chosen command, or 0.
    pub fn menu(&self, autostart: bool, hide_fullscreen: bool, minimal: bool) -> u32 {
        unsafe {
            let Ok(m) = CreatePopupMenu() else {
                return 0;
            };
            let check = |on: bool| if on { MF_CHECKED } else { MF_UNCHECKED };
            let items: [(u32, PCWSTR, MENU_ITEM_FLAGS); 9] = [
                (CMD_OPEN, w!("Open UsageTray"), MF_STRING),
                (CMD_REFRESH, w!("Refresh now"), MF_STRING),
                (CMD_SETTINGS, w!("Settings"), MF_STRING),
                (0, PCWSTR::null(), MF_SEPARATOR),
                (
                    CMD_AUTOSTART,
                    w!("Start with Windows"),
                    MF_STRING | check(autostart),
                ),
                (
                    CMD_FULLSCREEN,
                    w!("Hide in full screen"),
                    MF_STRING | check(hide_fullscreen),
                ),
                (CMD_MINIMAL, w!("Minimal notch"), MF_STRING | check(minimal)),
                (0, PCWSTR::null(), MF_SEPARATOR),
                (CMD_QUIT, w!("Quit"), MF_STRING),
            ];
            for (id, text, flags) in items {
                let _ = AppendMenuW(m, flags, id as usize, text);
            }
            let _ = SetMenuDefaultItem(m, CMD_OPEN, 0);
            let mut pt = POINT::default();
            let _ = GetCursorPos(&mut pt);
            // Without this the menu does not close when you click elsewhere.
            let _ = SetForegroundWindow(self.hwnd);
            let cmd = TrackPopupMenu(
                m,
                TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_RIGHTALIGN,
                pt.x,
                pt.y,
                None,
                self.hwnd,
                None,
            );
            let _ = DestroyMenu(m);
            cmd.0 as u32
        }
    }
}

impl Drop for Tray {
    fn drop(&mut self) {
        self.remove();
        if let Some(i) = self.icon.take() {
            unsafe {
                let _ = DestroyIcon(i);
            }
        }
    }
}

/// The icon: the number in bold over a thin bar of what is left.
fn render(f: &Factories, left: Option<i64>, light: bool, px: u32) -> Result<HICON> {
    let off = Offscreen::new(f, (px, px), 96.0)?;
    let mut cache = TextCache::new();
    {
        let mut c = Canvas::new(&off.dc, f, &mut cache, false)?;
        unsafe { off.dc.BeginDraw() };
        c.clear(Color(0.0, 0.0, 0.0, 0.0));
        let s = px as f32;
        let ink = if light {
            Color::hex(0x1C1C1E)
        } else {
            Color::white(1.0)
        };
        match left {
            Some(l) => {
                let text = l.clamp(0, 100).to_string();
                let size = match text.len() {
                    1 | 2 => s * 0.72,
                    _ => s * 0.52,
                };
                c.text(
                    &text,
                    Font::display(size, 700),
                    -2.0,
                    s * 0.40,
                    s + 4.0,
                    ink,
                    Align::Center,
                );
                let bar_h = (s / 8.0).round().max(2.0);
                let y = s - bar_h - (s / 16.0).round();
                c.fill_rrect(
                    crate::gfx::Rect::new(1.0, y, s - 2.0, bar_h),
                    bar_h / 2.0,
                    ink.alpha(0.28),
                );
                let fw = ((s - 2.0) * l.clamp(0, 100) as f32 / 100.0).max(bar_h);
                c.fill_rrect(
                    crate::gfx::Rect::new(1.0, y, fw, bar_h),
                    bar_h / 2.0,
                    tone(l as f64),
                );
            }
            None => {
                c.ring(
                    s / 2.0,
                    s / 2.0,
                    s * 0.36,
                    ink.alpha(0.9),
                    (s / 9.0).max(1.5),
                );
            }
        }
        unsafe { off.dc.EndDraw(None, None)? };
    }
    let mut pixels = off.pixels()?;
    // Icons want straight alpha.
    for p in pixels.chunks_exact_mut(4) {
        let a = p[3] as u32;
        if a > 0 && a < 255 {
            for ch in &mut p[..3] {
                *ch = ((*ch as u32 * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
    icon_from_bgra(&pixels, px)
}

fn icon_from_bgra(pixels: &[u8], px: u32) -> Result<HICON> {
    unsafe {
        let bi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: px as i32,
                biHeight: -(px as i32),
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits = std::ptr::null_mut();
        let color = CreateDIBSection(None, &bi, DIB_RGB_COLORS, &mut bits, None, 0)?;
        std::ptr::copy_nonoverlapping(pixels.as_ptr(), bits as *mut u8, pixels.len());
        let mask = CreateBitmap(px as i32, px as i32, 1, 1, None);
        let info = ICONINFO {
            fIcon: true.into(),
            xHotspot: 0,
            yHotspot: 0,
            hbmMask: mask,
            hbmColor: color,
        };
        let icon = CreateIconIndirect(&info);
        let _ = DeleteObject(color.into());
        let _ = DeleteObject(mask.into());
        icon
    }
}
