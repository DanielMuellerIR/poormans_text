use std::ffi::{CStr, c_int, c_void};
use std::fs::File;
use std::io::{self, Write};
use std::os::fd::{AsRawFd, FromRawFd};

#[link(name = "fontconfig")]
unsafe extern "C" {
    fn FcConfigGetCurrent() -> *mut c_void;
    fn FcConfigAppFontAddFile(config: *mut c_void, file: *const u8) -> c_int;
}

const FACES: [(&CStr, &[u8]); 4] = [
    (
        c"Geist-Regular.otf",
        include_bytes!("../fonts/Geist-Regular.otf"),
    ),
    (
        c"Geist-SemiBold.otf",
        include_bytes!("../fonts/Geist-SemiBold.otf"),
    ),
    (
        c"GeistMono-Regular.otf",
        include_bytes!("../fonts/GeistMono-Regular.otf"),
    ),
    (
        c"GeistMono-SemiBold.otf",
        include_bytes!("../fonts/GeistMono-SemiBold.otf"),
    ),
];

fn register_face(name: &CStr, bytes: &[u8]) -> io::Result<File> {
    let descriptor = unsafe { libc::memfd_create(name.as_ptr(), libc::MFD_CLOEXEC) };
    if descriptor < 0 {
        return Err(io::Error::last_os_error());
    }
    let mut font = unsafe { File::from_raw_fd(descriptor) };
    font.write_all(bytes)?;
    Ok(font)
}

// Fontconfig registriert Dateipfade. FreeType kann sie später erneut öffnen,
// daher bleiben die anonymen OTF-Dateien bis zum Prozessende geöffnet.
pub(crate) fn register() -> Vec<File> {
    let Ok(fonts) = FACES
        .into_iter()
        .map(|(name, bytes)| register_face(name, bytes))
        .collect::<io::Result<Vec<_>>>()
    else {
        return Vec::new();
    };
    let config = unsafe { FcConfigGetCurrent() };
    if config.is_null() {
        return Vec::new();
    }
    for font in &fonts {
        let path = std::ffi::CString::new(format!("/proc/self/fd/{}", font.as_raw_fd()))
            .expect("numeric file descriptor");
        unsafe { FcConfigAppFontAddFile(config, path.as_ptr().cast()) };
    }
    fonts
}

pub(crate) fn apply() {
    let Some(display) = gtk::gdk::Display::default() else {
        return;
    };
    let provider = gtk::CssProvider::new();
    provider.load_from_string(
        r#"
        window { font-family: "Geist", sans-serif; }
        .source-panel {
            padding: 8px;
            border: 1px dashed alpha(currentColor, 0.30);
            border-radius: 10px;
            background: alpha(@theme_selected_bg_color, 0.05);
        }
        .source-panel textview, .source-panel textview text { background: transparent; }
        textview.monospace, textview.monospace text { font-family: "Geist Mono", monospace; }
        "#,
    );
    gtk::style_context_add_provider_for_display(
        &display,
        &provider,
        gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
    );
}
