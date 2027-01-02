use super::{
    jobs::{launch_completed, source_bridge},
    widgets::{label, scroll, text_view},
};
use crate::{
    Shared, View,
    model::{ValueOption, tr},
    source_raster::receipt_texture,
};
use gtk::{glib, prelude::*};
use pmt_bridge::{Bridge, Event, JobHandle};
use serde_json::Value;
use std::{
    cell::RefCell,
    path::{Path, PathBuf},
    rc::Rc,
    time::Duration,
};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Kind {
    Pdf,
    Sheet,
    Slide,
    Chapter,
}
impl Kind {
    pub(super) fn for_source(source: &Path) -> Option<Self> {
        match source.extension()?.to_str()?.to_ascii_lowercase().as_str() {
            "pdf" => Some(Self::Pdf),
            "xlsx" | "xlsm" | "xltx" | "xltm" | "xls" | "ods" => Some(Self::Sheet),
            "pptx" | "pptm" | "potx" | "odp" => Some(Self::Slide),
            "epub" => Some(Self::Chapter),
            _ => None,
        }
    }

    pub(super) fn inspection(self) -> &'static str {
        match self {
            Self::Pdf => "--list-pages",
            Self::Sheet => "--list-sheets",
            Self::Slide => "--list-slides",
            Self::Chapter => "--list-chapters",
        }
    }

    fn option(self) -> ValueOption {
        match self {
            Self::Pdf => ValueOption::PdfPages,
            Self::Sheet => ValueOption::Sheets,
            Self::Slide => ValueOption::Slides,
            Self::Chapter => ValueOption::EpubChapters,
        }
    }

    fn title(self) -> &'static str {
        match self {
            Self::Pdf => tr("PDF-Seiten auswählen", "Select PDF pages"),
            Self::Sheet => tr("Tabellenblätter auswählen", "Select sheets"),
            Self::Slide => tr("Folien auswählen", "Select slides"),
            Self::Chapter => tr("EPUB-Kapitel auswählen", "Select EPUB chapters"),
        }
    }

    fn items(self) -> (&'static str, &'static str) {
        match self {
            Self::Pdf => ("pages", "pagesTruncated"),
            Self::Sheet => ("sheets", ""),
            Self::Slide => ("slides", "slidesTruncated"),
            Self::Chapter => ("chapters", "chaptersTruncated"),
        }
    }
}

pub(crate) struct Binding {
    pub source: PathBuf,
    pub option: ValueOption,
    pub range: String,
    pub identity: Value,
}

pub(super) fn inspect(state: &Shared, view: &View, bridge: &Bridge) {
    if state.borrow().is_busy() {
        return;
    }
    let source = {
        let state = state.borrow();
        if state.sources.len() == 1 && state.profile.name.is_none() {
            state.sources.first().cloned()
        } else {
            None
        }
    };
    let Some(source) = source else {
        view.rejection.set_text(tr(
            "Wähle genau eine Datei und „Ohne Profil“, um ihren Inhalt auszuwählen.",
            "Choose exactly one file and No profile to select its content.",
        ));
        return;
    };
    let Some(kind) = Kind::for_source(&source) else {
        view.rejection.set_text(tr(
            "Die visuelle Auswahl ist für PDFs, Tabellen, Folien und EPUB verfügbar.",
            "Visual selection is available for PDFs, spreadsheets, slides and EPUB.",
        ));
        return;
    };
    view.options_window.close();
    let bridge = source_bridge(bridge, state);
    let args = vec![
        kind.inspection().into(),
        "--".into(),
        source.as_os_str().to_owned(),
    ];
    let job = bridge.start_operation(args);
    let next_state = state.clone();
    let next_view = view.clone();
    launch_completed(
        state,
        view,
        job,
        false,
        Some(Box::new(move |response| {
            show(&next_state, &next_view, &bridge, source, kind, response);
        })),
    );
}

fn show(
    state: &Shared,
    view: &View,
    bridge: &Bridge,
    source: PathBuf,
    kind: Kind,
    response: &Value,
) {
    let summary = if kind == Kind::Pdf {
        &response["pdf"]
    } else {
        response
    };
    let Some(items) = summary[kind.items().0]
        .as_array()
        .filter(|items| !items.is_empty())
    else {
        view.rejection.set_text(tr(
            "Keine auswählbaren Einträge gefunden.",
            "No selectable items found.",
        ));
        return;
    };
    let Some(identity) = summary
        .get("sourceIdentity")
        .cloned()
        .filter(Value::is_object)
    else {
        view.rejection.set_text(tr(
            "Für die Quelle fehlt ein Identitätsnachweis.",
            "The source has no identity record.",
        ));
        return;
    };
    let window = gtk::Window::builder()
        .title(kind.title())
        .application(&view.window.application().expect("application window"))
        .transient_for(&view.window)
        .modal(true)
        .default_width(810)
        .default_height(590)
        .build();
    let content = gtk::Box::new(gtk::Orientation::Vertical, 10);
    content.set_margin_top(16);
    content.set_margin_bottom(16);
    content.set_margin_start(16);
    content.set_margin_end(16);
    let name = label(
        &source
            .file_name()
            .unwrap_or(source.as_os_str())
            .to_string_lossy(),
    );
    name.add_css_class("title-3");
    content.append(&name);

    let list = gtk::ListBox::new();
    list.set_show_separators(true);
    list.set_selection_mode(gtk::SelectionMode::Single);
    let body = gtk::Box::new(gtk::Orientation::Horizontal, 12);
    let list_scroll = scroll(&list, 280);
    list_scroll.set_min_content_width(225);
    body.append(&list_scroll);
    content.append(&body);

    let previous = state
        .borrow()
        .selection_binding
        .as_ref()
        .filter(|binding| binding.source == source && binding.option == kind.option())
        .map(|binding| binding.range.clone());
    let mut choices = Vec::new();
    for item in items {
        let index = if kind == Kind::Sheet {
            &item["index"]
        } else {
            &item["number"]
        };
        let Some(index) = index
            .as_u64()
            .and_then(|index| u32::try_from(index).ok())
            .filter(|index| *index != 0)
        else {
            continue;
        };
        let nav = summary["navigation"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|entry| entry["chapter"].as_u64() == Some(u64::from(index)));
        let depth = nav
            .and_then(|entry| entry["depth"].as_u64())
            .unwrap_or_default()
            .min(6);
        let title = [
            item["title"].as_str(),
            item["name"].as_str(),
            item["label"].as_str(),
            nav.and_then(|entry| entry["title"].as_str()),
            item["path"].as_str(),
        ]
        .into_iter()
        .flatten()
        .find(|title| !title.is_empty())
        .unwrap_or_default();
        let hidden = matches!(item["visibility"].as_str(), Some("hidden" | "veryHidden"));
        let suffix = if hidden {
            tr(" · ausgeblendet", " · hidden")
        } else if item["hasNotes"].as_bool() == Some(true) {
            tr(" · Notizen", " · notes")
        } else {
            ""
        };
        let readable = item["isReadable"].as_bool().unwrap_or(true);
        let checkbox = gtk::CheckButton::with_label(&if title.is_empty() {
            index.to_string()
        } else {
            format!("{index} · {title}{suffix}")
        });
        checkbox.set_active(
            readable
                && previous
                    .as_deref()
                    .is_none_or(|range| includes(range, index)),
        );
        checkbox.set_sensitive(readable);
        checkbox.set_margin_start(8 + depth as i32 * 12);
        checkbox.set_margin_end(8);
        checkbox.set_margin_top(5);
        checkbox.set_margin_bottom(5);
        if let Some(lbl) = checkbox.last_child().and_downcast::<gtk::Label>() {
            lbl.set_wrap(true);
            lbl.set_wrap_mode(gtk::pango::WrapMode::WordChar);
            lbl.set_max_width_chars(34);
        }
        list.append(&checkbox);
        choices.push((index, checkbox));
    }

    let pattern = gtk::FlowBox::builder()
        .selection_mode(gtk::SelectionMode::None)
        .column_spacing(6)
        .row_spacing(6)
        .max_children_per_line(5)
        .build();
    for (name, action) in [
        (tr("Alle", "All"), 0),
        (tr("Keine", "None"), 1),
        (tr("Umkehren", "Invert"), 2),
        (tr("Gerade", "Even"), 3),
        (tr("Ungerade", "Odd"), 4),
    ] {
        let button = gtk::Button::with_label(name);
        let choices = choices.clone();
        button.connect_clicked(move |_| {
            for (index, checkbox) in &choices {
                if checkbox.is_sensitive() {
                    checkbox.set_active(match action {
                        0 => true,
                        1 => false,
                        2 => !checkbox.is_active(),
                        3 => index % 2 == 0,
                        _ => index % 2 != 0,
                    });
                }
            }
        });
        pattern.append(&button);
    }
    content.append(&pattern);

    let count = label("");
    if summary[kind.items().1].as_bool() == Some(true) {
        content.append(&label(tr(
            "Das Dokument enthält weitere Einträge. Gib dafür einen Bereich in den Optionen ein.",
            "The document has more items. Enter a range in Options to select them.",
        )));
    }
    let footer = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    count.set_hexpand(true);
    footer.append(&count);
    let cancel = gtk::Button::with_label(tr("Abbrechen", "Cancel"));
    let apply = gtk::Button::with_label(tr("Auswahl übernehmen", "Apply selection"));
    apply.add_css_class("suggested-action");
    footer.append(&cancel);
    footer.append(&apply);
    content.append(&footer);
    let choices = Rc::new(choices);
    let update_count =
        |count: &gtk::Label, apply: &gtk::Button, choices: &[(u32, gtk::CheckButton)]| {
            let selected = choices
                .iter()
                .filter(|(_, choice)| choice.is_active())
                .count();
            count.set_text(&format!("{} · {selected}", tr("Ausgewählt", "Selected")));
            apply.set_sensitive(selected > 0);
        };
    for (_, choice) in choices.iter() {
        let choices = Rc::downgrade(&choices);
        let count = count.clone();
        let apply = apply.downgrade();
        choice.connect_toggled(move |_| {
            if let (Some(choices), Some(apply)) = (choices.upgrade(), apply.upgrade()) {
                update_count(&count, &apply, &choices);
            }
        });
    }
    update_count(&count, &apply, &choices);

    if kind == Kind::Pdf {
        connect_preview(&window, &body, &list, &choices, bridge, &source, summary);
    } else {
        connect_content_preview(&body, &list, summary, kind);
    }
    for (position, (_, choice)) in choices.iter().enumerate() {
        let focus = gtk::EventControllerFocus::new();
        let list = list.downgrade();
        focus.connect_enter(move |_| {
            if let Some(list) = list.upgrade()
                && let Some(row) = list.row_at_index(position as i32)
            {
                list.select_row(Some(&row));
            }
        });
        choice.add_controller(focus);
    }
    let window_weak = window.downgrade();
    cancel.connect_clicked(move |_| {
        if let Some(window) = window_weak.upgrade() {
            window.close();
        }
    });
    let window_weak = window.downgrade();
    let state = state.clone();
    let view = view.clone();
    apply.connect_clicked(move |_| {
        if state.borrow().is_busy() || state.borrow().sources.as_slice() != [source.clone()] {
            return;
        }
        let indices = choices
            .iter()
            .filter_map(|(index, choice)| choice.is_active().then_some(*index))
            .collect::<Vec<_>>();
        let range = ranges(&indices);
        view.controls.value(kind.option()).set_text(&range);
        state.borrow_mut().selection_binding = Some(Binding {
            source: source.clone(),
            option: kind.option(),
            range,
            identity: identity.clone(),
        });
        view.status
            .set_text(tr("Inhaltsauswahl übernommen", "Content selection applied"));
        if let Some(window) = window_weak.upgrade() {
            window.close();
        }
    });
    window.set_child(Some(&content));
    window.present();
    if let Some(row) = list.row_at_index(0) {
        list.select_row(Some(&row));
    }
}

fn connect_content_preview(body: &gtk::Box, list: &gtk::ListBox, summary: &Value, kind: Kind) {
    let details = text_view();
    body.append(&scroll(&details, 200));
    let entries = summary[kind.items().0]
        .as_array()
        .cloned()
        .unwrap_or_default();
    let previews = summary["previews"].as_array().cloned().unwrap_or_default();
    let navigation = summary["navigation"]
        .as_array()
        .cloned()
        .unwrap_or_default();
    list.connect_row_selected(move |_, row| {
        let Some(entry) = row.and_then(|row| entries.get(row.index() as usize)) else {
            details.buffer().set_text("");
            return;
        };
        let text = match kind {
            Kind::Sheet => previews
                .iter()
                .find(|preview| preview["sheetIndex"] == entry["index"])
                .and_then(|preview| preview["rows"].as_array())
                .into_iter()
                .flatten()
                .filter_map(Value::as_array)
                .map(|row| {
                    row.iter()
                        .map(|value| value.as_str().unwrap_or_default())
                        .collect::<Vec<_>>()
                        .join("   │   ")
                })
                .collect::<Vec<_>>()
                .join("\n"),
            Kind::Slide => entry["bodyPreview"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join("\n"),
            Kind::Chapter => navigation
                .iter()
                .filter(|item| item["chapter"] == entry["number"])
                .filter_map(|item| {
                    let title = item["title"].as_str()?;
                    let depth = item["depth"].as_u64().unwrap_or(0).min(6);
                    Some(format!("{}{title}", "  ".repeat(depth as usize)))
                })
                .collect::<Vec<_>>()
                .join("\n"),
            Kind::Pdf => String::new(),
        };
        if text.is_empty() {
            details.buffer().set_text(tr(
                "Keine Inhaltsvorschau verfügbar.",
                "No content preview available.",
            ));
        } else {
            details.buffer().set_text(&text);
        }
    });
}

fn includes(range: &str, index: u32) -> bool {
    range.split(',').any(|part| {
        let (start, end) = part.split_once('-').unwrap_or((part, part));
        start
            .parse::<u32>()
            .ok()
            .zip(end.parse::<u32>().ok())
            .is_some_and(|(start, end)| (start..=end).contains(&index))
    })
}

fn ranges(indices: &[u32]) -> String {
    let mut parts = Vec::new();
    let mut remaining = indices.iter().copied().peekable();
    while let Some(first) = remaining.next() {
        let mut last = first;
        while remaining
            .peek()
            .is_some_and(|next| Some(*next) == last.checked_add(1))
        {
            last = remaining.next().expect("next index");
        }
        parts.push(if first == last {
            first.to_string()
        } else {
            format!("{first}-{last}")
        });
    }
    parts.join(",")
}

fn connect_preview(
    window: &gtk::Window,
    body: &gtk::Box,
    list: &gtk::ListBox,
    choices: &[(u32, gtk::CheckButton)],
    bridge: &Bridge,
    source: &Path,
    summary: &Value,
) {
    let Some((hash, size)) = summary["sourceIdentity"]["sha256"]
        .as_str()
        .zip(summary["sourceIdentity"]["byteCount"].as_u64())
    else {
        return;
    };
    let Some(count) = summary["pageCount"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
    else {
        return;
    };
    let hash = hash.to_owned();
    let picture = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Contain)
        .can_shrink(true)
        .hexpand(true)
        .vexpand(true)
        .build();
    picture.set_size_request(280, 270);
    let note = label("");
    let preview = gtk::Box::new(gtk::Orientation::Vertical, 6);
    preview.append(&picture);
    preview.append(&note);
    body.append(&preview);
    let job = Rc::new(RefCell::new(None::<JobHandle>));
    window.connect_close_request({
        let job = job.clone();
        move |_| {
            if let Some(handle) = job.borrow_mut().take() {
                handle.cancel();
            }
            glib::Propagation::Proceed
        }
    });
    let source = source.to_path_buf();
    let bridge = bridge.clone();
    let indices = choices.iter().map(|(index, _)| *index).collect::<Vec<_>>();
    let serial = Rc::new(std::cell::Cell::new(0u64));
    list.connect_row_selected(move |_, row| {
        let Some(index) = row.and_then(|row| indices.get(row.index() as usize).copied()) else {
            return;
        };
        let current_serial = serial.get().wrapping_add(1);
        serial.set(current_serial);
        if let Some(handle) = job.borrow_mut().take() {
            handle.cancel();
        }
        picture.set_paintable(None::<&gtk::gdk::Paintable>);
        note.set_text(tr("Vorschau wird geladen…", "Loading preview…"));
        let request = bridge.start_operation(vec![
            "--preview-page".into(),
            index.to_string().into(),
            "--".into(),
            source.as_os_str().to_owned(),
        ]);
        *job.borrow_mut() = Some(request.handle);
        let job = job.clone();
        let serial = serial.clone();
        let picture = picture.downgrade();
        let note = note.downgrade();
        let hash = hash.clone();
        glib::timeout_add_local(Duration::from_millis(40), move || {
            if serial.get() != current_serial {
                return glib::ControlFlow::Break;
            }
            let (Some(picture), Some(note)) = (picture.upgrade(), note.upgrade()) else {
                return glib::ControlFlow::Break;
            };
            loop {
                match request.events.try_recv() {
                    Ok(Event::ProgressText(_)) => {}
                    Ok(Event::Finished(result)) => {
                        job.borrow_mut().take();
                        match result.map_err(|error| error.to_string()).and_then(|value| {
                            receipt_texture(&value["preview"], index, count, &hash, size)
                        }) {
                            Ok(texture) => {
                                picture.set_paintable(Some(&texture));
                                note.set_text(&format!("{} {index}", tr("Seite", "Page")));
                            }
                            Err(error) => note.set_text(&error),
                        }
                        return glib::ControlFlow::Break;
                    }
                    Err(std::sync::mpsc::TryRecvError::Empty) => {
                        return glib::ControlFlow::Continue;
                    }
                    Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                        job.borrow_mut().take();
                        note.set_text(tr("Vorschau nicht verfügbar.", "Preview unavailable."));
                        return glib::ControlFlow::Break;
                    }
                }
            }
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn recognized_office_templates_use_their_native_selection() {
        for name in ["Quarter.XLTX", "Quarter.xltm"] {
            assert!(Kind::for_source(Path::new(name)) == Some(Kind::Sheet));
        }
        for name in ["Quarter.pptm", "Quarter.potx"] {
            assert!(Kind::for_source(Path::new(name)) == Some(Kind::Slide));
        }
    }

    #[test]
    fn joins_only_adjacent_indices() {
        assert_eq!(ranges(&[1, 2, 4, 6, 7, 8]), "1-2,4,6-8");
        assert_eq!(ranges(&[]), "");
        assert!(includes("1-2,4,6-8", 7));
        assert!(!includes("1-2,4,6-8", 5));
    }
}
