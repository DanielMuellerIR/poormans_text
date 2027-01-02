use crate::{model::tr, read_output::Snapshot};
use std::{
    io::{Read, Seek, SeekFrom},
    sync::atomic::{AtomicBool, Ordering},
};

pub(super) const SECTION_BYTES: u64 = 64 * 1024;
const HIT_WINDOW: usize = 256;
pub(super) const MAX_QUERY_BYTES: usize = 4096;

pub(super) struct Section {
    pub text: String,
    pub byte_start: u64,
    pub index: u64,
    pub count: u64,
}

impl Section {
    pub fn match_offsets(&self, search: &Search) -> Option<std::ops::Range<i32>> {
        let start = search.hit()?.checked_sub(self.byte_start)? as usize;
        let end = start.checked_add(search.query.len())?;
        let prefix = self.text.get(..start)?;
        let matched = self.text.get(start..end)?;
        let first = prefix.chars().count() as i32;
        Some(first..first + matched.chars().count() as i32)
    }
}

pub(super) fn section(
    document: &Snapshot,
    index: u64,
    cancel: &AtomicBool,
) -> Result<Section, String> {
    section_through(document, index, None, cancel)
}

pub(super) fn section_for_search(
    document: &Snapshot,
    index: u64,
    search: &Search,
    cancel: &AtomicBool,
) -> Result<Section, String> {
    let through = search
        .hit()
        .filter(|hit| hit / SECTION_BYTES == index)
        .map(|hit| hit + search.query.len() as u64);
    section_through(document, index, through, cancel)
}

fn section_through(
    document: &Snapshot,
    index: u64,
    through: Option<u64>,
    cancel: &AtomicBool,
) -> Result<Section, String> {
    let count = document.byte_count().div_ceil(SECTION_BYTES).max(1);
    let index = index.min(count - 1);
    let from = index * SECTION_BYTES;
    let end = (from + SECTION_BYTES)
        .max(through.unwrap_or(0))
        .min(document.byte_count());
    let length = end - from;
    let overlap = 3.min(document.byte_count() - from - length);
    let (text, byte_start) = document.with_current_file(|mut file| {
        check_cancel(cancel)?;
        let mut bytes = vec![0; (length + overlap) as usize];
        file.seek(SeekFrom::Start(from)).map_err(io_message)?;
        file.read_exact(&mut bytes).map_err(io_message)?;
        // Beide Nachbarabschnitte nutzen dieselbe nach rechts gerundete
        // Zeichengrenze. Auch ein vierstelliges UTF-8-Zeichen erscheint einmal.
        let first = utf8_boundary(&bytes, 0);
        let last = utf8_boundary(&bytes, length as usize);
        let text = std::str::from_utf8(&bytes[first..last]).map_err(invalid_utf8)?;
        if text.contains('\0') {
            return Err(tr(
                "Das Ergebnis enthält ein Nullzeichen.",
                "The result contains a null character.",
            )
            .into());
        }
        Ok((text.to_owned(), from + first as u64))
    })?;
    Ok(Section {
        text,
        byte_start,
        index,
        count,
    })
}

fn utf8_boundary(bytes: &[u8], mut index: usize) -> usize {
    while bytes.get(index).is_some_and(|byte| byte & 0xC0 == 0x80) {
        index += 1;
    }
    index
}

#[derive(Clone)]
pub(super) struct Search {
    pub query: String,
    pub total: usize,
    pub selected: usize,
    first: usize,
    offsets: Vec<u64>,
}

impl Search {
    pub fn hit(&self) -> Option<u64> {
        self.offsets
            .get(self.selected.checked_sub(self.first)?)
            .copied()
    }

    pub fn at(&self, selected: usize) -> Option<Self> {
        let start = selected.checked_sub(self.first)?;
        self.offsets.get(start)?;
        Some(Self {
            selected,
            ..self.clone()
        })
    }
}

pub(super) fn find(
    document: &Snapshot,
    query: String,
    selected: usize,
    cancel: &AtomicBool,
) -> Result<Search, String> {
    if query.is_empty() || query.len() > MAX_QUERY_BYTES {
        return Err(tr(
            "Der Suchtext muss zwischen 1 und 4.096 UTF-8-Bytes lang sein.",
            "The search query must contain between 1 and 4,096 UTF-8 bytes.",
        )
        .into());
    }
    let first = selected / HIT_WINDOW * HIT_WINDOW;
    let pattern = query.as_bytes();
    let prefix = prefix_table(pattern);
    let (total, offsets) = document.with_current_file(|file| {
        let mut file = file.take(document.byte_count() + 1);
        let mut offsets = Vec::new();
        let mut total = 0;
        let mut matched = 0;
        let mut consumed = 0u64;
        let mut carry = 0;
        let mut block = [0; 32 * 1024 + 3];
        loop {
            check_cancel(cancel)?;
            let n = file.read(&mut block[carry..]).map_err(io_message)?;
            let filled = carry + n;
            let valid = match std::str::from_utf8(&block[..filled]) {
                Ok(_) => filled,
                Err(error) if n != 0 && error.error_len().is_none() => error.valid_up_to(),
                Err(error) => return Err(invalid_utf8(error)),
            };
            for &byte in &block[..valid] {
                while matched != 0 && byte != pattern[matched] {
                    matched = prefix[matched - 1];
                }
                if byte == pattern[matched] {
                    matched += 1;
                }
                consumed += 1;
                if matched == pattern.len() {
                    if (first..first + HIT_WINDOW).contains(&total) {
                        offsets.push(consumed - matched as u64);
                    }
                    matched = 0;
                    total += 1;
                }
            }
            if n == 0 {
                break;
            }
            block.copy_within(valid..filled, 0);
            carry = filled - valid;
        }
        Ok((total, offsets))
    })?;
    Ok(Search {
        query,
        total,
        selected,
        first,
        offsets,
    })
}

fn prefix_table(pattern: &[u8]) -> Vec<usize> {
    let mut prefix = vec![0; pattern.len()];
    let mut matched = 0;
    for index in 1..pattern.len() {
        while matched != 0 && pattern[index] != pattern[matched] {
            matched = prefix[matched - 1];
        }
        if pattern[index] == pattern[matched] {
            matched += 1;
        }
        prefix[index] = matched;
    }
    prefix
}

fn io_message(error: std::io::Error) -> String {
    error.to_string()
}

fn invalid_utf8(_: std::str::Utf8Error) -> String {
    tr(
        "Das Ergebnis ist kein gültiges UTF-8.",
        "The result is not valid UTF-8.",
    )
    .into()
}

fn check_cancel(cancel: &AtomicBool) -> Result<(), String> {
    if cancel.load(Ordering::Acquire) {
        return Err(tr("Lesen abgebrochen.", "Read cancelled.").into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{model, read_output};
    use gtk::glib;
    use std::{
        ffi::CString,
        fs,
        os::unix::{ffi::OsStrExt, fs::symlink},
        path::PathBuf,
    };

    struct Fixture {
        root: PathBuf,
        file: model::OutputFile,
    }

    impl Fixture {
        fn new(data: &[u8]) -> Self {
            let root = std::env::temp_dir()
                .canonicalize()
                .unwrap()
                .join(format!("pmt-preview-{}", glib::uuid_string_random()));
            fs::create_dir(&root).unwrap();
            let path = root.join("output.md");
            fs::write(&path, data).unwrap();
            let mut checksum = glib::Checksum::new(glib::ChecksumType::Sha256).unwrap();
            checksum.update(data);
            let result = serde_json::json!({
                "outputDirectory": root,
                "markdownFile": path,
                "outputFiles": [{
                    "path": "output.md", "byteCount": data.len(), "sha256": checksum.string().unwrap()
                }]
            });
            Self {
                root,
                file: model::outputs(&result).remove(0),
            }
        }

        fn snapshot(&self) -> Snapshot {
            read_output::read(&self.file, 8 * 1024 * 1024, false, &AtomicBool::new(false)).unwrap()
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    #[test]
    fn large_result_sections_cover_exact_bytes_and_search_crosses_reader_blocks() {
        let start = 2 * 1024 * 1024 + SECTION_BYTES as usize - 2;
        let mut input = "a".repeat(start);
        input.push_str("🦊Finalfündig");
        input.push_str(&"b".repeat(9000));
        let fixture = Fixture::new(input.as_bytes());
        let snapshot = fixture.snapshot();
        let cancel = AtomicBool::new(false);
        let mut reassembled = String::new();
        let count = section(&snapshot, 0, &cancel).unwrap().count;
        for index in 0..count {
            let page = section(&snapshot, index, &cancel).unwrap();
            assert!(page.text.len() <= SECTION_BYTES as usize + 3);
            assert_eq!(page.byte_start, reassembled.len() as u64);
            reassembled.push_str(&page.text);
        }
        assert_eq!(reassembled, input);
        let result = find(&snapshot, "🦊Finalfündig".into(), 0, &cancel).unwrap();
        assert_eq!(result.total, 1);
        assert_eq!(result.hit(), Some(start as u64));
        let excerpt =
            section_for_search(&snapshot, start as u64 / SECTION_BYTES, &result, &cancel).unwrap();
        let selection = excerpt.match_offsets(&result).unwrap();
        let visible = excerpt
            .text
            .chars()
            .skip(selection.start as usize)
            .take(selection.len())
            .collect::<String>();
        assert_eq!(visible, result.query);
    }

    #[test]
    fn bounded_hits_can_navigate_to_later_windows() {
        let input = "eine Nadel\n".repeat(1040);
        let fixture = Fixture::new(input.as_bytes());
        let snapshot = fixture.snapshot();
        let cancel = AtomicBool::new(false);
        let first = find(&snapshot, "Nadel".into(), 0, &cancel).unwrap();
        assert_eq!(first.total, 1040);
        assert_eq!(first.offsets.len(), HIT_WINDOW);
        assert!(first.at(512).is_none());
        let target = find(&snapshot, "Nadel".into(), 1039, &cancel).unwrap();
        let expected = 1039 * "eine Nadel\n".len() + "eine ".len();
        assert_eq!(target.hit(), Some(expected as u64));
        assert_eq!(target.total, 1040);
    }

    #[test]
    fn invalid_utf8_is_rejected_by_preview_and_search() {
        let fixture = Fixture::new(b"valid \xf0\x9f");
        let snapshot = fixture.snapshot();
        let cancel = AtomicBool::new(false);
        assert!(section(&snapshot, 0, &cancel).is_err());
        assert!(find(&snapshot, "valid".into(), 0, &cancel).is_err());
    }

    #[test]
    fn no_result_after_file_replacement_hard_link_symlink_or_fifo() {
        let fixture = Fixture::new(b"original");
        let snapshot = fixture.snapshot();
        let cancel = AtomicBool::new(false);
        let held = fixture.root.join("held");
        let path = &fixture.file.path;
        fs::hard_link(path, &held).unwrap();
        assert!(section(&snapshot, 0, &cancel).is_err());
        assert!(find(&snapshot, "original".into(), 0, &cancel).is_err());
        assert!(read_output::read(&fixture.file, 1024, false, &cancel).is_err());
        fs::remove_file(&held).unwrap();
        let snapshot = fixture.snapshot();
        let old = fixture.root.join("old");
        fs::rename(path, &old).unwrap();
        fs::write(path, b"original").unwrap();
        assert!(section(&snapshot, 0, &cancel).is_err());

        fs::remove_file(path).unwrap();
        symlink(&old, path).unwrap();
        assert!(section(&snapshot, 0, &cancel).is_err());
        fs::remove_file(path).unwrap();
        let c_path = CString::new(path.as_os_str().as_bytes()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(c_path.as_ptr(), 0o600) }, 0);
        assert!(find(&snapshot, "original".into(), 0, &cancel).is_err());
    }
}
