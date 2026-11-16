//! Preferences that only the Windows app has. Shared settings (notifications, intervals,
//! cost mode) live in the core database; these sit next to it in `windows.json`.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Prefs {
    /// Step aside while a full-screen game, video or presentation is in front.
    pub hide_in_fullscreen: bool,
    /// The closed notch becomes a thin line, for screens where the top edge is busy.
    pub minimal: bool,
    /// A see-through black body instead of solid black. There is no blur behind it:
    /// Windows blurs only whole windows, not a shape that moves.
    pub glass: bool,
    /// What is playing: the Music page, and the cover and bars beside the closed notch.
    pub now_playing: bool,
    /// The bars follow the sound itself (WASAPI loopback) instead of a steady bounce.
    pub live_visualizer: bool,
}

impl Default for Prefs {
    fn default() -> Self {
        Prefs {
            hide_in_fullscreen: true,
            minimal: false,
            glass: true,
            now_playing: true,
            live_visualizer: true,
        }
    }
}

fn path(data_dir: &Path) -> PathBuf {
    data_dir.join("windows.json")
}

impl Prefs {
    pub fn load(data_dir: &Path) -> Self {
        std::fs::read(path(data_dir))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, data_dir: &Path) {
        if let Ok(j) = serde_json::to_vec_pretty(self) {
            let tmp = data_dir.join("windows.json.tmp");
            if std::fs::write(&tmp, j).is_ok() {
                let _ = std::fs::rename(tmp, path(data_dir));
            }
        }
    }
}

/// "Start with Windows" is the `Run` registry value itself, so it never goes out of sync
/// with what Task Manager's Startup apps page shows or changes.
#[cfg(windows)]
pub mod autostart {
    const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
    const NAME: &str = "UsageTray";

    pub fn enabled() -> bool {
        windows_registry::CURRENT_USER
            .open(RUN)
            .and_then(|k| k.get_string(NAME))
            .is_ok()
    }

    pub fn set(on: bool) -> windows::core::Result<()> {
        let key = windows_registry::CURRENT_USER.create(RUN)?;
        if on {
            let exe = std::env::current_exe().map_err(|e| {
                windows::core::Error::new(windows::core::HRESULT(-1), e.to_string())
            })?;
            key.set_string(NAME, format!("\"{}\"", exe.display()))
        } else {
            match key.remove_value(NAME) {
                Ok(()) => Ok(()),
                // Already off.
                Err(e) if e.code().0 as u32 == 0x8007_0002 => Ok(()),
                Err(e) => Err(e),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_round_trip() {
        let dir = std::env::temp_dir().join(format!("ut-prefs-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(Prefs::load(&dir), Prefs::default());
        let p = Prefs {
            hide_in_fullscreen: false,
            minimal: true,
            glass: false,
            now_playing: false,
            live_visualizer: false,
        };
        p.save(&dir);
        assert_eq!(Prefs::load(&dir), p);
        // Fields added later fall back to their defaults.
        std::fs::write(dir.join("windows.json"), br#"{"minimal":true}"#).unwrap();
        assert!(Prefs::load(&dir).hide_in_fullscreen);
        assert!(Prefs::load(&dir).now_playing);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
