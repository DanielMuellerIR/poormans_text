use super::{
    document::{self, MAX_QUERY_BYTES, SECTION_BYTES, Search, Section},
    label, scroll, text_view,
};
use crate::{
    Shared,
    model::{OutputFile, german, tr},
    read_output::{self, Snapshot},
};
use gtk::{glib, prelude::*};
use std::{
    cell::RefCell,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

const MAX_OUTPUT_BYTES: u64 = 1024 * 1024 * 1024;

#[derive(Clone)]
pub(super) struct Preview {
    pub page: gtk::Box,
    pub text: gtk::TextView,
    section_back: gtk::Button,
    section_next: gtk::Button,
    position: gtk::Label,
    search: gtk::SearchEntry,
    find: gtk::Button,
    hit_back: gtk::Button,
    hit_next: gtk::Button,
    matches: gtk::Label,
    state: Rc<RefCell<State>>,
}

#[derive(Default)]
struct State {
    current: Option<Loaded>,
    pending: Option<Arc<AtomicBool>>,
}

struct Loaded {
    document: Arc<Snapshot>,
    section: Section,
    search: Option<Search>,
}

#[derive(Clone, Copy)]
enum Action {
    Previous,
    Next,
    Search,
    PreviousMatch,
    NextMatch,
}

impl Preview {
    pub fn new() -> Self {
        let page = gtk::Box::new(gtk::Orientation::Vertical, 6);
        let text = text_view();
        let section_back = arrow(
            "go-previous-symbolic",
            tr("Vorheriger Abschnitt", "Previous section"),
        );
        let section_next = arrow("go-next-symbolic", tr("Nächster Abschnitt", "Next section"));
        let position = label("");
        position.set_hexpand(true);
        let nav = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        nav.append(&section_back);
        nav.append(&section_next);
        nav.append(&position);
        nav.set_visible(false);
        position.connect_label_notify({
            let nav = nav.downgrade();
            move |label| {
                if let Some(nav) = nav.upgrade() {
                    nav.set_visible(!label.label().is_empty());
                }
            }
        });

        let search = gtk::SearchEntry::builder()
            .placeholder_text(tr("In Markdown suchen", "Find in Markdown"))
            .hexpand(true)
            .build();
        search.set_tooltip_text(Some(tr(
            "Durchsucht die gesamte Datei und beachtet Groß- und Kleinschreibung.",
            "Searches the entire file and matches case.",
        )));
        search.update_property(&[gtk::accessible::Property::Label(tr(
            "In Markdown suchen",
            "Find in Markdown",
        ))]);
        let find = gtk::Button::with_label(tr("Suchen", "Find"));
        let hit_back = arrow("go-up-symbolic", tr("Vorheriger Treffer", "Previous match"));
        let hit_next = arrow("go-down-symbolic", tr("Nächster Treffer", "Next match"));
        let find_row = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        find_row.append(&search);
        find_row.append(&find);
        find_row.append(&hit_back);
        find_row.append(&hit_next);
        let matches = label("");
        matches.set_visible(false);
        matches.connect_label_notify(|label| label.set_visible(!label.label().is_empty()));
        page.append(&nav);
        page.append(&find_row);
        page.append(&matches);
        page.append(&scroll(&text, 80));
        let preview = Self {
            page,
            text,
            section_back,
            section_next,
            position,
            search,
            find,
            hit_back,
            hit_next,
            matches,
            state: Rc::new(RefCell::new(State::default())),
        };
        preview.sync_controls();
        preview
    }

    pub fn connect(&self, app: &Shared) {
        for (button, action) in [
            (&self.section_back, Action::Previous),
            (&self.section_next, Action::Next),
            (&self.find, Action::Search),
            (&self.hit_back, Action::PreviousMatch),
            (&self.hit_next, Action::NextMatch),
        ] {
            let this = self.clone();
            let app = app.clone();
            button.connect_clicked(move |_| this.navigate(&app, action));
        }
        let this = self.clone();
        let app = app.clone();
        self.search
            .connect_activate(move |_| this.navigate(&app, Action::Search));
        let this = self.clone();
        self.search.connect_changed(move |_| this.sync_controls());
    }

    pub fn select(&self, app: &Shared, file: Option<OutputFile>) {
        self.cancel();
        self.state.borrow_mut().current = None;
        self.search.set_text("");
        self.text.buffer().set_text("");
        self.position.set_text("");
        self.matches.set_text("");
        self.sync_controls();
        if let Some(file) = file {
            self.start(
                app,
                tr("Vorschau wird gelesen…", "Reading preview…"),
                move |cancel| {
                    let snapshot = read_output::read(&file, MAX_OUTPUT_BYTES, false, cancel)?;
                    load(Arc::new(snapshot), 0, None, cancel)
                },
            );
        }
    }

    pub fn cancel(&self) {
        if let Some(cancel) = self.state.borrow_mut().pending.take() {
            cancel.store(true, Ordering::Release);
        }
    }

    fn navigate(&self, app: &Shared, action: Action) {
        if app.borrow().is_busy() {
            return;
        }
        let query = self.search.text().to_string();
        if matches!(action, Action::Search) && query.len() > MAX_QUERY_BYTES {
            self.matches.set_text(tr(
                "Der Suchtext ist zu lang.",
                "The search query is too long.",
            ));
            return;
        }
        let (document, page, search) = {
            let state = self.state.borrow();
            let Some(current) = &state.current else {
                return;
            };
            (
                current.document.clone(),
                current.section.index,
                current.search.clone(),
            )
        };
        let activity = match action {
            Action::Search | Action::NextMatch | Action::PreviousMatch => {
                tr("Datei wird durchsucht…", "Searching the file…")
            }
            _ => tr("Abschnitt wird gelesen…", "Reading section…"),
        };
        self.start(app, activity, move |cancel| {
            let (page, search) = match action {
                Action::Previous => (page.saturating_sub(1), search),
                Action::Next => (page + 1, search),
                Action::Search if query.is_empty() => (page, None),
                Action::Search => {
                    let found = document::find(&document, query, 0, cancel)?;
                    (
                        found.hit().map_or(page, |hit| hit / SECTION_BYTES),
                        Some(found),
                    )
                }
                Action::PreviousMatch | Action::NextMatch => {
                    let Some(search) = search.filter(|search| search.query == query) else {
                        return load(document, page, None, cancel);
                    };
                    let selected = match action {
                        Action::PreviousMatch => search.selected.saturating_sub(1),
                        _ => (search.selected + 1).min(search.total.saturating_sub(1)),
                    };
                    let found = if let Some(found) = search.at(selected) {
                        found
                    } else {
                        document::find(&document, query, selected, cancel)?
                    };
                    (
                        found.hit().map_or(page, |hit| hit / SECTION_BYTES),
                        Some(found),
                    )
                }
            };
            load(document, page, search, cancel)
        });
    }

    fn start(
        &self,
        app: &Shared,
        activity: &str,
        operation: impl FnOnce(&AtomicBool) -> Result<Loaded, String> + Send + 'static,
    ) {
        self.cancel();
        let generation = app.borrow().generation;
        let cancel = Arc::new(AtomicBool::new(false));
        self.state.borrow_mut().pending = Some(cancel.clone());
        self.position.set_text(activity);
        self.sync_controls();
        let worker_cancel = cancel.clone();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send(operation(&worker_cancel));
        });
        let app = app.clone();
        let this = self.clone();
        glib::timeout_add_local(Duration::from_millis(30), move || {
            if cancel.load(Ordering::Acquire) {
                return glib::ControlFlow::Break;
            }
            let obsolete = {
                let state = app.borrow();
                state.closing || state.generation != generation
            };
            if obsolete {
                this.cancel();
                this.position
                    .set_text(tr("Lesen unterbrochen", "Reading interrupted"));
                this.sync_controls();
                return glib::ControlFlow::Break;
            }
            let result = match rx.try_recv() {
                Ok(result) => result.and_then(|loaded| {
                    read_output::revalidate(&loaded.document)?;
                    Ok(loaded)
                }),
                Err(std::sync::mpsc::TryRecvError::Empty) => return glib::ControlFlow::Continue,
                Err(_) => Err(tr("Lesen fehlgeschlagen.", "Reading failed.").into()),
            };
            this.state.borrow_mut().pending = None;
            match result {
                Ok(loaded) => this.render(loaded),
                Err(message) => {
                    this.state.borrow_mut().current = None;
                    this.position.set_text("");
                    this.matches.set_text("");
                    this.text.buffer().set_text(&message);
                }
            }
            this.sync_controls();
            glib::ControlFlow::Break
        });
    }

    fn render(&self, loaded: Loaded) {
        let Section {
            text, index, count, ..
        } = &loaded.section;
        let number = index + 1;
        let position = if *count <= 1 {
            String::new()
        } else if german() {
            format!("Abschnitt {number} von {count}")
        } else {
            format!("Section {number} of {count}")
        };
        self.position.set_text(&position);
        let buffer = self.text.buffer();
        buffer.set_text(text);
        if let Some(search) = &loaded.search {
            let selected = search.selected + 1;
            let total = search.total;
            self.matches.set_text(&if total == 0 {
                tr("Keine Treffer", "No matches").to_owned()
            } else if german() {
                format!("Treffer {selected} von {total} in der gesamten Datei")
            } else {
                format!("Match {selected} of {total} in the entire file")
            });
            if let Some(selection) = loaded.section.match_offsets(search) {
                let mut from = buffer.iter_at_offset(selection.start);
                let to = buffer.iter_at_offset(selection.end);
                buffer.select_range(&from, &to);
                self.text.scroll_to_iter(&mut from, 0.1, false, 0.0, 0.0);
            }
        } else {
            self.matches.set_text("");
        }
        self.state.borrow_mut().current = Some(loaded);
    }

    fn sync_controls(&self) {
        let state = self.state.borrow();
        let ready = state.pending.is_none() && state.current.is_some();
        let section = state.current.as_ref().map(|loaded| &loaded.section);
        let search = state
            .current
            .as_ref()
            .and_then(|loaded| loaded.search.as_ref());
        let search_text = self.search.text();
        let selected = search.filter(|search| search.query == search_text.as_str());
        self.section_back
            .set_sensitive(ready && section.is_some_and(|p| p.index > 0));
        self.section_next
            .set_sensitive(ready && section.is_some_and(|p| p.index + 1 < p.count));
        self.search.set_sensitive(state.current.is_some());
        self.find
            .set_sensitive(ready && (search.is_some() || !search_text.is_empty()));
        self.hit_back
            .set_sensitive(ready && selected.is_some_and(|s| s.selected > 0));
        self.hit_next
            .set_sensitive(ready && selected.is_some_and(|s| s.selected + 1 < s.total));
    }
}

fn load(
    document: Arc<Snapshot>,
    page: u64,
    search: Option<Search>,
    cancel: &AtomicBool,
) -> Result<Loaded, String> {
    let section = match &search {
        Some(search) => document::section_for_search(&document, page, search, cancel)?,
        None => document::section(&document, page, cancel)?,
    };
    Ok(Loaded {
        document,
        section,
        search,
    })
}

fn arrow(icon: &str, description: &str) -> gtk::Button {
    let button = gtk::Button::from_icon_name(icon);
    button.set_tooltip_text(Some(description));
    button.update_property(&[gtk::accessible::Property::Label(description)]);
    button
}
