//! Note and page bodies on the server.
//!
//! A note is an Automerge document with one text object at the root key
//! `text` (the same shape as WxCore's NoteDocument and the web's notes.js).
//! The server only needs to read the text, replace it the way an editor would
//! (as fine-grained text edits, so concurrent edits merge), create new notes,
//! and merge two copies.
//!
//! A page (docs/architecture.md, ### page) is an Automerge document whose
//! root key `block_map` maps each block's id to the block: `id`, `kind`
//! (text, divider, subtask, file, link, note), `position` (a fractional
//! index; blocks draw in position order) and `text` (an Automerge text
//! object, text blocks only) or `ref` (the row's id). A move only sets the
//! position, so a block is never copied. Pages from before (a root `blocks`
//! list) are read as they are and turned into a block map on their first
//! edit. Blocks and edit ops cross into Elixir as JSON (fixtures/pages.json
//! has both shapes, every op's rules, and merges).

mod fractional_index;

use automerge::{transaction::Transactable, AutoCommit, ObjId, ObjType, ReadDoc, ROOT};
use rustler::{Binary, Env, Error, NewBinary, NifResult};
use serde_json::{json, Value as Json};

fn text_obj(doc: &mut AutoCommit) -> Result<ObjId, automerge::AutomergeError> {
    match doc.get(ROOT, "text")? {
        Some((automerge::Value::Object(ObjType::Text), id)) => Ok(id),
        _ => doc.put_object(ROOT, "text", ObjType::Text),
    }
}

fn load(bytes: &[u8]) -> NifResult<AutoCommit> {
    if bytes.is_empty() {
        return Ok(AutoCommit::new());
    }
    AutoCommit::load(bytes).map_err(|e| Error::Term(Box::new(format!("load: {e}"))))
}

fn to_binary<'a>(env: Env<'a>, bytes: &[u8]) -> Binary<'a> {
    let mut out = NewBinary::new(env, bytes.len());
    out.as_mut_slice().copy_from_slice(bytes);
    out.into()
}

fn err<E: std::fmt::Display>(e: E) -> Error {
    Error::Term(Box::new(e.to_string()))
}

/// A new note body holding `text`.
#[rustler::nif]
fn new_doc<'a>(env: Env<'a>, text: String) -> NifResult<Binary<'a>> {
    let mut doc = AutoCommit::new();
    let id = doc.put_object(ROOT, "text", ObjType::Text).map_err(err)?;
    if !text.is_empty() {
        doc.update_text(&id, &text).map_err(err)?;
    }
    Ok(to_binary(env, &doc.save()))
}

/// The note's text.
#[rustler::nif]
fn text(body: Binary) -> NifResult<String> {
    let mut doc = load(body.as_slice())?;
    let id = text_obj(&mut doc).map_err(err)?;
    doc.text(&id).map_err(err)
}

/// Replaces the text with `new`, recorded as the smallest set of edits.
#[rustler::nif]
fn set_text<'a>(env: Env<'a>, body: Binary, new: String) -> NifResult<Binary<'a>> {
    let mut doc = load(body.as_slice())?;
    let id = text_obj(&mut doc).map_err(err)?;
    doc.update_text(&id, &new).map_err(err)?;
    Ok(to_binary(env, &doc.save()))
}

/// Both copies' changes in one document.
#[rustler::nif]
fn merge<'a>(env: Env<'a>, a: Binary, b: Binary) -> NifResult<Binary<'a>> {
    let mut doc = load(a.as_slice())?;
    let mut other = load(b.as_slice())?;
    doc.merge(&mut other).map_err(err)?;
    Ok(to_binary(env, &doc.save()))
}

// ── Pages ──────────────────────────────────────────────────────────────────

/// A page edit's failure: Automerge's, or a position that can't be made.
#[derive(Debug)]
struct PageError(String);

impl From<automerge::AutomergeError> for PageError {
    fn from(e: automerge::AutomergeError) -> Self {
        PageError(e.to_string())
    }
}

impl From<String> for PageError {
    fn from(e: String) -> Self {
        PageError(e)
    }
}

impl std::fmt::Display for PageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

type AmResult<T> = Result<T, PageError>;

const MAP_KEY: &str = "block_map";
const LEGACY_KEY: &str = "blocks";
const KINDS: [&str; 6] = ["text", "divider", "subtask", "file", "link", "note"];
const STYLES: [&str; 5] = ["heading", "subheading", "bullet", "number", "quote"];

/// The `block_map`, if the document has one.
fn block_map(doc: &AutoCommit) -> AmResult<Option<ObjId>> {
    match doc.get(ROOT, MAP_KEY)? {
        Some((automerge::Value::Object(ObjType::Map), id)) => Ok(Some(id)),
        _ => Ok(None),
    }
}

/// The `blocks` list pages had before `block_map`, if the document has one.
fn legacy_list(doc: &AutoCommit) -> AmResult<Option<ObjId>> {
    match doc.get(ROOT, LEGACY_KEY)? {
        Some((automerge::Value::Object(ObjType::List), id)) => Ok(Some(id)),
        _ => Ok(None),
    }
}

fn get_str(doc: &AutoCommit, obj: &ObjId, key: &str) -> AmResult<Option<String>> {
    Ok(match doc.get(obj, key)? {
        Some((v, _)) => v.as_str().map(|s| s.to_string()),
        None => None,
    })
}

fn map_at<P: Into<automerge::Prop>>(doc: &AutoCommit, obj: &ObjId, prop: P) -> AmResult<Option<ObjId>> {
    match doc.get(obj, prop)? {
        Some((automerge::Value::Object(ObjType::Map), id)) => Ok(Some(id)),
        _ => Ok(None),
    }
}

/// A block on the page: its map, id, kind and position.
struct Entry {
    map: ObjId,
    id: String,
    kind: String,
    position: String,
}

/// A map that reads as a block: an id and one of the kinds.
fn entry_of(doc: &AutoCommit, map: ObjId) -> AmResult<Option<Entry>> {
    let id = get_str(doc, &map, "id")?.unwrap_or_default();
    let kind = get_str(doc, &map, "kind")?.unwrap_or_default();
    if id.is_empty() || !KINDS.contains(&kind.as_str()) {
        return Ok(None);
    }
    let position = get_str(doc, &map, "position")?.unwrap_or_default();
    Ok(Some(Entry { map, id, kind, position }))
}

/// The blocks in order: by position (bytewise), then id. In `block_map` an
/// entry whose key isn't its block's id isn't read; in a legacy list, two
/// with one id (a move there copies) read once, the first. As WxCore's
/// PageDocument.
fn ordered(doc: &AutoCommit) -> AmResult<Vec<Entry>> {
    let mut out = Vec::new();
    if let Some(m) = block_map(doc)? {
        for key in doc.keys(&m).collect::<Vec<_>>() {
            if let Some(map) = map_at(doc, &m, key.as_str())? {
                if let Some(e) = entry_of(doc, map)? {
                    if e.id == key {
                        out.push(e);
                    }
                }
            }
        }
        out.sort_by(|a, b| (a.position.as_bytes(), a.id.as_bytes()).cmp(&(b.position.as_bytes(), b.id.as_bytes())));
    } else if let Some(list) = legacy_list(doc)? {
        let mut seen = std::collections::HashSet::new();
        for i in 0..doc.length(&list) {
            if let Some(map) = map_at(doc, &list, i)? {
                if let Some(e) = entry_of(doc, map)? {
                    if seen.insert(e.id.clone()) {
                        out.push(e);
                    }
                }
            }
        }
    }
    Ok(out)
}

/// The block with this id, if it's in the block map.
fn entry(doc: &AutoCommit, m: &ObjId, id: &Option<String>) -> AmResult<Option<Entry>> {
    let Some(id) = id else { return Ok(None) };
    let Some(map) = map_at(doc, m, id.as_str())? else { return Ok(None) };
    Ok(entry_of(doc, map)?.filter(|e| &e.id == id))
}

/// The block map, made (from the legacy list, if there is one) when the page has none.
fn ensure_map(doc: &mut AutoCommit) -> AmResult<ObjId> {
    if let Some(m) = block_map(doc)? {
        return Ok(m);
    }
    let old = ordered(doc)?.iter().map(|e| block_json(doc, &e.map)).collect::<AmResult<Vec<_>>>()?;
    let m = doc.put_object(ROOT, MAP_KEY, ObjType::Map)?;
    let mut position: Option<String> = None;
    for block in &old {
        let p = fractional_index::key_between(position.as_deref(), None)?;
        write_block(doc, &m, block, &p)?;
        position = Some(p);
    }
    if legacy_list(doc)?.is_some() {
        doc.delete(ROOT, LEGACY_KEY)?;
    }
    Ok(m)
}

/// The blocks in order, every position valid and after the one before (two
/// blocks put in one place on two devices at once share a position; the
/// later one moves just after the other).
fn repaired(doc: &mut AutoCommit) -> AmResult<Vec<Entry>> {
    let mut entries = ordered(doc)?;
    let mut previous: Option<String> = None;
    for i in 0..entries.len() {
        let after_previous = |p: &str, previous: &Option<String>| previous.as_deref().map_or(true, |q| q.as_bytes() < p.as_bytes());
        let p = entries[i].position.clone();
        if fractional_index::valid(&p) && after_previous(&p, &previous) {
            previous = Some(p);
            continue;
        }
        let next = entries[i + 1..]
            .iter()
            .find(|e| fractional_index::valid(&e.position) && after_previous(&e.position, &previous))
            .map(|e| e.position.clone());
        let fixed = fractional_index::key_between(previous.as_deref(), next.as_deref())?;
        doc.put(&entries[i].map, "position", fixed.as_str())?;
        entries[i].position = fixed.clone();
        previous = Some(fixed);
    }
    Ok(entries)
}

/// A position just after `after` (none: the start; a block that isn't
/// there: the end), leaving out `moving`.
fn position_after(doc: &mut AutoCommit, after: &Option<String>, moving: Option<&str>) -> AmResult<String> {
    let entries: Vec<Entry> = repaired(doc)?.into_iter().filter(|e| Some(e.id.as_str()) != moving).collect();
    let Some(after) = after else {
        return Ok(fractional_index::key_between(None, entries.first().map(|e| e.position.as_str()))?);
    };
    match entries.iter().position(|e| &e.id == after) {
        Some(i) => Ok(fractional_index::key_between(Some(&entries[i].position), entries.get(i + 1).map(|e| e.position.as_str()))?),
        None => Ok(fractional_index::key_between(entries.last().map(|e| e.position.as_str()), None)?),
    }
}

/// The block's text object, if it has one.
fn text_of(doc: &AutoCommit, block: &ObjId) -> AmResult<Option<ObjId>> {
    match doc.get(block, "text")? {
        Some((automerge::Value::Object(ObjType::Text), id)) => Ok(Some(id)),
        _ => Ok(None),
    }
}

fn block_text(doc: &AutoCommit, block: &ObjId) -> AmResult<String> {
    match text_of(doc, block)? {
        Some(t) => Ok(doc.text(&t)?),
        None => Ok(String::new()),
    }
}

/// The text's marks that are on (bold, italic, code…), each name's ranges
/// joined, sorted by start then name: `[{name, start, end}]`.
fn marks_json(doc: &AutoCommit, text: &ObjId) -> AmResult<Vec<Json>> {
    let mut ranges: Vec<(String, usize, usize)> = Vec::new();
    for m in doc.marks(text)? {
        let on = !matches!(m.value, automerge::ScalarValue::Null | automerge::ScalarValue::Boolean(false));
        if on && m.end > m.start {
            ranges.push((m.name.to_string(), m.start, m.end));
        }
    }
    ranges.sort_by(|a, b| (a.0.as_str(), a.1).cmp(&(b.0.as_str(), b.1)));
    let mut joined: Vec<(String, usize, usize)> = Vec::new();
    for (name, start, end) in ranges {
        match joined.last_mut() {
            Some(last) if last.0 == name && start <= last.2 => last.2 = last.2.max(end),
            _ => joined.push((name, start, end)),
        }
    }
    joined.sort_by(|a, b| (a.1, a.0.as_str()).cmp(&(b.1, b.0.as_str())));
    Ok(joined.into_iter().map(|(name, start, end)| json!({"name": name, "start": start, "end": end})).collect())
}

/// The block as JSON: `{id, kind, text, style?, marks?}` for text blocks,
/// `{id, kind}` for a divider, `{id, kind, ref}` for the rest.
fn block_json(doc: &AutoCommit, block: &ObjId) -> AmResult<Json> {
    let id = get_str(doc, block, "id")?.unwrap_or_default();
    let kind = get_str(doc, block, "kind")?.unwrap_or_default();
    match kind.as_str() {
        "text" => {
            let mut out = json!({"id": id, "kind": kind, "text": block_text(doc, block)?});
            if let Some(style) = get_str(doc, block, "style")? {
                out["style"] = json!(style);
            }
            if let Some(t) = text_of(doc, block)? {
                let marks = marks_json(doc, &t)?;
                if !marks.is_empty() {
                    out["marks"] = Json::Array(marks);
                }
            }
            Ok(out)
        }
        "divider" => Ok(json!({"id": id, "kind": kind})),
        _ => {
            let r = get_str(doc, block, "ref")?.unwrap_or_default();
            Ok(json!({"id": id, "kind": kind, "ref": r}))
        }
    }
}

/// Marks `start..end` of a text with `name` (on) or clears it (off). Marks
/// don't grow when someone types at their end.
fn set_mark(doc: &mut AutoCommit, text: &ObjId, name: &str, start: usize, end: usize, on: bool) -> AmResult<()> {
    let len = doc.length(text);
    let (start, end) = (start.min(len), end.min(len));
    if start >= end {
        return Ok(());
    }
    if on {
        doc.mark(text, automerge::marks::Mark::new(name.to_string(), true, start, end), automerge::marks::ExpandMark::None)?;
    } else {
        doc.unmark(text, name, start, end, automerge::marks::ExpandMark::None)?;
    }
    Ok(())
}

/// Puts JSON marks (`[{name, start, end}]`) on a text, shifted by `offset`.
fn put_marks(doc: &mut AutoCommit, text: &ObjId, marks: &[Json], offset: usize) -> AmResult<()> {
    for m in marks {
        let name = m.get("name").and_then(|v| v.as_str()).unwrap_or("");
        let start = m.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        let end = m.get("end").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        if ["bold", "italic", "code", "underline"].contains(&name) {
            set_mark(doc, text, name, start + offset, end + offset, true)?;
        }
    }
    Ok(())
}

/// Whether an insert or append adds this block: one of the kinds, with an id that isn't
/// on the page yet (an op applied twice adds nothing, as WxCore's PageDocument does).
fn insertable(doc: &AutoCommit, m: &ObjId, block: &Json) -> AmResult<bool> {
    let id = block.get("id").and_then(|v| v.as_str()).unwrap_or("");
    let kind = block.get("kind").and_then(|v| v.as_str()).unwrap_or("");
    Ok(!id.is_empty() && KINDS.contains(&kind) && doc.get(m, id)?.is_none())
}

/// Writes a block (JSON) as a new map in the block map at `position`.
fn write_block(doc: &mut AutoCommit, m: &ObjId, block: &Json, position: &str) -> AmResult<()> {
    let s = |k: &str| block.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let (id, kind) = (s("id"), s("kind"));
    let map = doc.put_object(m, id.as_str(), ObjType::Map)?;
    doc.put(&map, "id", id.as_str())?;
    doc.put(&map, "kind", kind.as_str())?;
    doc.put(&map, "position", position)?;
    match kind.as_str() {
        "text" => {
            let t = doc.put_object(&map, "text", ObjType::Text)?;
            let text = s("text");
            if !text.is_empty() {
                doc.update_text(&t, &text)?;
            }
            if let Some(style) = block.get("style").and_then(|v| v.as_str()).filter(|s| STYLES.contains(s)) {
                doc.put(&map, "style", style)?;
            }
            if let Some(marks) = block.get("marks").and_then(|v| v.as_array()) {
                put_marks(doc, &t, marks, 0)?;
            }
        }
        "divider" => {}
        _ => doc.put(&map, "ref", s("ref"))?,
    }
    Ok(())
}

/// After a remove at `index`: the run of text blocks side by side there
/// joins into the first of them: the texts that aren't empty, newlines
/// between, the first one's style, the others' marks moved with their text.
/// After a remove at `index`: of the text blocks side by side there, neighbours with the same
/// style join into the first of them (WxCore `PageText.runs`). A heading never takes in a list,
/// nor a list the writing after it: a join keeps only the first block's style.
fn join_run(doc: &mut AutoCommit, m: &ObjId, index: usize) -> AmResult<()> {
    let all = ordered(doc)?;
    let (mut start, mut end) = (index, index);
    while start > 0 && all[start - 1].kind == "text" {
        start -= 1;
    }
    while end < all.len() && all[end].kind == "text" {
        end += 1;
    }
    let mut styles = Vec::with_capacity(end - start);
    for e in &all[start..end] {
        styles.push(get_str(doc, &e.map, "style")?.filter(|s| STYLES.contains(&s.as_str())));
    }
    let mut first = start;
    while first < end {
        let mut next = first + 1;
        while next < end && styles[next - start] == styles[first - start] {
            next += 1;
        }
        if next - first > 1 {
            join(doc, m, &all[first..next])?;
        }
        first = next;
    }
    Ok(())
}

/// Joins text blocks side by side into the first: its style stays.
fn join(doc: &mut AutoCommit, m: &ObjId, blocks: &[Entry]) -> AmResult<()> {
    let head = blocks[0].map.clone();
    let head_text = match text_of(doc, &head)? {
        Some(t) => t,
        None => doc.put_object(&head, "text", ObjType::Text)?,
    };
    for next in &blocks[1..] {
        let words = block_text(doc, &next.map)?;
        if !words.is_empty() {
            let marks = match text_of(doc, &next.map)? {
                Some(t) => marks_json(doc, &t)?,
                None => vec![],
            };
            let len = doc.length(&head_text);
            let (insert, offset) = if len == 0 { (words, 0) } else { (format!("\n{words}"), len + 1) };
            doc.splice_text(&head_text, len, 0, &insert)?;
            put_marks(doc, &head_text, &marks, offset)?;
        }
        doc.delete(m, next.id.as_str())?;
    }
    Ok(())
}

fn set_block_text(doc: &mut AutoCommit, block: &ObjId, text: &str) -> AmResult<()> {
    let t = match text_of(doc, block)? {
        Some(t) => t,
        None => doc.put_object(block, "text", ObjType::Text)?,
    };
    doc.update_text(&t, text)?;
    Ok(())
}

/// Applies one op (fixtures/pages.json, `edits`). An op naming a block that
/// isn't there does nothing; insert (and move) after one that isn't there go
/// at the end.
fn apply_op(doc: &mut AutoCommit, op: &Json) -> AmResult<()> {
    let s = |k: &str| op.get(k).and_then(|v| v.as_str()).map(|v| v.to_string());
    let m = ensure_map(doc)?;
    let text_block = |doc: &AutoCommit| -> AmResult<Option<Entry>> { Ok(entry(doc, &m, &s("block"))?.filter(|e| e.kind == "text")) };

    match s("op").as_deref() {
        Some("set_text") => {
            if let Some(e) = text_block(doc)? {
                set_block_text(doc, &e.map, &s("text").unwrap_or_default())?;
            }
        }
        Some("insert") => {
            if let Some(block) = op.get("block") {
                if insertable(doc, &m, block)? {
                    let p = position_after(doc, &s("after"), None)?;
                    write_block(doc, &m, block, &p)?;
                }
            }
        }
        Some("append") => {
            if let Some(blocks) = op.get("blocks").and_then(|b| b.as_array()) {
                for block in blocks {
                    if insertable(doc, &m, block)? {
                        let last = repaired(doc)?.last().map(|e| e.position.clone());
                        let p = fractional_index::key_between(last.as_deref(), None)?;
                        write_block(doc, &m, block, &p)?;
                    }
                }
            }
        }
        Some("split") => {
            if let Some(e) = text_block(doc)? {
                set_block_text(doc, &e.map, &s("before").unwrap_or_default())?;
                let mut after = e.id.clone();
                if let Some(block) = op.get("insert").filter(|b| b.is_object()) {
                    if insertable(doc, &m, block)? {
                        let p = position_after(doc, &Some(after.clone()), None)?;
                        write_block(doc, &m, block, &p)?;
                    }
                    after = block.get("id").and_then(|v| v.as_str()).unwrap_or(&after).to_string();
                }
                let rest = json!({"id": s("after_id").unwrap_or_default(), "kind": "text", "text": s("after").unwrap_or_default()});
                if insertable(doc, &m, &rest)? {
                    let p = position_after(doc, &Some(after), None)?;
                    write_block(doc, &m, &rest, &p)?;
                }
            }
        }
        Some("remove") => {
            if let Some(e) = entry(doc, &m, &s("block"))? {
                if let Some(i) = ordered(doc)?.iter().position(|o| o.id == e.id) {
                    doc.delete(&m, e.id.as_str())?;
                    join_run(doc, &m, i)?;
                }
            }
        }
        Some("set_style") => {
            if let Some(e) = text_block(doc)? {
                match s("style") {
                    Some(style) if STYLES.contains(&style.as_str()) => doc.put(&e.map, "style", style)?,
                    Some(_) => {}
                    None => {
                        if doc.get(&e.map, "style")?.is_some() {
                            doc.delete(&e.map, "style")?
                        }
                    }
                }
            }
        }
        Some("mark") => {
            if let Some(e) = text_block(doc)? {
                if let (Some(t), Some(name)) = (text_of(doc, &e.map)?, s("name").filter(|n| ["bold", "italic", "code", "underline"].contains(&n.as_str()))) {
                    let n = |k: &str| op.get(k).and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let on = op.get("on").and_then(|v| v.as_bool()).unwrap_or(true);
                    set_mark(doc, &t, &name, n("start"), n("end"), on)?;
                }
            }
        }
        Some("move") => {
            let (id, after) = (s("block"), s("after"));
            if id.is_some() && id == after {
                return Ok(());
            }
            if let Some(e) = entry(doc, &m, &id)? {
                // Only the position changes: the block's map (and its text) stays put.
                let p = position_after(doc, &after, Some(e.id.as_str()))?;
                doc.put(&e.map, "position", p.as_str())?;
            }
        }
        Some("set_ref") => {
            if let Some(e) = entry(doc, &m, &s("block"))? {
                if e.kind != "text" && e.kind != "divider" {
                    doc.put(&e.map, "ref", s("ref").unwrap_or_default())?;
                }
            }
        }
        _ => {}
    }
    Ok(())
}

fn parse(json: &str) -> NifResult<Json> {
    serde_json::from_str(json).map_err(|e| Error::Term(Box::new(format!("json: {e}"))))
}

/// The page's blocks, in order, as a JSON array (no blocks: an empty page, `[]`).
#[rustler::nif(schedule = "DirtyCpu")]
fn page_blocks_json(body: Binary) -> NifResult<String> {
    let doc = load(body.as_slice())?;
    let out = ordered(&doc).and_then(|all| all.iter().map(|e| block_json(&doc, &e.map)).collect::<AmResult<Vec<_>>>()).map_err(err)?;
    Ok(Json::Array(out).to_string())
}

/// A new page body holding `blocks` (a JSON array of blocks).
#[rustler::nif(schedule = "DirtyCpu")]
fn page_new_json<'a>(env: Env<'a>, blocks: String) -> NifResult<Binary<'a>> {
    let blocks = parse(&blocks)?;
    let mut doc = AutoCommit::new();
    let m = doc.put_object(ROOT, MAP_KEY, ObjType::Map).map_err(err)?;
    let mut position: Option<String> = None;
    for block in blocks.as_array().into_iter().flatten() {
        if insertable(&doc, &m, block).map_err(err)? {
            let p = fractional_index::key_between(position.as_deref(), None).map_err(err)?;
            write_block(&mut doc, &m, block, &p).map_err(err)?;
            position = Some(p);
        }
    }
    Ok(to_binary(env, &doc.save()))
}

/// The page body with `ops` (a JSON array of edit ops) applied, in order.
#[rustler::nif(schedule = "DirtyCpu")]
fn page_apply_json<'a>(env: Env<'a>, body: Binary, ops: String) -> NifResult<Binary<'a>> {
    let ops = parse(&ops)?;
    let mut doc = load(body.as_slice())?;
    for op in ops.as_array().into_iter().flatten() {
        apply_op(&mut doc, op).map_err(err)?;
    }
    Ok(to_binary(env, &doc.save()))
}

rustler::init!("Elixir.Wx.Automerge");
