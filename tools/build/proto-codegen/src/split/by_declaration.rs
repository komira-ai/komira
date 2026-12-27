//! A generated module written as two files per declaration and a facade.
//!
//! [`split_file`](super::split_file) cuts a module by size, so an added
//! declaration moves the cuts after it, and the digest of the input in every
//! header changes every file. Two changes that each add something to one
//! `.proto` then conflict in every file, and in a package's lock, which holds
//! a line with the sha256 of each file, sorted by path: git also refuses two
//! changes of neighbouring lines.
//!
//! [`split_by_declaration`] writes files that hold only what their own
//! declaration needs. For a declaration `X` of the module `m`:
//!
//! * `_parts/m__X_decl.mojo` holds `X` and imports what `X` uses.
//! * `_parts/m__X_next.mojo` re-exports `X` and, through the `_next` file of
//!   the declaration after it in the order of the `_decl` files' paths, every
//!   later one. It changes only when the declaration after `X` is added or
//!   removed.
//!
//! The `_next` file of `X` sorts directly after its `_decl` file, and so
//! between the `_decl` files of two declarations, whose lock lines are then not
//! neighbours. The exception is a name that is another's, `_` and a rest that
//! sorts between `decl` and `next`, such as a message `e` nested in `X`: the
//! files of `X_e` stand between the two of `X`, and the lock lines of `X_decl`
//! and `X_e_decl` are neighbours. Changes of those two conflict in the lock; a
//! nested message whose name starts with a capital is not affected.
//!
//! `m.mojo` keeps the module's documentation and re-exports everything through
//! the first `_next` file, so it names no other declaration. No header holds a
//! digest of the input ([`without_digests`]).
//!
//! So a changed declaration changes one file, and an added one adds two files
//! and changes the `_next` file of the declaration before it (`m.mojo`, when it
//! is the first).

use std::collections::{BTreeMap, BTreeSet};

use super::{join, line_count, split_path, Emitted, Module, SplitError, Unit, MAX_FILE_LINES, PARTS_DIR};
use crate::header::without_digests;

/// `text`, the module to be written at `path`, as the facade at `path` and the
/// two files of each declaration, in name order. A module that declares
/// nothing is the facade alone.
pub fn split_by_declaration(path: &str, text: &str) -> Result<Vec<Emitted>, SplitError> {
    let mut module = Module::parse(text)?;
    let (dir, stem) = split_path(path);
    // The prelude starts with the header, when there is a statement after it.
    let in_header = module.header.len();
    for line in module.header.iter_mut().chain(module.prelude.iter_mut().take(in_header)) {
        *line = without_digests(line);
    }
    if let Some(u) = module.units.iter().find(|u| u.name.starts_with('_')) {
        return Err(SplitError::PrivateName(u.name.clone()));
    }
    let mut spelled: BTreeMap<String, &str> = BTreeMap::new();
    for u in &module.units {
        if let Some(first) = spelled.insert(u.name.to_lowercase(), &u.name) {
            return Err(SplitError::SameFileName(first.to_string(), u.name.clone()));
        }
    }

    // The order of the `_decl` files' paths, which is not the order of the names:
    // `AbC_decl` and `Ab_C_decl` sort before `Ab_decl`.
    let mut units: Vec<&Unit> = module.units.iter().collect();
    units.sort_by_key(|u| format!("{}_decl", u.name));

    let mut facade = module.prelude.clone();
    if let Some(first) = units.first() {
        facade.push(String::new());
        facade.push(format!(
            "# Every declaration of `{stem}` is in a file of its own under `{PARTS_DIR}/`; this module"
        ));
        facade.push("# re-exports each, so an import from this module names what it always did.".to_string());
        facade.push(format!("from .{PARTS_DIR}.{stem}__{}_next import *", first.name));
    }
    facade.extend(module.epilogue.iter().cloned());
    let mut files = vec![Emitted { path: path.to_string(), text: join(&facade) }];

    for (i, u) in units.iter().enumerate() {
        let name = &u.name;
        let mut out = module.header.clone();
        out.push(format!("# `{name}` of `{stem}`. Import it from `{stem}`, which re-exports it."));
        let refs: BTreeSet<&str> = u.refs.iter().map(String::as_str).collect();
        let siblings = units
            .iter()
            .filter(|v| v.name != *name && refs.contains(v.name.as_str()))
            .map(|v| format!("from .{stem}__{0}_decl import {0}", v.name))
            .collect();
        let text = module.finish_part(out, &refs, siblings, &[u]);
        if line_count(&text) >= MAX_FILE_LINES {
            return Err(SplitError::DeclarationTooLarge { name: name.clone(), lines: u.lines() });
        }
        files.push(Emitted { path: format!("{dir}{PARTS_DIR}/{stem}__{name}_decl.mojo"), text });

        let mut out = module.header.clone();
        out.push(format!("# Re-exports `{name}` of `{stem}` and every declaration after it in name order."));
        out.push(String::new());
        out.push(format!("from .{stem}__{name}_decl import {name}"));
        if let Some(next) = units.get(i + 1) {
            out.push(format!("from .{stem}__{}_next import *", next.name));
        }
        files.push(Emitted { path: format!("{dir}{PARTS_DIR}/{stem}__{name}_next.mojo"), text: join(&out) });
    }
    Ok(files)
}

#[cfg(test)]
mod tests;
