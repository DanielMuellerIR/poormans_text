mod clipboard;
mod clipboard_ui;
mod comparison;
mod main_window;
mod model;
mod preferences;
mod profiles;
mod read_output;
mod receipt;
#[cfg(feature = "ui-self-test")]
mod self_test;
mod source_canvas;
mod source_raster;
mod typography;

use gtk::{gio, glib, prelude::*};
use main_window::{
    View, bounded_dropdown, dialog_error, label, launch_completed, reject_remote, row, scroll,
    set_sources, source_bridge, text_view, ticket_current,
};
use model::{OutputFile, tr};
use pmt_bridge::JobHandle;
#[cfg(feature = "ui-self-test")]
use serde_json::Value;
#[cfg(feature = "ui-self-test")]
use std::ffi::OsString;
use std::{
    cell::RefCell,
    path::PathBuf,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

type Shared = Rc<RefCell<State>>;
#[derive(Default)]
struct State {
    sources: Vec<PathBuf>,
    generation: u64,
    active: Option<JobHandle>,
    batch_pause: Option<main_window::BatchPause>,
    raster_jobs: Vec<(u64, JobHandle)>,
    cancelled: bool,
    closing: bool,
    files: Vec<OutputFile>,
    output_open: Option<Arc<AtomicBool>>,
    clipboard_source: Option<Arc<clipboard::Source>>,
    clipboard_read: Option<clipboard::ReadHandle>,
    profile: profiles::Selection,
    selection_binding: Option<main_window::selection::Binding>,
    #[cfg(feature = "ui-self-test")]
    test_response: Option<Value>,
    #[cfg(feature = "ui-self-test")]
    test_conversion_args: Vec<OsString>,
    #[cfg(feature = "ui-self-test")]
    test_clear: Option<Box<dyn FnOnce()>>,
}
impl State {
    fn is_busy(&self) -> bool {
        self.active.is_some() || self.clipboard_read.is_some() || !self.raster_jobs.is_empty()
    }

    fn advance_generation(&mut self) {
        self.generation += 1;
        self.cancel_output_open();
    }

    fn begin_output_open(&mut self) -> Option<Arc<AtomicBool>> {
        if self.closing {
            return None;
        }
        self.cancel_output_open();
        let cancel = Arc::new(AtomicBool::new(false));
        self.output_open = Some(cancel.clone());
        Some(cancel)
    }

    fn cancel_output_open(&mut self) {
        if let Some(cancel) = self.output_open.take() {
            cancel.store(true, Ordering::Release);
        }
    }
}

fn main() -> glib::ExitCode {
    let _fonts = typography::register();
    let application = gtk::Application::builder()
        .application_id("org.poormanstext.Linux")
        .flags(gio::ApplicationFlags::HANDLES_OPEN)
        .build();
    application.connect_startup(|_| typography::apply());
    let session: Rc<RefCell<Option<(Shared, View)>>> = Rc::new(RefCell::new(None));
    {
        let session = session.clone();
        application.connect_activate(move |app| {
            if let Some((_, view)) = session.borrow().as_ref() {
                view.window.present();
                return;
            }
            let ui = main_window::build(app, vec![]);
            *session.borrow_mut() = Some(ui);
        });
    }
    {
        let session = session.clone();
        application.connect_open(move |app, files, _| {
            let paths = files.iter().filter_map(gio::File::path).collect::<Vec<_>>();
            let rejected = paths.len() != files.len();
            if session.borrow().is_none() {
                let ui = main_window::build(app, paths);
                *session.borrow_mut() = Some(ui);
            } else if let Some((state, view)) = session.borrow().as_ref() {
                set_sources(state, view, paths);
                view.window.present();
            }
            if rejected && let Some((_, view)) = session.borrow().as_ref() {
                reject_remote(view);
            }
        });
    }
    // Vor GApplication absolut machen: Auch relative Namen mit führendem Minus
    // bleiben damit Dateinamen. OsString erhält ungültige UTF8 bis zur CLI-Diagnose.
    let mut arguments = std::env::args_os();
    let mut argv = vec![
        arguments
            .next()
            .unwrap_or_else(|| "poormans-text-app".into()),
    ];
    for (index, path) in arguments.enumerate() {
        if index == 0 && path == "--" {
            continue;
        }
        let path = PathBuf::from(path);
        let absolute = if path.is_absolute() {
            path
        } else {
            match std::env::current_dir() {
                Ok(directory) => directory.join(path),
                Err(error) => {
                    eprintln!(
                        "{}: {}",
                        tr(
                            "Das Startverzeichnis ist nicht lesbar",
                            "The working directory cannot be read"
                        ),
                        error
                    );
                    return glib::ExitCode::FAILURE;
                }
            }
        };
        argv.push(absolute.into_os_string());
    }
    application.run_with_args_os(&argv)
}

fn cli_path() -> PathBuf {
    if let Some(p) = std::env::var_os("PMT_CLI") {
        return p.into();
    }
    std::env::current_exe()
        .ok()
        .map(|p| p.with_file_name("poormans-text"))
        .unwrap_or_else(|| PathBuf::from("/nonexistent/poormans-text"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn output_open_is_cancelled_when_replaced_invalidation_or_close_occurs() {
        let mut state = State::default();
        let old_open = state.begin_output_open().unwrap();
        let current = state.begin_output_open().unwrap();
        assert!(old_open.load(Ordering::Acquire));
        assert!(!current.load(Ordering::Acquire));

        state.advance_generation();
        assert!(current.load(Ordering::Acquire));
        assert!(state.output_open.is_none());

        let closing = state.begin_output_open().unwrap();
        state.closing = true;
        state.cancel_output_open();
        assert!(closing.load(Ordering::Acquire));
        assert!(state.begin_output_open().is_none());
    }
}
