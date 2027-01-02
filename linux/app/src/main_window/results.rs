mod document;
mod preview;

use super::queue::Run;
use super::widgets::{bounded_dropdown, label, scroll, text_view};
use crate::{
    Shared, View, clipboard_ui, comparison,
    model::{self, OutputFile, tr},
    read_output,
};
use gtk::{gio, glib, prelude::*};
use serde_json::Value;
use std::{
    cell::RefCell, collections::HashMap, path::PathBuf, rc::Rc, sync::atomic::Ordering,
    time::Duration,
};

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Status {
    Error,
    Warning,
    Ok,
}

impl Status {
    fn label(self) -> &'static str {
        match self {
            Self::Ok => tr("Erstellt", "Created"),
            Self::Warning => tr("Hinweise", "Warnings"),
            Self::Error => tr("Fehler", "Failed"),
        }
    }

    fn icon(self) -> &'static str {
        match self {
            Self::Ok => "emblem-ok-symbolic",
            Self::Warning => "dialog-warning-symbolic",
            Self::Error => "dialog-error-symbolic",
        }
    }
}

#[derive(Clone)]
struct Entry {
    name: String,
    path: String,
    kind: String,
    bytes: Option<u64>,
    status: Status,
    summary: String,
    outputs: Vec<usize>,
    recovery: Option<String>,
}

impl Entry {
    fn from_response(
        value: &Value,
        fallback: Option<&PathBuf>,
        indices: &HashMap<PathBuf, usize>,
    ) -> Self {
        let path = value
            .get("input")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .or_else(|| fallback.map(|path| path.to_string_lossy().into_owned()))
            .unwrap_or_default();
        let name = std::path::Path::new(&path)
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .filter(|_| !path.starts_with("/dev/pmt-input/"))
            .unwrap_or_else(|| tr("Konvertierung", "Conversion").to_owned());
        let kind = std::path::Path::new(&path)
            .extension()
            .map(|ext| ext.to_string_lossy().to_uppercase())
            .unwrap_or_default();
        let status = if value.get("ok").and_then(Value::as_bool) != Some(true) {
            Status::Error
        } else if ["warnings", "diagnostics"].iter().any(|key| {
            value
                .get(key)
                .and_then(Value::as_array)
                .is_some_and(|items| !items.is_empty())
        }) {
            Status::Warning
        } else {
            Status::Ok
        };
        let outputs = model::outputs(value)
            .iter()
            .filter_map(|file| indices.get(&file.path).copied())
            .collect();
        let bytes = value
            .get("outputFiles")
            .and_then(Value::as_array)
            .filter(|files| !files.is_empty())
            .and_then(|files| {
                files.iter().try_fold(0_u64, |total, file| {
                    total.checked_add(file.get("byteCount")?.as_u64()?)
                })
            });
        let summary = if status == Status::Error {
            ["displayError", "error", "message"]
                .iter()
                .find_map(|key| value.get(key).and_then(Value::as_str))
                .unwrap_or(tr(
                    "Die Konvertierung ist fehlgeschlagen.",
                    "Conversion failed.",
                ))
                .to_owned()
        } else {
            let notes = value
                .get("warnings")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join("\n");
            let destination = value
                .get("outputDirectory")
                .and_then(Value::as_str)
                .unwrap_or_default();
            if notes.is_empty() {
                destination.to_owned()
            } else {
                format!("{notes}\n{destination}")
            }
        };
        let recovery = value
            .get("recovery")
            .and_then(Value::as_str)
            .map(str::to_owned);
        Self {
            name,
            path,
            kind,
            bytes,
            status,
            summary,
            outputs,
            recovery,
        }
    }
}

fn display_size(bytes: u64) -> String {
    if bytes >= 1_048_576 {
        format!("{:.1} MiB", bytes as f64 / 1_048_576.0)
    } else if bytes >= 1024 {
        format!("{:.1} KiB", bytes as f64 / 1024.0)
    } else {
        format!("{bytes} B")
    }
}

#[derive(Clone)]
pub(crate) struct Browser {
    entries: gio::ListStore,
    preview: preview::Preview,
    tools: gtk::Box,
    selection: gtk::MultiSelection,
    list: gtk::ListView,
    title: gtk::Label,
    detail: gtk::Label,
    recovery: gtk::Button,
    copy_paths: gtk::Button,
    pub(crate) selected_outputs: Rc<RefCell<Vec<usize>>>,
}

pub(super) struct Results {
    pub tabs: gtk::Notebook,
    pub preview: gtk::TextView,
    pub diagnostics: gtk::TextView,
    pub details: gtk::TextView,
    pub files: gtk::DropDown,
    pub browser: Browser,
    pub open: gtk::Button,
    pub copy: gtk::Button,
    pub compare: gtk::Button,
}

pub(super) fn build(outer: &gtk::Box) -> Results {
    let title = label(tr("Ergebnisse", "Results"));
    title.add_css_class("title-3");
    let heading = gtk::Box::new(gtk::Orientation::Horizontal, 12);
    title.set_hexpand(true);
    heading.append(&title);

    let tools = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    let search = gtk::SearchEntry::builder()
        .placeholder_text(tr("Ergebnisse suchen", "Search results"))
        .hexpand(true)
        .build();
    search.update_property(&[gtk::accessible::Property::Label(tr(
        "Ergebnisse suchen",
        "Search results",
    ))]);
    let filter = gtk::DropDown::from_strings(&[
        tr("Alle", "All"),
        tr("Erstellt", "Created"),
        tr("Hinweise", "Warnings"),
        tr("Fehler", "Failed"),
    ]);
    filter.set_tooltip_text(Some(tr("Nach Ergebnis filtern", "Filter by result status")));
    let ordering = gtk::DropDown::from_strings(&[
        tr("Name", "Name"),
        tr("Status", "Status"),
        tr("Dateityp", "File type"),
        tr("Ausgabegröße", "Output size"),
    ]);
    ordering.set_tooltip_text(Some(tr("Ergebnisse sortieren", "Sort results")));
    tools.append(&search);
    tools.append(&filter);
    tools.append(&ordering);
    heading.append(&tools);
    outer.append(&heading);

    let entries = gio::ListStore::new::<glib::BoxedAnyObject>();
    let predicate = gtk::CustomFilter::new({
        let search = search.clone();
        let filter = filter.clone();
        move |item| {
            let Ok(item) = item.clone().downcast::<glib::BoxedAnyObject>() else {
                return false;
            };
            let entry = item.borrow::<Entry>();
            let status = [
                None,
                Some(Status::Ok),
                Some(Status::Warning),
                Some(Status::Error),
            ]
            .get(filter.selected() as usize)
            .copied()
            .flatten();
            let query = search.text().to_lowercase();
            status.is_none_or(|status| status == entry.status)
                && (query.is_empty()
                    || entry.path.to_lowercase().contains(&query)
                    || entry.name.to_lowercase().contains(&query))
        }
    });
    let sorter = gtk::CustomSorter::new({
        let ordering = ordering.clone();
        move |left, right| {
            let left = left
                .downcast_ref::<glib::BoxedAnyObject>()
                .expect("result row");
            let right = right
                .downcast_ref::<glib::BoxedAnyObject>()
                .expect("result row");
            let left = left.borrow::<Entry>();
            let right = right.borrow::<Entry>();
            let primary = match ordering.selected() {
                1 => left.status.cmp(&right.status),
                2 => left.kind.cmp(&right.kind),
                3 => right.bytes.cmp(&left.bytes),
                _ => std::cmp::Ordering::Equal,
            };
            primary
                .then_with(|| left.name.to_lowercase().cmp(&right.name.to_lowercase()))
                .then_with(|| left.path.cmp(&right.path))
                .into()
        }
    });
    search.connect_search_changed({
        let predicate = predicate.clone();
        move |_| predicate.changed(gtk::FilterChange::Different)
    });
    filter.connect_selected_notify({
        let predicate = predicate.clone();
        move |_| predicate.changed(gtk::FilterChange::Different)
    });
    ordering.connect_selected_notify({
        let sorter = sorter.clone();
        move |_| sorter.changed(gtk::SorterChange::Different)
    });
    let filtered = gtk::FilterListModel::new(Some(entries.clone()), Some(predicate));
    let sorted = gtk::SortListModel::new(Some(filtered), Some(sorter));
    let selection = gtk::MultiSelection::new(Some(sorted));
    let list = gtk::ListView::new(Some(selection.clone()), Some(row_factory()));
    list.set_show_separators(true);
    list.set_tooltip_text(Some(tr(
        "Mit Strg einzelne Zeilen ergänzen oder mit Umschalt einen Bereich wählen.",
        "Use Ctrl to add rows to the selection or Shift to select a range.",
    )));
    list.add_css_class("card");
    let list_scroll = scroll(&list, 144);
    list_scroll.set_min_content_width(225);

    let result_tabs = gtk::Notebook::new();
    let preview = preview::Preview::new();
    let diagnostics = text_view();
    result_tabs.append_page(
        &preview.page,
        Some(&gtk::Label::new(Some(tr(
            "Markdown-Vorschau",
            "Markdown preview",
        )))),
    );
    let diagnostic_page = gtk::Box::new(gtk::Orientation::Vertical, 8);
    diagnostic_page.append(&scroll(&diagnostics, 85));
    let details = text_view();
    let details_expander = gtk::Expander::builder()
        .label(tr("Technische Details (JSON)", "Technical details (JSON)"))
        .build();
    details_expander.set_child(Some(&scroll(&details, 85)));
    diagnostic_page.append(&details_expander);
    result_tabs.append_page(
        &diagnostic_page,
        Some(&gtk::Label::new(Some(tr("Diagnosen", "Diagnostics")))),
    );
    let split = gtk::Paned::builder()
        .orientation(gtk::Orientation::Horizontal)
        .start_child(&list_scroll)
        .end_child(&result_tabs)
        .position(305)
        .resize_start_child(false)
        .shrink_start_child(false)
        .shrink_end_child(false)
        .wide_handle(true)
        .vexpand(true)
        .build();
    outer.append(&split);
    let detail = label(tr(
        "Hier erscheinen die Ergebnisse der Umwandlung.",
        "Conversion results appear here.",
    ));
    detail.set_lines(2);
    detail.set_ellipsize(gtk::pango::EllipsizeMode::End);
    detail.add_css_class("dim-label");
    outer.append(&detail);

    let result_actions = gtk::FlowBox::builder()
        .selection_mode(gtk::SelectionMode::None)
        .min_children_per_line(1)
        .max_children_per_line(6)
        .column_spacing(6)
        .row_spacing(6)
        .build();
    let files = gtk::DropDown::from_strings(&[]);
    files.set_tooltip_text(Some(tr(
        "Wählt Markdown oder eine weitere Ausgabedatei aus dem markierten Ergebnis.",
        "Selects Markdown or another output file from the selected result.",
    )));
    files.set_visible(false);
    files.set_enable_search(true);
    bounded_dropdown(&files);
    let open = gtk::Button::with_label(tr("Datei öffnen", "Open file"));
    open.set_sensitive(false);
    let copy = gtk::Button::with_label(tr("Markdown kopieren", "Copy Markdown"));
    copy.set_tooltip_text(Some(tr(
        "Kopiert die gesamte ausgewählte Markdown-Datei in die Zwischenablage.",
        "Copies the entire selected Markdown file to the clipboard.",
    )));
    copy.set_sensitive(false);
    let compare = gtk::Button::with_label(tr("Quellvergleich…", "Compare source…"));
    compare.set_tooltip_text(Some(tr(
        "Öffnet die ausgewählte Markdown-Ausgabe neben ihrer Quelle.",
        "Opens the selected Markdown output beside its source.",
    )));
    compare.set_sensitive(false);
    let recovery = gtk::Button::new();
    recovery.set_visible(false);
    let copy_paths = gtk::Button::with_label(tr("Quellpfade kopieren", "Copy source paths"));
    copy_paths.set_visible(false);
    let wide_preview = gtk::ToggleButton::with_label(tr("Breite Vorschau", "Wide preview"));
    wide_preview.set_tooltip_text(Some(tr(
        "Blendet die Liste für eine breite Vorschau aus.",
        "Hides the list to widen the preview.",
    )));
    wide_preview.connect_toggled(move |button| list_scroll.set_visible(!button.is_active()));
    for action in [
        files.upcast_ref::<gtk::Widget>(),
        open.upcast_ref(),
        copy.upcast_ref(),
        compare.upcast_ref(),
        recovery.upcast_ref(),
        copy_paths.upcast_ref(),
        wide_preview.upcast_ref(),
    ] {
        let item = gtk::FlowBoxChild::new();
        item.set_child(Some(action));
        // Unsichtbare Aktionen sollen auch im Zeilenumbruch keinen Platz beanspruchen.
        action
            .bind_property("visible", &item, "visible")
            .sync_create()
            .build();
        result_actions.append(&item);
    }
    outer.append(&result_actions);
    let browser = Browser {
        entries,
        preview: preview.clone(),
        tools,
        selection,
        list,
        title,
        detail,
        recovery,
        copy_paths,
        selected_outputs: Rc::new(RefCell::new(Vec::new())),
    };
    Results {
        tabs: result_tabs,
        preview: preview.text,
        diagnostics,
        details,
        files,
        browser,
        open,
        copy,
        compare,
    }
}

fn row_factory() -> gtk::SignalListItemFactory {
    let factory = gtk::SignalListItemFactory::new();
    factory.connect_setup(|_, object| {
        let item = object
            .downcast_ref::<gtk::ListItem>()
            .expect("result list item");
        let row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        row.set_margin_top(7);
        row.set_margin_bottom(7);
        row.set_margin_start(10);
        row.set_margin_end(10);
        row.append(&gtk::Image::new());
        let text = gtk::Box::new(gtk::Orientation::Vertical, 2);
        let name = label("");
        name.set_wrap(false);
        name.set_hexpand(true);
        name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        text.append(&name);
        let status = label("");
        status.add_css_class("dim-label");
        status.set_ellipsize(gtk::pango::EllipsizeMode::End);
        text.append(&status);
        row.append(&text);
        item.set_child(Some(&row));
    });
    factory.connect_bind(|_, object| {
        let item = object
            .downcast_ref::<gtk::ListItem>()
            .expect("result list item");
        let data = item
            .item()
            .and_downcast::<glib::BoxedAnyObject>()
            .expect("result row");
        let row = item
            .child()
            .and_downcast::<gtk::Box>()
            .expect("result widget");
        let entry = data.borrow::<Entry>();
        let icon = row
            .first_child()
            .and_downcast::<gtk::Image>()
            .expect("result icon");
        icon.set_icon_name(Some(entry.status.icon()));
        let text = row
            .last_child()
            .and_downcast::<gtk::Box>()
            .expect("result texts");
        let name = text
            .first_child()
            .and_downcast::<gtk::Label>()
            .expect("result name");
        let status = text
            .last_child()
            .and_downcast::<gtk::Label>()
            .expect("result status");
        name.set_text(&entry.name);
        name.set_tooltip_text(Some(&entry.path));
        let metadata = [
            Some(entry.status.label().to_owned()),
            Some(entry.kind.clone()),
            entry.bytes.map(display_size),
        ]
        .into_iter()
        .flatten()
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" · ");
        status.set_text(&metadata);
    });
    factory
}

impl Browser {
    pub(crate) fn set_sensitive(&self, enabled: bool) {
        self.preview.page.set_sensitive(enabled);
        self.list.set_sensitive(enabled);
        self.tools.set_sensitive(enabled);
        self.recovery.set_sensitive(enabled);
        self.copy_paths.set_sensitive(enabled);
    }

    fn selected_entry(&self) -> Option<Entry> {
        let selected = self.selection.selection();
        (selected.size() == 1)
            .then(|| self.selection.item(selected.minimum()))
            .flatten()
            .and_downcast::<glib::BoxedAnyObject>()
            .map(|object| object.borrow::<Entry>().clone())
    }
}

pub(super) fn connect(state: &Shared, view: &View) {
    view.browser.preview.connect(state);
    {
        let state = state.clone();
        let view = view.clone();
        view.browser
            .selection
            .clone()
            .connect_selection_changed(move |_, _, _| {
                if state.borrow().is_busy() {
                    return;
                }
                update_selection(&state, &view);
            });
    }
    {
        let state = state.clone();
        let view = view.clone();
        view.copy
            .clone()
            .connect_clicked(move |_| clipboard_ui::copy_markdown(&state, &view));
    }
    {
        let state = state.clone();
        let view = view.clone();
        view.compare.clone().connect_clicked(move |_| {
            if !state.borrow().is_busy()
                && let Some(file) = selected_file(&state, &view).filter(|file| file.preview)
            {
                comparison::open(&view.window, file, &state);
            }
        });
    }
    {
        let state = state.clone();
        let view = view.clone();
        view.files
            .clone()
            .connect_selected_notify(move |_| update_file(&state, &view));
    }
    {
        let state = state.clone();
        let view = view.clone();
        view.open.clone().connect_clicked(move |_| {
            if !state.borrow().is_busy()
                && let Some(file) = selected_file(&state, &view)
            {
                open_output(&state, &view, file);
            }
        });
    }
    {
        let view = view.clone();
        view.browser.copy_paths.clone().connect_clicked(move |_| {
            let selection = &view.browser.selection;
            let selected = selection.selection();
            let paths = (0..selection.n_items())
                .filter(|index| selected.contains(*index))
                .filter_map(|index| selection.item(index).and_downcast::<glib::BoxedAnyObject>())
                .filter_map(|item| {
                    let entry = item.borrow::<Entry>();
                    (!entry.path.is_empty() && !entry.path.starts_with("/dev/pmt-input/"))
                        .then(|| entry.path.clone())
                })
                .collect::<Vec<_>>()
                .join("\n");
            if !paths.is_empty() {
                view.window.clipboard().set_text(&paths);
                view.status
                    .set_text(tr("Quellpfade kopiert", "Source paths copied"));
            }
        });
    }
    let selection = view.browser.selection.clone();
    let tabs = view.result_tabs.clone();
    view.browser.list.connect_activate(move |_, index| {
        selection.select_item(index, true);
        tabs.set_current_page(Some(0));
    });
}

pub(super) fn connect_recovery(view: &View, source: &gtk::Button, destination: &gtk::Button) {
    let view = view.clone();
    let source = source.clone();
    let destination = destination.clone();
    view.browser.recovery.clone().connect_clicked(move |_| {
        match view
            .browser
            .selected_entry()
            .and_then(|entry| entry.recovery)
            .as_deref()
        {
            Some("source") => source.emit_clicked(),
            Some("destination") => destination.emit_clicked(),
            Some("retry") => view.convert.emit_clicked(),
            Some("pandoc" | "timeout") => {
                view.options.set_current_page(Some(3));
                view.options_window.present();
            }
            _ => {}
        }
    });
}

fn update_selection(state: &Shared, view: &View) {
    let entry = view.browser.selected_entry();
    let count = view.browser.selection.selection().size();
    view.browser.copy_paths.set_visible(count > 1);
    let summary = match &entry {
        Some(entry) if !entry.summary.is_empty() => entry.summary.clone(),
        Some(entry) => entry.path.clone(),
        None if count > 1 => format!(
            "{} · {count}",
            tr("Ergebnisse ausgewählt", "Results selected")
        ),
        _ => tr(
            "Ergebnis auswählen, um seine Details anzuzeigen.",
            "Select a result to see its details.",
        )
        .to_owned(),
    };
    view.browser.detail.set_text(&summary);
    view.browser.detail.set_tooltip_text(Some(&summary));
    let retry_current = entry.as_ref().is_some_and(|entry| {
        let sources = &state.borrow().sources;
        matches!(sources.as_slice(), [source] if source == std::path::Path::new(&entry.path))
    });
    let recovery = entry
        .as_ref()
        .and_then(|entry| match entry.recovery.as_deref() {
            Some("source") => Some(tr("Andere Quelle wählen…", "Choose another source…")),
            Some("destination") => Some(tr("Anderes Ziel wählen…", "Choose another target…")),
            Some("pandoc") => Some(tr("Pandoc einstellen…", "Configure Pandoc…")),
            Some("timeout") => Some(tr("Zeitlimit einstellen…", "Adjust time limit…")),
            Some("retry") if retry_current => Some(tr("Erneut versuchen", "Retry")),
            _ => None,
        });
    view.browser.recovery.set_visible(recovery.is_some());
    if let Some(label) = recovery {
        view.browser.recovery.set_label(label);
    }
    let outputs = entry.map(|entry| entry.outputs).unwrap_or_default();
    let labels = gtk::StringList::new(&[]);
    for &index in &outputs {
        if let Some(file) = state.borrow().files.get(index) {
            labels.append(&file.label);
        }
    }
    view.files.set_visible(outputs.len() > 1);
    view.files.set_sensitive(outputs.len() > 1);
    *view.browser.selected_outputs.borrow_mut() = outputs;
    view.files.set_model(Some(&labels));
    view.files.set_selected(0);
    update_file(state, view);
}

fn update_file(state: &Shared, view: &View) {
    let selected = selected_file(state, view);
    let previewable = selected.as_ref().is_some_and(|file| file.preview);
    view.open.set_sensitive(selected.is_some());
    view.copy.set_sensitive(previewable);
    view.compare.set_sensitive(previewable);
    state.borrow_mut().advance_generation();
    let markdown = selected.clone().filter(|file| file.preview);
    view.browser.preview.select(state, markdown);
    if selected.is_some_and(|file| !file.preview) {
        view.preview.buffer().set_text(tr(
            "Für dieses Asset ist keine Textvorschau verfügbar.",
            "This asset has no text preview.",
        ));
    } else if let Some(entry) = view
        .browser
        .selected_entry()
        .filter(|entry| entry.status == Status::Error)
    {
        view.preview.buffer().set_text(&entry.summary);
    }
}

pub(crate) fn selected_file(state: &Shared, view: &View) -> Option<OutputFile> {
    let index = *view
        .browser
        .selected_outputs
        .borrow()
        .get(view.files.selected() as usize)?;
    state.borrow().files.get(index).cloned()
}

pub(super) fn clear(state: &Shared, view: &View) {
    state.borrow_mut().files.clear();
    view.browser.entries.remove_all();
    view.browser.title.set_text(tr("Ergebnisse", "Results"));
    update_selection(state, view);
    view.browser.detail.set_text(tr(
        "Hier erscheinen die Ergebnisse der Umwandlung.",
        "Conversion results appear here.",
    ));
    view.browser.detail.set_tooltip_text(None);
}

pub(super) fn show_files(
    state: &Shared,
    view: &View,
    value: &Value,
    run: Option<&Run>,
    append: bool,
) {
    let mut files = model::outputs(value);
    let clipboard = match run {
        Some(run) => run.clipboard.clone(),
        None => state.borrow().clipboard_source.clone(),
    };
    if let Some(source) = clipboard {
        for file in &mut files {
            file.source_origin = model::SourceOrigin::Clipboard;
            file.bound_input = Some(source.binding.clone());
        }
    }
    let offset = if append {
        state.borrow().files.len()
    } else {
        0
    };
    let indices = files
        .iter()
        .enumerate()
        .map(|(index, file)| (file.path.clone(), offset + index))
        .collect::<HashMap<_, _>>();
    let mut entries = Vec::new();
    let fallback = match run {
        Some(run) => run.sources.first().cloned(),
        None => state.borrow().sources.first().cloned(),
    };
    if let Some(results) = value.get("results").and_then(Value::as_array) {
        entries.extend(
            results
                .iter()
                .map(|entry| Entry::from_response(entry, None, &indices)),
        );
    } else {
        entries.push(Entry::from_response(value, fallback.as_ref(), &indices));
    }
    if append {
        state.borrow_mut().files.extend(files);
    } else {
        state.borrow_mut().files = files;
        view.browser.entries.remove_all();
    }
    let items = entries
        .into_iter()
        .map(glib::BoxedAnyObject::new)
        .collect::<Vec<_>>();
    view.browser.entries.extend_from_slice(&items);
    let total = view.browser.entries.n_items();
    let succeeded = (0..total)
        .filter_map(|index| {
            view.browser
                .entries
                .item(index)
                .and_downcast::<glib::BoxedAnyObject>()
        })
        .filter(|item| item.borrow::<Entry>().status != Status::Error)
        .count();
    view.browser.title.set_text(&if crate::model::german() {
        format!("{succeeded} von {total} umgewandelt")
    } else {
        format!("{succeeded} of {total} converted")
    });
    view.browser.selection.select_item(0, true);
    update_selection(state, view);
}

pub(super) fn render_response(view: &View, value: &Value) {
    view.diagnostics.buffer().set_text(&model::describe(value));
    view.details
        .buffer()
        .set_text(&serde_json::to_string_pretty(value).unwrap_or_default());
}

fn open_output(state: &Shared, view: &View, file: OutputFile) {
    let Some(cancel) = state.borrow_mut().begin_output_open() else {
        return;
    };
    let read_cancel = cancel.clone();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let result = read_output::read(&file, 1024 * 1024 * 1024, false, &read_cancel);
        let _ = tx.send((file, result));
    });
    let state = state.clone();
    let view = view.clone();
    glib::timeout_add_local(Duration::from_millis(30), move || {
        if cancel.load(Ordering::Acquire) {
            return glib::ControlFlow::Break;
        }
        match rx.try_recv() {
            Ok((file, result)) => {
                state.borrow_mut().output_open = None;
                let result = result.and_then(|snapshot| read_output::revalidate(&snapshot));
                match result {
                    Ok(()) => {
                        let uri = gio::File::for_path(file.path).uri();
                        if let Err(e) = gio::AppInfo::launch_default_for_uri(
                            &uri,
                            None::<&gio::AppLaunchContext>,
                        ) {
                            view.status.set_text(&e.to_string());
                        }
                    }
                    Err(e) => view.rejection.set_text(&e),
                }
                glib::ControlFlow::Break
            }
            Err(std::sync::mpsc::TryRecvError::Empty) => glib::ControlFlow::Continue,
            Err(_) => {
                state.borrow_mut().output_open = None;
                glib::ControlFlow::Break
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn rows_use_machine_readable_status_recovery_and_size() {
        let indices = HashMap::from([(PathBuf::from("/tmp/output/a.md"), 4)]);
        let warning = Entry::from_response(
            &json!({
                "ok": true, "input": "/tmp/source/a.csv", "markdownFile": "/tmp/output/a.md",
                "warnings": ["Eine Zeile prüfen."], "outputFiles": [{"byteCount": 375}]
            }),
            None,
            &indices,
        );
        assert!(warning.status == Status::Warning);
        assert_eq!(warning.outputs, [4]);
        assert_eq!(warning.kind, "CSV");
        assert_eq!(warning.bytes, Some(375));
        let failure = Entry::from_response(
            &json!({
                "ok": false, "input": "/tmp/source/b.pdf", "displayError": "Ziel belegt", "recovery": "destination"
            }),
            None,
            &indices,
        );
        assert!(failure.status == Status::Error);
        assert!(failure.outputs.is_empty());
        assert_eq!(failure.recovery.as_deref(), Some("destination"));
        assert_eq!(failure.summary, "Ziel belegt");
    }
}
