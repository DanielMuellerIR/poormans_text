use super::{
    queue::{self, Run, TemporaryDirectory},
    results::{render_response, show_files},
};
use crate::{Shared, View, model::tr};
use gtk::{glib, prelude::*};
use pmt_bridge::{Bridge, ErrorKind, Event, Job};
use serde_json::Value;
use std::{fs, path::PathBuf, time::Duration};

pub(crate) struct BatchPause {
    _directory: TemporaryDirectory,
    marker: PathBuf,
    requested: bool,
}

impl BatchPause {
    fn new() -> Result<Self, String> {
        let directory = TemporaryDirectory::new()?;
        let marker = directory.child("pause");
        Ok(Self {
            _directory: directory,
            marker,
            requested: false,
        })
    }

    fn set_requested(&mut self, pause: bool) -> std::io::Result<()> {
        if pause {
            fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&self.marker)?;
        } else if let Err(error) = fs::remove_file(&self.marker)
            && error.kind() != std::io::ErrorKind::NotFound
        {
            return Err(error);
        }
        self.requested = pause;
        Ok(())
    }
}

pub(super) fn toggle_batch_pause(state: &Shared, view: &View) {
    let mut state = state.borrow_mut();
    if state.cancelled || state.closing {
        return;
    }
    let Some(pause) = state.batch_pause.as_mut() else {
        return;
    };
    let requested = !pause.requested;
    if let Err(error) = pause.set_requested(requested) {
        view.rejection.set_text(&format!(
            "{} · {error}",
            tr(
                "Stapel-Pause konnte nicht geändert werden",
                "Could not change batch pause"
            )
        ));
        return;
    }
    view.batch_pause.set_label(if requested {
        tr("Stapel fortsetzen", "Resume batch")
    } else {
        tr("Stapel pausieren", "Pause batch")
    });
    view.status.set_text(if requested {
        tr(
            "Pause angefordert · begonnene Dokumente werden fertig",
            "Pause requested · active documents finish first",
        )
    } else {
        tr("Stapel wird fortgesetzt…", "Resuming batch…")
    });
}

pub(super) fn cancel_job(state: &Shared, view: &View) {
    let (job, clipboard, rasters) = {
        let mut s = state.borrow_mut();
        if !s.is_busy() {
            return;
        }
        s.cancelled = true;
        s.advance_generation();
        (
            s.active.clone(),
            s.clipboard_read.clone(),
            s.raster_jobs
                .iter()
                .map(|(_, handle)| handle.clone())
                .collect::<Vec<_>>(),
        )
    };
    for handle in rasters {
        handle.cancel();
    }
    if let Some(job) = job {
        job.cancel();
    }
    if let Some(clipboard) = clipboard {
        clipboard.cancel();
    }
    view.status.set_text(tr(
        "Abbruch angefordert · warte auf Bereinigung…",
        "Cancellation requested · waiting for cleanup…",
    ));
    view.cancel.set_sensitive(false);
    view.batch_pause.set_sensitive(false);
}

type SuccessHook = Option<Box<dyn FnOnce(&Value)>>;
pub(super) fn launch(state: &Shared, view: &View, job: Job, conversion: bool) {
    launch_completed(state, view, job, conversion, None);
}
pub(crate) fn launch_completed(
    state: &Shared,
    view: &View,
    job: Job,
    conversion: bool,
    completed: SuccessHook,
) {
    launch_with_context(state, view, job, conversion, completed, None);
}

pub(super) fn launch_conversion(state: &Shared, view: &View, run: Run) {
    let args = run.cli_arguments();
    #[cfg(feature = "ui-self-test")]
    crate::self_test::conversion_arguments(state, &args);
    let mut note = None;
    let batch = run.sources.len() > 1
        || run.sources.first().is_some_and(|path| {
            path.is_dir()
                && !path
                    .extension()
                    .and_then(|ext| ext.to_str())
                    .is_some_and(|ext| {
                        ext.eq_ignore_ascii_case("rtfd") || ext.eq_ignore_ascii_case("mbox")
                    })
        });
    let pause = if batch {
        match BatchPause::new() {
            Ok(pause) => Some(pause),
            Err(error) => {
                note = Some(format!(
                    "{} · {error}",
                    tr("Stapel-Pause nicht verfügbar", "Batch pause unavailable")
                ));
                None
            }
        }
    } else {
        None
    };
    let job = if let Some(pause) = &pause {
        run.bridge
            .start_pausable_conversion(args, pause.marker.clone())
    } else {
        run.bridge.start_conversion(args)
    };
    state.borrow_mut().batch_pause = pause;
    launch_with_context(state, view, job, true, None, Some(run));
    if let Some(note) = note {
        view.rejection.set_text(&note);
    }
}

fn launch_with_context(
    state: &Shared,
    view: &View,
    job: Job,
    conversion: bool,
    mut completed: SuccessHook,
    run: Option<Run>,
) {
    view.rejection.set_text("");
    {
        let mut s = state.borrow_mut();
        s.advance_generation();
        s.cancelled = false;
        s.active = Some(job.handle);
        #[cfg(feature = "ui-self-test")]
        crate::self_test::job_started(&mut s, conversion);
    }
    let append_results = conversion && view.queue.keeps_results();
    if conversion {
        view.queue.set_active_run(run.as_ref());
    }
    if conversion && !append_results {
        super::results::clear(state, view);
    }
    let pausable = state.borrow().batch_pause.is_some();
    view.batch_pause.set_visible(pausable);
    view.batch_pause.set_sensitive(pausable);
    view.batch_pause
        .set_label(tr("Stapel pausieren", "Pause batch"));
    view.queue.set_draft_sensitive(false);
    view.browser.set_sensitive(false);
    view.convert.set_sensitive(false);
    view.cancel.set_sensitive(true);
    view.source_controls.set_sensitive(false);
    view.setup_controls.set_sensitive(false);
    view.options.set_sensitive(false);
    view.status.set_text(tr("Läuft…", "Running…"));
    view.diagnostics.buffer().set_text("");
    view.details.buffer().set_text("");
    let state = state.clone();
    let view = view.clone();
    glib::timeout_add_local(Duration::from_millis(75), move || {
        view.progress.pulse();
        loop {
            let event = match job.events.try_recv() {
                Ok(event) => event,
                Err(std::sync::mpsc::TryRecvError::Empty) => break,
                Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                    let closing = {
                        let mut s = state.borrow_mut();
                        s.active = None;
                        s.batch_pause.take();
                        s.closing
                    };
                    view.queue.set_draft_sensitive(true);
                    view.browser.set_sensitive(true);
                    view.convert.set_sensitive(true);
                    view.cancel.set_sensitive(false);
                    view.batch_pause.set_visible(false);
                    view.source_controls.set_sensitive(true);
                    view.setup_controls.set_sensitive(true);
                    view.options.set_sensitive(true);
                    view.progress.set_fraction(0.0);
                    view.status.set_text(tr(
                        "Prozessverbindung beendet · kein Erfolg bestätigt",
                        "Process connection ended · no success confirmed",
                    ));
                    #[cfg(feature = "ui-self-test")]
                    let closing = closing || crate::self_test::quit_after_job(conversion);
                    if closing {
                        view.window.close();
                    } else if conversion {
                        queue::finished(&state, &view, true);
                    }
                    return glib::ControlFlow::Break;
                }
            };
            match event {
                Event::ProgressText(text) => {
                    let pause_requested = state
                        .borrow()
                        .batch_pause
                        .as_ref()
                        .is_some_and(|pause| pause.requested);
                    if !state.borrow().cancelled && !pause_requested {
                        view.status.set_text(
                            &text
                                .lines()
                                .last()
                                .unwrap_or("")
                                .chars()
                                .take(160)
                                .collect::<String>(),
                        );
                    }
                    let buffer = view.diagnostics.buffer();
                    let mut end = buffer.end_iter();
                    if buffer.char_count() < 1_000_000 {
                        buffer.insert(&mut end, &(text + "\n"));
                    }
                }
                Event::Finished(result) => {
                    let (cancelled, closing) = {
                        let mut s = state.borrow_mut();
                        s.active = None;
                        s.batch_pause.take();
                        (s.cancelled, s.closing)
                    };
                    #[cfg(feature = "ui-self-test")]
                    crate::self_test::job_finished(conversion, cancelled);
                    view.queue.set_draft_sensitive(true);
                    view.browser.set_sensitive(true);
                    view.convert.set_sensitive(true);
                    view.cancel.set_sensitive(false);
                    view.batch_pause.set_visible(false);
                    view.source_controls.set_sensitive(true);
                    view.setup_controls.set_sensitive(true);
                    view.options.set_sensitive(true);
                    view.progress.set_fraction(0.0);
                    if cancelled {
                        #[cfg(feature = "ui-self-test")]
                        crate::self_test::job_cancelled(closing);
                        view.status.set_text(tr(
                            "Abbruch beendet · fertige Ausgaben können bestehen",
                            "Cancellation finished · completed outputs may remain",
                        ));
                        let details = match &result {
                            Ok(value) => value.clone(),
                            Err(error) => {
                                serde_json::json!({"message":error.message,"stderr":error.stderr,"response":error.response})
                            }
                        };
                        if conversion {
                            let available = result.as_ref().ok().or_else(|| {
                                result
                                    .as_ref()
                                    .err()
                                    .and_then(|error| error.response.as_ref())
                            });
                            if let Some(response) = available {
                                show_files(&state, &view, response, run.as_ref(), append_results);
                                view.result_tabs.set_current_page(Some(0));
                            }
                        }
                        render_response(&view, &details);
                    } else {
                        match result {
                            Ok(value) => {
                                #[cfg(feature = "ui-self-test")]
                                crate::self_test::job_response(&state, Some(&value));

                                render_response(&view, &value);
                                if conversion {
                                    #[cfg(feature = "ui-self-test")]
                                    crate::self_test::conversion_result(&value);
                                    show_files(&state, &view, &value, run.as_ref(), append_results);
                                    view.result_tabs.set_current_page(Some(0));
                                    let ok = value.get("ok").and_then(Value::as_bool) == Some(true);
                                    view.status.set_text(if ok {
                                        tr("Abgeschlossen", "Completed")
                                    } else {
                                        tr(
                                            "Fehler · Diagnosen prüfen",
                                            "Failed · review diagnostics",
                                        )
                                    });
                                } else {
                                    view.result_tabs.set_current_page(Some(1));
                                    view.status.set_text(tr(
                                        "Informationen unter Diagnosen / Katalog",
                                        "Information in Diagnostics / catalog",
                                    ));
                                }
                                if let Some(completed) = completed.take() {
                                    completed(&value);
                                }
                            }
                            Err(error) => {
                                #[cfg(feature = "ui-self-test")]
                                crate::self_test::job_response(&state, error.response.as_ref());
                                view.result_tabs.set_current_page(Some(1));
                                #[cfg(feature = "ui-self-test")]
                                crate::self_test::job_error(&error);
                                view.status
                                    .set_text(if error.kind == ErrorKind::InvalidCli {
                                        tr(
                                            "Lokale CLI nicht verfügbar · Diagnosen prüfen",
                                            "Local CLI unavailable · review diagnostics",
                                        )
                                    } else {
                                        tr(
                                            "Fehler · Diagnosen prüfen",
                                            "Failed · review diagnostics",
                                        )
                                    });
                                let details = serde_json::json!({"message":error.message,"exitCode":error.exit_code,"signal":error.signal,"stderr":error.stderr,"response":error.response});
                                if conversion {
                                    show_files(
                                        &state,
                                        &view,
                                        error.response.as_ref().unwrap_or(&details),
                                        run.as_ref(),
                                        append_results,
                                    );
                                    view.result_tabs.set_current_page(Some(0));
                                }
                                render_response(&view, &details);
                            }
                        }
                    }
                    #[cfg(feature = "ui-self-test")]
                    let closing = closing || crate::self_test::quit_after_job(conversion);
                    if closing {
                        view.window.close();
                    } else if conversion {
                        queue::finished(&state, &view, cancelled);
                    }
                    return glib::ControlFlow::Break;
                }
            }
        }
        glib::ControlFlow::Continue
    });
}

pub(crate) fn source_bridge(bridge: &Bridge, state: &Shared) -> Bridge {
    if let Some(source) = &state.borrow().clipboard_source {
        bridge.clone().with_input(source.binding.clone())
    } else {
        bridge.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pause_marker_is_exclusive_and_removed_after_resume_or_drop() {
        let mut pause = BatchPause::new().unwrap();
        let marker = pause.marker.clone();
        let directory = marker.parent().unwrap().to_path_buf();
        assert!(!marker.exists());
        pause.set_requested(true).unwrap();
        assert!(marker.is_file());
        assert_eq!(
            pause.set_requested(true).unwrap_err().kind(),
            std::io::ErrorKind::AlreadyExists
        );
        pause.set_requested(false).unwrap();
        assert!(!marker.exists());
        pause.set_requested(true).unwrap();
        drop(pause);
        assert!(!directory.exists());
    }
}
