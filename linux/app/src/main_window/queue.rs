use super::{
    jobs::{self, launch_completed},
    widgets::{label, scroll},
};
use crate::{Shared, View, clipboard, model::tr, profiles};
use gtk::{gio, glib, prelude::*};
use pmt_bridge::Bridge;
use serde_json::Value;
use std::{
    cell::{Cell, RefCell},
    collections::VecDeque,
    ffi::{CString, OsString},
    os::unix::ffi::{OsStrExt, OsStringExt},
    path::PathBuf,
    rc::Rc,
    sync::Arc,
};

pub(crate) struct TemporaryDirectory(PathBuf);

impl TemporaryDirectory {
    pub fn new() -> Result<Self, String> {
        let template = std::env::temp_dir()
            .canonicalize()
            .map_err(|error| error.to_string())?
            .join("pmt-job-XXXXXX");
        let mut bytes = CString::new(template.as_os_str().as_bytes())
            .map_err(|error| error.to_string())?
            .into_bytes_with_nul();
        // mkdtemp reserviert den Pfad atomar und lässt nur den Besitzer zugreifen.
        if unsafe { libc::mkdtemp(bytes.as_mut_ptr().cast()) }.is_null() {
            return Err(std::io::Error::last_os_error().to_string());
        }
        bytes.pop();
        Ok(Self(PathBuf::from(OsString::from_vec(bytes))))
    }

    pub fn child(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }

    pub fn json(&self, name: &str, value: &Value) -> Result<PathBuf, String> {
        let bytes = serde_json::to_vec(value).map_err(|error| error.to_string())?;
        self.write_bytes(name, &bytes)
    }

    pub fn write_bytes(&self, name: &str, bytes: &[u8]) -> Result<PathBuf, String> {
        let path = self.0.join(name);
        std::fs::write(&path, bytes).map_err(|error| error.to_string())?;
        Ok(path)
    }
}

impl Drop for TemporaryDirectory {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[derive(Clone)]
pub(super) struct Run {
    pub bridge: Bridge,
    pub sources: Vec<PathBuf>,
    pub clipboard: Option<Arc<clipboard::Source>>,
    pub arguments: Vec<OsString>,
    pub followup_options: Vec<OsString>,
    pub source_bound: bool,
    pub profile: profiles::Selection,
    pub destination: String,
    pub temporary: Option<Rc<TemporaryDirectory>>,
    pub profile_bound: bool,
    pub profile_destination: Option<String>,
}

impl Run {
    pub fn cli_arguments(&self) -> Vec<OsString> {
        let mut args = self.profile.conversion_arguments();
        args.extend(self.arguments.iter().cloned());
        args
    }

    fn set_cli_option(&mut self, values: impl IntoIterator<Item = OsString>) {
        self.arguments.splice(0..0, values);
    }

    fn can_add_files(&self) -> bool {
        self.clipboard.is_none() && !self.source_bound && !self.profile_bound
    }

    fn with_files(mut self, files: Vec<PathBuf>, destination: String) -> Self {
        self.arguments = self.followup_options.clone();
        if !destination.is_empty() {
            self.arguments
                .extend(["--output".into(), destination.clone().into()]);
        }
        self.arguments.push("--".into());
        self.arguments
            .extend(files.iter().map(|path| path.as_os_str().to_owned()));
        self.sources = files;
        self.destination = destination;
        self
    }

    fn effective_destination(&self) -> Option<&str> {
        crate::model::destination_path(&self.destination).or_else(|| {
            self.profile_destination
                .as_deref()
                .and_then(crate::model::destination_path)
        })
    }

    fn summary(&self) -> String {
        if self.clipboard.is_some() {
            return tr("Zwischenablage", "Clipboard").into();
        }
        if let [source] = self.sources.as_slice() {
            return source
                .file_name()
                .unwrap_or(source.as_os_str())
                .to_string_lossy()
                .into_owned();
        }
        format!("{} · {}", tr("Quellen", "Sources"), self.sources.len())
    }
}

pub(crate) struct Queue {
    pending: RefCell<VecDeque<Run>>,
    playing: Cell<bool>,
    active: Cell<bool>,
    has_finished_jobs: Cell<bool>,
    active_run: RefCell<Option<Run>>,
    follow_up: gtk::Button,
    parent: glib::WeakRef<gtk::ApplicationWindow>,
    stack: glib::WeakRef<gtk::Stack>,
    back: gtk::Button,
    list: gtk::ListBox,
    summary: gtk::Label,
    start: gtk::Button,
    pause: gtk::Button,
    show: gtk::Button,
    add: gtk::Button,
    preflight: gtk::Button,
}

impl Queue {
    pub(super) fn build(
        parent: &gtk::ApplicationWindow,
        stack: &gtk::Stack,
        outer: &gtk::Box,
    ) -> Rc<Self> {
        let body = gtk::Box::new(gtk::Orientation::Vertical, 10);
        body.set_margin_top(16);
        body.set_margin_bottom(16);
        body.set_margin_start(16);
        body.set_margin_end(16);
        let heading = gtk::Box::new(gtk::Orientation::Horizontal, 12);
        let title = label(tr("Auftragswarteschlange", "Job queue"));
        title.add_css_class("title-3");
        title.set_hexpand(true);
        let back = gtk::Button::with_label(tr("Zur Umwandlung", "Back to conversion"));
        heading.append(&title);
        heading.append(&back);
        body.append(&heading);
        let summary = label("");
        body.append(&summary);
        let list = gtk::ListBox::new();
        list.set_selection_mode(gtk::SelectionMode::None);
        list.set_show_separators(true);
        body.append(&scroll(&list, 190));
        let follow_up = gtk::Button::with_label(tr("Dateien nachreichen…", "Queue more files…"));
        follow_up.set_halign(gtk::Align::Start);
        follow_up.set_tooltip_text(Some(tr(
            "Fügt Dateien als neuen Auftrag mit den Einstellungen des laufenden Dateiauftrags hinzu.",
            "Queues files as a new job using the settings of the running file job.",
        )));
        body.append(&follow_up);
        let actions = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        let start = gtk::Button::with_label(tr("Warteschlange starten", "Start queue"));
        start.add_css_class("suggested-action");
        let pause = gtk::Button::with_label(tr(
            "Nach diesem Auftrag pausieren",
            "Pause after current job",
        ));
        actions.append(&start);
        actions.append(&pause);
        body.append(&actions);
        // Die Warteschlange bleibt auch auf kleinen Bildschirmen innerhalb
        // des Hauptfensters und braucht keinen eigenen AT-SPI-Fenstereintrag.
        stack.add_named(&body, Some("queue"));
        let add = gtk::Button::with_label(tr("Auftrag vormerken", "Queue current job"));
        add.set_tooltip_text(Some(tr(
            "Übernimmt Quellen, Ziel und Einstellungen für einen späteren Auftrag.",
            "Saves the sources, target and settings for a later job.",
        )));
        let show = gtk::Button::with_label(tr("Warteschlange…", "Queue…"));
        show.set_tooltip_text(Some(tr(
            "Öffnet die Liste der vorgemerkten Aufträge.",
            "Opens the list of queued jobs.",
        )));
        let preflight = gtk::Button::with_label(tr("Stapel prüfen…", "Check batch…"));
        preflight.set_tooltip_text(Some(tr(
            "Zeigt Zielkonflikte und fehlende Werkzeuge vor der Umwandlung eines Ordners oder mehrerer Dateien.",
            "Checks for target conflicts and missing tools before converting a folder or multiple files.",
        )));
        let bar = gtk::FlowBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .min_children_per_line(1)
            .max_children_per_line(3)
            .column_spacing(6)
            .row_spacing(6)
            .build();
        bar.append(&preflight);
        bar.append(&add);
        bar.append(&show);
        outer.append(&bar);
        let queue = Rc::new(Self {
            pending: RefCell::new(VecDeque::new()),
            playing: Cell::new(false),
            active: Cell::new(false),
            has_finished_jobs: Cell::new(false),
            active_run: RefCell::new(None),
            follow_up,
            parent: parent.downgrade(),
            stack: stack.downgrade(),
            back,
            list,
            summary,
            start,
            pause,
            show,
            add,
            preflight,
        });
        queue.set_active_run(None);
        queue.render();
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        keys.connect_key_pressed({
            let queue = Rc::downgrade(&queue);
            move |_, key, _, _| {
                if key == gtk::gdk::Key::Escape
                    && let Some(queue) = queue.upgrade()
                    && queue.back.is_mapped()
                {
                    queue.return_to_conversion();
                    return glib::Propagation::Stop;
                }
                glib::Propagation::Proceed
            }
        });
        parent.add_controller(keys);
        queue
    }

    fn present(&self) {
        if let Some(stack) = self.stack.upgrade() {
            stack.set_visible_child_name("queue");
            self.back.grab_focus();
        }
    }

    fn return_to_conversion(&self) {
        if let Some(stack) = self.stack.upgrade() {
            stack.set_visible_child_name("workspace");
            self.show.grab_focus();
        }
    }

    pub(super) fn connect(self: &Rc<Self>, state: &Shared, view: &View, bridge: &Rc<Bridge>) {
        self.show.connect_clicked({
            let queue = Rc::downgrade(self);
            move |_| {
                if let Some(queue) = queue.upgrade() {
                    queue.present();
                }
            }
        });
        self.back.connect_clicked({
            let queue = Rc::downgrade(self);
            move |_| {
                if let Some(queue) = queue.upgrade() {
                    queue.return_to_conversion();
                }
            }
        });
        self.follow_up.connect_clicked({
            let queue = Rc::downgrade(self);
            move |_| {
                if let Some(queue) = queue.upgrade() {
                    queue.choose_follow_up();
                }
            }
        });
        for (button, examine) in [(&self.add, false), (&self.preflight, true)] {
            let state = state.clone();
            let view = view.clone();
            let bridge = bridge.clone();
            button.connect_clicked(move |_| {
                if state.borrow().is_busy() {
                    return;
                }
                let run = match super::actions::conversion_run(&state, &view, &bridge) {
                    Ok(run) => run,
                    Err(error) => {
                        view.rejection.set_text(&error);
                        return;
                    }
                };
                if examine && matches!(run.sources.as_slice(), [source] if !source.is_dir()) {
                    view.rejection.set_text(tr(
                        "Wähle einen Ordner oder mehrere Dateien für die Stapelprüfung.",
                        "Choose a folder or multiple files for the batch check.",
                    ));
                    return;
                }
                let next_state = state.clone();
                let next_view = view.clone();
                freeze_profile(&state, &view, run, move |run| {
                    if examine {
                        preflight(&next_state, &next_view, run);
                    } else {
                        next_view.queue.pending.borrow_mut().push_back(run);
                        next_view.queue.render();
                        next_view.queue.present();
                    }
                });
            });
        }
        self.start.connect_clicked({
            let state = state.clone();
            let view = view.clone();
            move |_| {
                if !state.borrow().is_busy() {
                    view.queue.playing.set(true);
                    start_next(&state, &view);
                }
            }
        });
        self.pause.connect_clicked({
            let queue = Rc::downgrade(self);
            move |_| {
                if let Some(queue) = queue.upgrade() {
                    queue.playing.set(false);
                    queue.render();
                }
            }
        });
    }

    fn render(self: &Rc<Self>) {
        while let Some(row) = self.list.row_at_index(0) {
            self.list.remove(&row);
        }
        let pending = self.pending.borrow();
        self.show.set_label(&format!(
            "{} · {}",
            tr("Warteschlange", "Queue"),
            pending.len()
        ));
        self.start.set_sensitive(
            !self.playing.get()
                && !self.active.get()
                && self.active_run.borrow().is_none()
                && !pending.is_empty(),
        );
        self.pause
            .set_sensitive(self.playing.get() && self.active.get());
        self.summary.set_text(if self.active.get() {
            if self.playing.get() {
                tr("Ein Auftrag läuft.", "A job is running.")
            } else {
                tr(
                    "Die Warteschlange pausiert nach diesem Auftrag.",
                    "The queue pauses after this job.",
                )
            }
        } else if pending.is_empty() {
            tr("Keine vorgemerkten Aufträge.", "No queued jobs.")
        } else {
            tr(
                "Aufträge können vor dem Start umgeordnet oder entfernt werden.",
                "Reorder or remove jobs before starting.",
            )
        });
        for (index, run) in pending.iter().enumerate() {
            let row = gtk::Box::new(gtk::Orientation::Horizontal, 6);
            row.set_margin_top(4);
            row.set_margin_bottom(4);
            let description = format!(
                "{} · {}",
                run.summary(),
                run.effective_destination()
                    .unwrap_or_else(|| tr("Neben der Quelle", "Beside the source"))
            );
            let name = label(&description);
            name.set_tooltip_text(Some(&description));
            name.set_hexpand(true);
            name.set_lines(2);
            name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            row.append(&name);
            for (icon, help, delta) in [
                ("go-up-symbolic", tr("Nach oben", "Move up"), -1),
                ("go-down-symbolic", tr("Nach unten", "Move down"), 1),
                (
                    "edit-delete-symbolic",
                    tr("Auftrag entfernen", "Remove job"),
                    0,
                ),
            ] {
                let button = gtk::Button::from_icon_name(icon);
                button.set_tooltip_text(Some(help));
                button.update_property(&[gtk::accessible::Property::Label(help)]);
                let target = index.checked_add_signed(delta);
                button.set_sensitive(target.is_some_and(|target| target < pending.len()));
                button.connect_clicked({
                    let queue = Rc::downgrade(self);
                    move |_| {
                        if let Some(queue) = queue.upgrade()
                            && let Some(target) = target
                        {
                            if delta == 0 {
                                queue.pending.borrow_mut().remove(index);
                            } else {
                                queue.pending.borrow_mut().swap(index, target);
                            }
                            queue.render();
                        }
                    }
                });
                row.append(&button);
            }
            self.list.append(&row);
        }
    }

    pub(super) fn set_active_run(&self, run: Option<&Run>) {
        *self.active_run.borrow_mut() = run.cloned();
        self.follow_up
            .set_sensitive(run.is_some_and(Run::can_add_files));
        if run.is_some() {
            self.start.set_sensitive(false);
        }
    }

    fn choose_follow_up(self: &Rc<Self>) {
        let Some(run) = self
            .active_run
            .borrow()
            .as_ref()
            .filter(|run| run.can_add_files())
            .cloned()
        else {
            return;
        };
        let Some(parent) = self.parent.upgrade() else {
            return;
        };
        let queue = self.clone();
        let target_parent = parent.clone();
        let dialog = gtk::FileDialog::builder()
            .title(tr(
                "Dateien für einen weiteren Auftrag wählen",
                "Choose files for another job",
            ))
            .modal(true)
            .build();
        dialog.open_multiple(Some(&parent), None::<&gio::Cancellable>, move |result| {
            let files = match result {
                Ok(files) => files,
                Err(error)
                    if error.matches(gtk::DialogError::Cancelled)
                        || error.matches(gtk::DialogError::Dismissed) =>
                {
                    return;
                }
                Err(error) => {
                    queue.summary.set_text(&error.to_string());
                    return;
                }
            };
            let paths = (0..files.n_items())
                .map(|index| {
                    files
                        .item(index)
                        .and_downcast::<gio::File>()
                        .and_then(|file| file.path())
                })
                .collect::<Option<Vec<_>>>();
            let Some(paths) = paths.filter(|paths| !paths.is_empty()) else {
                queue.summary.set_text(tr(
                    "Wähle mindestens eine lokale Datei.",
                    "Choose at least one local file.",
                ));
                return;
            };
            if run.effective_destination().is_none() {
                queue.push_follow_up(run.with_files(paths, String::new()));
                return;
            }
            let target = gtk::FileDialog::builder()
                .title(tr(
                    "Neues Ziel für den weiteren Auftrag",
                    "New target for the additional job",
                ))
                .initial_name("Markdown-follow-up")
                .modal(true)
                .build();
            target.save(
                Some(&target_parent),
                None::<&gio::Cancellable>,
                move |result| match result {
                    Ok(file) => {
                        let path = file
                            .path()
                            .and_then(|path| path.to_str().map(str::to_owned));
                        if let Some(path) = path {
                            queue.push_follow_up(run.with_files(paths, path));
                        } else {
                            queue.summary.set_text(tr(
                                "Wähle einen lokalen UTF-8-Zielpfad.",
                                "Choose a local UTF-8 target path.",
                            ));
                        }
                    }
                    Err(error)
                        if error.matches(gtk::DialogError::Cancelled)
                            || error.matches(gtk::DialogError::Dismissed) => {}
                    Err(error) => {
                        queue.summary.set_text(&error.to_string());
                    }
                },
            );
        });
    }

    fn push_follow_up(self: &Rc<Self>, run: Run) {
        self.pending.borrow_mut().push_back(run);
        self.render();
        self.summary
            .set_text(tr("Weiterer Auftrag vorgemerkt.", "Additional job queued."));
    }

    pub(super) fn keeps_results(&self) -> bool {
        self.active.get() && self.has_finished_jobs.get()
    }

    pub(super) fn reset_finished_jobs(&self) {
        self.has_finished_jobs.set(false);
    }

    pub(super) fn shutdown(&self) {
        self.set_active_run(None);
        self.playing.set(false);
        self.pending.borrow_mut().clear();
    }

    pub(crate) fn set_draft_sensitive(&self, sensitive: bool) {
        self.add.set_sensitive(sensitive);
        self.preflight.set_sensitive(sensitive);
    }
}

pub(super) fn freeze_profile(
    state: &Shared,
    view: &View,
    mut run: Run,
    ready: impl FnOnce(Run) + 'static,
) {
    let Some(name) = run.profile.name.as_ref() else {
        ready(run);
        return;
    };
    let mut args = vec!["--show-profile".into(), name.into()];
    args.extend(run.profile.store_arguments());
    if run.profile.allow_local {
        args.push("--profile-local".into());
    }
    let job = run.bridge.start_operation(args);
    let next_state = state.clone();
    let next_view = view.clone();
    launch_completed(
        state,
        view,
        job,
        false,
        Some(Box::new(move |value| {
            let result = (|| {
                let profile = value
                    .get("profile")
                    .ok_or_else(|| tr("Profildaten fehlen.", "Profile data missing.").to_owned())?;
                run.profile_bound = profile.get("documentBinding").is_some_and(Value::is_object)
                    && !run.profile.discard_bound_selection;
                run.profile_destination = if run.profile.allow_local {
                    profile["localTargets"]["outputDirectory"]
                        .as_str()
                        .map(str::to_owned)
                } else {
                    None
                };
                let temporary = Rc::new(TemporaryDirectory::new()?);
                let encoded = temporary.json("profile.json", profile)?;
                let store = temporary.0.join("profiles");
                let mut args = vec![
                    "--import-profile".into(),
                    encoded.into_os_string(),
                    "--profiles-directory".into(),
                    store.as_os_str().to_owned(),
                ];
                if run.profile.allow_local {
                    args.push("--profile-local".into());
                }
                run.profile.directory = Some(store);
                run.temporary = Some(temporary);
                Ok::<_, String>(args)
            })();
            let args = match result {
                Ok(args) => args,
                Err(error) => {
                    next_view.rejection.set_text(&error);
                    return;
                }
            };
            let job = run.bridge.start_operation(args);
            launch_completed(
                &next_state,
                &next_view,
                job,
                false,
                Some(Box::new(move |_| ready(run))),
            );
        })),
    );
}

fn start_next(state: &Shared, view: &View) {
    if !view.queue.playing.get()
        || view.queue.active.get()
        || state.borrow().closing
        || state.borrow().is_busy()
    {
        return;
    }
    let run = view.queue.pending.borrow_mut().pop_front();
    view.queue.playing.set(run.is_some());
    if run.is_none() {
        view.queue.reset_finished_jobs();
    }
    view.queue.active.set(run.is_some());
    view.queue.render();
    if let Some(run) = run {
        jobs::launch_conversion(state, view, run);
    }
}

pub(super) fn finished(state: &Shared, view: &View, pause: bool) {
    view.queue.set_active_run(None);
    if !view.queue.active.replace(false) {
        view.queue.render();
        return;
    }
    view.queue.has_finished_jobs.set(true);
    if pause {
        view.queue.playing.set(false);
    }
    view.queue.render();
    // Noch im Abschluss-Callback starten, bevor eine andere Aktion die
    // freigegebenen Bedienelemente verwenden kann.
    start_next(state, view);
}

fn preflight(state: &Shared, view: &View, run: Run) {
    let mut args = run.cli_arguments();
    args.insert(0, "--plan".into());
    let job = run.bridge.start_operation(args);
    let next_state = state.clone();
    let next_view = view.clone();
    launch_completed(
        state,
        view,
        job,
        false,
        Some(Box::new(move |response| {
            show_plan(&next_state, &next_view, run, response);
        })),
    );
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PlanConflict {
    Clear,
    Alternative,
    Blocked,
}

impl PlanConflict {
    fn from_entry(entry: &Value) -> Self {
        if entry["conflict"].as_bool() != Some(true) {
            Self::Clear
        } else if entry["suggestedOutputDirectory"]
            .as_str()
            .is_some_and(|path| !path.is_empty())
        {
            Self::Alternative
        } else {
            Self::Blocked
        }
    }
}

fn cannot_rename() -> &'static str {
    tr(
        "Mindestens ein gewähltes Ziel kann nicht umbenannt werden. Lasse den betreffenden Eintrag aus oder wähle ein anderes Ziel.",
        "At least one selected target cannot be renamed. Skip that entry or choose another target.",
    )
}

fn show_plan(state: &Shared, view: &View, run: Run, response: &Value) {
    let Some(entries) = response["results"].as_array() else {
        return;
    };
    let window = gtk::Window::builder()
        .title(tr(
            "Stapel vor der Umwandlung prüfen",
            "Review batch before converting",
        ))
        .transient_for(&view.window)
        .application(&view.window.application().expect("application window"))
        .modal(true)
        .default_width(760)
        .default_height(510)
        .build();
    let outer = gtk::Box::new(gtk::Orientation::Vertical, 10);
    outer.set_margin_top(16);
    outer.set_margin_bottom(16);
    outer.set_margin_start(16);
    outer.set_margin_end(16);
    let rows = gtk::Box::new(gtk::Orientation::Vertical, 8);
    let mut choices = Vec::new();
    for entry in entries {
        let Some(input) = entry["enumeratedInput"]
            .as_str()
            .or_else(|| entry["input"].as_str())
        else {
            continue;
        };
        let row = gtk::Box::new(gtk::Orientation::Vertical, 3);
        let item = gtk::CheckButton::with_label(input);
        item.set_tooltip_text(Some(input));
        if let Some(label) = item.last_child().and_downcast::<gtk::Label>() {
            label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        }
        let missing: Vec<_> = entry["missingTools"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect();
        let conflict = PlanConflict::from_entry(entry);
        let format = entry["format"]
            .as_str()
            .filter(|format| *format != "unknown");
        item.set_active(missing.is_empty() && conflict == PlanConflict::Clear && format.is_some());
        row.append(&item);
        for (prefix, text) in [
            (
                tr("Format", "Format"),
                format
                    .map(str::to_uppercase)
                    .unwrap_or_else(|| tr("Unbekannt", "Unknown").into()),
            ),
            (
                tr("Ausgabe", "Output"),
                entry["outputDirectory"].as_str().unwrap_or_default().into(),
            ),
            (
                tr("Fehlende Werkzeuge", "Missing tools"),
                missing.join(", "),
            ),
            (
                tr("Vorgeschlagener Name", "Suggested name"),
                entry["suggestedOutputDirectory"]
                    .as_str()
                    .unwrap_or_default()
                    .into(),
            ),
        ] {
            let text: String = text;
            if !text.is_empty() {
                let note = label(&format!("{prefix} · {text}"));
                note.set_margin_start(28);
                note.add_css_class("dim-label");
                row.append(&note);
            }
        }
        if conflict == PlanConflict::Blocked {
            let note = label(tr(
                "Für dieses Ziel gibt es keinen freien Ersatznamen.",
                "This target has no available alternative name.",
            ));
            note.set_margin_start(28);
            note.add_css_class("warning");
            row.append(&note);
        }
        rows.append(&row);
        choices.push((
            entry["inputID"].as_str().unwrap_or_default().to_owned(),
            item,
            conflict,
        ));
    }
    outer.append(&scroll(&rows, 235));
    let rename = gtk::CheckButton::with_label(tr(
        "Bei belegtem Ziel einen freien Namen wählen",
        "Use an available name for conflicting output",
    ));
    rename.set_visible(
        choices
            .iter()
            .any(|(_, _, conflict)| *conflict == PlanConflict::Alternative),
    );
    rename.set_sensitive(false);
    outer.append(&rename);
    let status = label("");
    status.add_css_class("warning");
    outer.append(&status);
    let choices = Rc::new(choices);
    for (_, item, _) in choices.iter() {
        let choices = Rc::downgrade(&choices);
        let rename = rename.clone();
        let status = status.clone();
        item.connect_toggled(move |_| {
            let Some(choices) = choices.upgrade() else {
                return;
            };
            let (blocked, alternative) =
                choices.iter().filter(|(_, item, _)| item.is_active()).fold(
                    (false, false),
                    |(blocked, alternative), (_, _, conflict)| {
                        (
                            blocked || *conflict == PlanConflict::Blocked,
                            alternative || *conflict == PlanConflict::Alternative,
                        )
                    },
                );
            rename.set_sensitive(alternative && !blocked);
            if !rename.is_sensitive() {
                rename.set_active(false);
            }
            status.set_text(if blocked { cannot_rename() } else { "" });
        });
    }
    let action = gtk::Button::with_label(tr(
        "Ausgewählte Quellen umwandeln",
        "Convert selected sources",
    ));
    action.set_halign(gtk::Align::End);
    action.add_css_class("suggested-action");
    outer.append(&action);
    let run = RefCell::new(Some(run));
    let state = state.clone();
    let view = view.clone();
    let window_weak = window.downgrade();
    action.connect_clicked(move |_| {
        let checked = choices.iter().filter(|(_, item, _)| item.is_active()).collect::<Vec<_>>();
        if checked.is_empty() {
            status.set_text(tr("Wähle mindestens eine Quelle.", "Select at least one source."));
            return;
        }
        if checked.iter().any(|(_, _, conflict)| *conflict == PlanConflict::Blocked) {
            status.set_text(cannot_rename());
            return;
        }
        if checked.iter().any(|(_, _, conflict)| *conflict == PlanConflict::Alternative)
            && !rename.is_active()
        {
            status.set_text(tr(
                "Wähle bei Konflikten einen freien Namen oder überspringe die betreffenden Quellen.",
                "Choose available output names or skip sources with conflicts.",
            ));
            return;
        }
        let Some(mut pending) = run.borrow_mut().take() else { return };
        let update = (|| {
            if pending.temporary.is_none() {
                pending.temporary = Some(Rc::new(TemporaryDirectory::new()?));
            }
            let temporary = pending.temporary.as_ref().expect("temporary directory");
            let ids: Vec<_> = checked.iter().map(|(id, _, _)| id.as_str()).collect();
            let selection = serialize_plan_selection(&ids)?;
            let path = temporary.write_bytes("retry.json", &selection)?;
            pending.set_cli_option(["--retry-inputs".into(), path.into_os_string()]);
            if rename.is_active() {
                pending.set_cli_option(["--rename-conflicts".into()]);
            }
            Ok::<_, String>(())
        })();
        if let Err(error) = update {
            status.set_text(&error);
            *run.borrow_mut() = Some(pending);
            return;
        }
        if let Some(window) = window_weak.upgrade() {
            window.close();
        }
        jobs::launch_conversion(&state, &view, pending);
    });
    window.set_child(Some(&outer));
    window.present();
}

const MAX_PLAN_SELECTION_BYTES: usize = 16 * 1024 * 1024;

fn serialize_plan_selection(ids: &[&str]) -> Result<Vec<u8>, String> {
    if ids.is_empty()
        || ids
            .iter()
            .any(|id| id.len() != 64 || !id.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return Err(tr(
            "Ungültige oder zu große Auswahl.",
            "Invalid or oversized selection.",
        )
        .into());
    }
    let bytes = serde_json::to_vec(&serde_json::json!({ "inputIDs": ids }))
        .map_err(|error| error.to_string())?;
    if bytes.len() > MAX_PLAN_SELECTION_BYTES {
        return Err(tr(
            "Ungültige oder zu große Auswahl.",
            "Invalid or oversized selection.",
        )
        .into());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_conflict_with_a_supplied_alternative_can_be_renamed() {
        for entry in [
            serde_json::json!({"conflict": true}),
            serde_json::json!({
                "conflict": true, "suggestedOutputDirectory": ""
            }),
        ] {
            assert!(PlanConflict::from_entry(&entry) == PlanConflict::Blocked);
        }
        assert!(
            PlanConflict::from_entry(&serde_json::json!({
                "conflict": true, "suggestedOutputDirectory": "/tmp/output-2"
            })) == PlanConflict::Alternative
        );
        assert!(
            PlanConflict::from_entry(&serde_json::json!({"conflict": false}))
                == PlanConflict::Clear
        );
    }

    #[test]
    fn follow_up_clones_frozen_settings_without_the_running_sources_or_target() {
        let running = Run {
            bridge: Bridge::new("/unused/test-cli"),
            sources: vec!["/tmp/original.pdf".into()],
            clipboard: None,
            arguments: [
                "--pdf-ocr",
                "always",
                "--output",
                "/tmp/running",
                "--",
                "/tmp/original.pdf",
            ]
            .into_iter()
            .map(OsString::from)
            .collect(),
            followup_options: vec!["--pdf-ocr".into(), "always".into()],
            source_bound: false,
            profile: profiles::Selection::default(),
            destination: "/tmp/running".into(),
            temporary: None,
            profile_bound: false,
            profile_destination: None,
        };
        assert!(running.can_add_files());
        let next = running
            .clone()
            .with_files(vec!["/tmp/next.pdf".into()], "/tmp/another".into());
        assert_eq!(
            next.cli_arguments(),
            [
                "--pdf-ocr",
                "always",
                "--output",
                "/tmp/another",
                "--",
                "/tmp/next.pdf"
            ]
        );
        assert_eq!(running.sources, [PathBuf::from("/tmp/original.pdf")]);
        assert_eq!(running.destination, "/tmp/running");
        let bound = Run {
            source_bound: true,
            ..running
        };
        assert!(!bound.can_add_files());
    }

    #[test]
    fn plan_selection_enforces_exact_cli_byte_limit() {
        let valid_id = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        assert!(serialize_plan_selection(&[]).is_err());
        assert!(serialize_plan_selection(&["short"]).is_err());
        assert!(
            serialize_plan_selection(&[
                "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
            ])
            .is_err()
        );

        // 14 + 67 * 250_406 = 16_777_216 Bytes (exakte 16-MiB-Lesegrenze der CLI).
        let at_limit = vec![valid_id; 250_406];
        let encoded = serialize_plan_selection(&at_limit).expect("250_406 IDs fit in 16 MiB");
        assert_eq!(encoded.len(), MAX_PLAN_SELECTION_BYTES);

        let over_limit = vec![valid_id; 250_407];
        assert!(serialize_plan_selection(&over_limit).is_err());
    }
}
