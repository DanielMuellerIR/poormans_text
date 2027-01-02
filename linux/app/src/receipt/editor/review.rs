use super::*;
use serde_json::json;

#[derive(Clone, Copy)]
pub(super) enum ReviewAction {
    SuggestMask,
    EvaluateBatch,
}

impl Editor {
    pub(super) fn choose_review(self: &Rc<Self>, action: ReviewAction) {
        let Some(window) = self.window.upgrade() else {
            return;
        };
        let weak = Rc::downgrade(self);
        let chosen = move |paths: Result<Vec<PathBuf>, String>| {
            if let Some(editor) = weak.upgrade()
                && let Err(error) = paths.and_then(|paths| editor.submit_review(action, &paths))
            {
                editor.view.footer.status.set_text(&error);
            }
        };
        match action {
            ReviewAction::EvaluateBatch => choose_pdfs(&window, chosen),
            ReviewAction::SuggestMask => {
                let dialog = file_dialog(
                    tr(
                        "Gespeicherte Masken zum Vergleich wählen",
                        "Choose saved masks to compare",
                    ),
                    Some("*.json"),
                );
                dialog.open_multiple(Some(&window), None::<&gio::Cancellable>, move |result| {
                    match result {
                        Ok(files) => chosen(
                            (0..files.n_items())
                                .map(|index| {
                                    local_file(files.item(index).and_downcast::<gio::File>())
                                })
                                .collect(),
                        ),
                        Err(error) if !dismissed(&error) => chosen(Err(error.to_string())),
                        Err(_) => {}
                    }
                });
            }
        }
    }

    fn submit_review(
        self: &Rc<Self>,
        action: ReviewAction,
        paths: &[PathBuf],
    ) -> Result<(), String> {
        if !self.editable() || self.active.borrow().is_some() || paths.is_empty() {
            return Ok(());
        }
        if paths.len() > 50 {
            return Err(tr("Wähle höchstens 50 Dateien.", "Choose at most 50 files.").into());
        }
        let paths = paths
            .iter()
            .map(|path| path_text(path))
            .collect::<Result<Vec<_>, _>>()?;
        let payload = {
            let state = self.state.borrow();
            match action {
                ReviewAction::SuggestMask => {
                    let Some(source) = state.source() else {
                        return Ok(());
                    };
                    json!({"action": "suggestMask", "source": path_text(source)?, "maskPaths": paths})
                }
                ReviewAction::EvaluateBatch => {
                    json!({"action": "evaluateBatch", "sources": paths, "mask": state.mask})
                }
            }
        };
        self.view
            .footer
            .status
            .set_text(tr("Prüfung läuft…", "Checking…"));
        self.start_review(action, payload);
        Ok(())
    }

    pub(super) fn finish_review(
        self: &Rc<Self>,
        action: ReviewAction,
        value: &Value,
    ) -> Result<(), String> {
        self.view.footer.status.set_text("");
        match action {
            ReviewAction::SuggestMask => self.show_mask_suggestion(value),
            ReviewAction::EvaluateBatch => self.show_coverage(&value["batchEvaluation"]),
        }
    }

    fn show_mask_suggestion(self: &Rc<Self>, value: &Value) -> Result<(), String> {
        let Some(suggested) = value.get("maskSuggestion").filter(|item| item.is_object()) else {
            self.view.footer.status.set_text(tr(
                "Keine eindeutig passende Maske gefunden.",
                "No uniquely matching mask found.",
            ));
            return Ok(());
        };
        let mask: Mask = decode(suggested, "mask")?;
        let path: PathBuf = decode(suggested, "path")?;
        let matched: usize = decode(suggested, "matchedCount")?;
        let total: usize = decode(suggested, "fieldCount")?;
        let Some(parent) = self.window.upgrade() else {
            return Ok(());
        };
        let dialog = window(
            &parent,
            tr("Vorgeschlagene Maske", "Suggested mask"),
            470,
            240,
        );
        dialog.set_modal(true);
        let content = padded(10, 16);
        section(&content, &file_name(&path));
        if !mask.partner.is_empty() || !mask.document_type.is_empty() {
            content.append(&label(
                &[mask.partner.as_str(), mask.document_type.as_str()]
                    .into_iter()
                    .filter(|part| !part.is_empty())
                    .collect::<Vec<_>>()
                    .join(" · "),
            ));
        }
        content.append(&label(&if crate::model::german() {
            format!("{matched} von {total} Feldern erkannt. Beim Laden wird der aktuelle Maskenentwurf ersetzt.")
        } else {
            format!("{matched} of {total} fields matched. Loading replaces the current mask draft.")
        }));
        let cancel = gtk::Button::with_label(tr("Schließen", "Close"));
        let use_mask = gtk::Button::with_label(tr("Maske übernehmen", "Use mask"));
        use_mask.add_css_class("suggested-action");
        buttons(&content, &[&cancel, &use_mask]);
        cancel.connect_clicked({
            let dialog = dialog.downgrade();
            move |_| {
                if let Some(dialog) = dialog.upgrade() {
                    dialog.close();
                }
            }
        });
        let dialog_weak = dialog.downgrade();
        let editor = Rc::downgrade(self);
        use_mask.connect_clicked(move |_| {
            if let Some(editor) = editor.upgrade()
                && editor.editable()
            {
                editor.install_mask(mask.clone(), path.clone());
            }
            if let Some(dialog) = dialog_weak.upgrade() {
                dialog.close();
            }
        });
        dialog.set_child(Some(&content));
        dialog.present();
        Ok(())
    }

    fn show_coverage(&self, coverage: &Value) -> Result<(), String> {
        let Some(documents) = coverage["documents"].as_array() else {
            return Err(tr(
                "Keine Vergleichsdaten erhalten.",
                "No comparison data returned.",
            )
            .into());
        };
        let Some(parent) = self.window.upgrade() else {
            return Ok(());
        };
        let dialog = window(
            &parent,
            tr("Prüf-PDFs vergleichen", "Compare test PDFs"),
            730,
            530,
        );
        let content = padded(10, 16);
        section(&content, tr("Treffer pro Beleg", "Matches per receipt"));
        let paths = documents
            .iter()
            .map(|document| document["source"].as_str().unwrap_or_default())
            .collect::<Vec<_>>();
        let names = paths
            .iter()
            .map(|path| file_name(Path::new(path)))
            .collect::<Vec<_>>();
        for (index, document) in documents.iter().enumerate() {
            let path = paths[index];
            let name = &names[index];
            let title = if names.iter().filter(|other| *other == name).count() > 1 {
                path
            } else {
                name
            };
            let heading = label(title);
            heading.add_css_class("heading");
            heading.set_tooltip_text(Some(path));
            heading.update_property(&[gtk::accessible::Property::Label(path)]);
            content.append(&heading);
            let status = match document["status"].as_str() {
                Some("success") => tr("Bestätigt", "Confirmed"),
                Some("reviewRequired") => tr("Prüfung erforderlich", "Review required"),
                Some("failed") => tr("Fehlgeschlagen", "Failed"),
                Some("cancelled") => tr("Abgebrochen", "Cancelled"),
                _ => tr("Unbekannt", "Unknown"),
            };
            content.append(&label(&format!("{status} · {}", coverage_counts(document))));
            if let Some(diagnostic) = document["diagnostic"].as_str() {
                let note = label(diagnostic);
                note.add_css_class("warning");
                content.append(&note);
            }
        }
        section(&content, tr("Treffer pro Feld", "Matches per field"));
        if let Some(fields) = coverage["fields"].as_array() {
            for field in fields {
                let name = field["field"].as_str().unwrap_or_default();
                content.append(&label(&format!("{name} · {}", coverage_counts(field))));
            }
        }
        dialog.set_child(Some(&scroll(&content, 290)));
        dialog.present();
        Ok(())
    }

    pub(super) fn show_invoice(self: &Rc<Self>) {
        let state = self.state.borrow();
        let Some(result) = state
            .result
            .as_ref()
            .and_then(|result| result.json.as_ref())
        else {
            return;
        };
        let Some(parent) = self.window.upgrade() else {
            return;
        };
        let dialog = window(
            &parent,
            tr("Positionen und Summen", "Line items and totals"),
            760,
            550,
        );
        let body = padded(10, 16);
        section(&body, tr("Summenprüfung", "Totals check"));
        if let Some(totals) = result.get("totals").filter(|value| value.is_object()) {
            let summary = label(match totals["status"].as_str() {
                Some("matched") => tr(
                    "Netto und Steuern ergeben die Bruttosumme.",
                    "Net plus taxes matches the gross total.",
                ),
                Some("mismatch") => tr(
                    "Netto, Steuern und Brutto weichen voneinander ab.",
                    "Net plus taxes differs from the gross total.",
                ),
                Some("ambiguous") => tr(
                    "Mehrere mögliche Summen gefunden.",
                    "Multiple possible totals found.",
                ),
                _ => tr(
                    "Die Summen sind unvollständig.",
                    "The totals are incomplete.",
                ),
            });
            if totals["status"].as_str() != Some("matched") {
                summary.add_css_class("warning");
            }
            body.append(&summary);
            for (key, title) in [
                ("net", tr("Netto", "Net")),
                ("tax", tr("Steuern", "Taxes")),
                ("gross", tr("Brutto", "Gross")),
            ] {
                if let Some(evidence) = totals
                    .get(key)
                    .and_then(|value| Evidence::deserialize(value).ok())
                {
                    body.append(&label(&format!("{title} · {}", evidence.text)));
                    self.invoice_evidence(&dialog, &body, vec![evidence]);
                } else {
                    body.append(&label(&format!("{title} · —")));
                    if let Some(candidates) = totals["candidates"][key].as_array() {
                        for value in candidates {
                            if let Ok(evidence) = Evidence::deserialize(value) {
                                body.append(&label(&evidence.text));
                                self.invoice_evidence(&dialog, &body, vec![evidence]);
                            }
                        }
                    }
                }
            }
        } else {
            body.append(&label(tr(
                "Keine Summen erkannt.",
                "No totals were detected.",
            )));
        }

        section(&body, tr("Erkannte Positionen", "Detected line items"));
        if result["lineItemsMayBeIncomplete"].as_bool() == Some(true) {
            let note = label(tr(
                "Die Positionsliste kann unvollständig sein.",
                "The line item list may be incomplete.",
            ));
            note.add_css_class("warning");
            body.append(&note);
        }
        if let Some(items) = result["lineItems"]
            .as_array()
            .filter(|items| !items.is_empty())
        {
            for item in items {
                let text = ["position", "description", "quantity", "unitPrice", "amount"]
                    .iter()
                    .filter_map(|key| item[key].as_str())
                    .collect::<Vec<_>>()
                    .join(" · ");
                body.append(&label(&text));
                if let Ok(evidence) = decode::<Vec<Evidence>>(item, "sources") {
                    self.invoice_evidence(&dialog, &body, evidence);
                }
            }
        } else {
            body.append(&label(tr(
                "Keine Positionen erkannt.",
                "No line items were detected.",
            )));
        }
        dialog.set_child(Some(&scroll(&body, 290)));
        dialog.present();
    }

    fn invoice_evidence(
        self: &Rc<Self>,
        dialog: &gtk::Window,
        parent: &gtk::Box,
        evidence: Vec<Evidence>,
    ) {
        if evidence.is_empty() {
            return;
        }
        let button = gtk::Button::with_label(tr("Fundstelle zeigen", "Show source"));
        button.set_halign(gtk::Align::Start);
        let dialog = dialog.downgrade();
        let identity = {
            let state = self.state.borrow();
            state.source().and_then(|path| {
                state
                    .identities
                    .get(path)
                    .map(|id| (path.clone(), id.clone()))
            })
        };
        clicked(&button, self, move |editor| {
            let same_source = identity.as_ref().is_some_and(|(path, identity)| {
                let state = editor.state.borrow();
                state.source() == Some(path) && state.identities.get(path) == Some(identity)
            });
            if same_source {
                editor.show_evidence(&evidence);
            }
            if let Some(dialog) = dialog.upgrade() {
                dialog.close();
            }
        });
        parent.append(&button);
    }
}

fn coverage_counts(value: &Value) -> String {
    [
        ("confirmed", tr("Bestätigt", "Confirmed")),
        ("missing", tr("Fehlt", "Missing")),
        ("ambiguous", tr("Mehrdeutig", "Ambiguous")),
    ]
    .into_iter()
    .map(|(key, name)| format!("{name} {}", value[key].as_u64().unwrap_or_default()))
    .collect::<Vec<_>>()
    .join(" · ")
}
