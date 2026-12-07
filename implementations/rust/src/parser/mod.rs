pub(crate) mod bracketed;
pub(crate) mod line;

use crate::lexer::{Line, LogicalLine};

/// A structurally positioned candidate. Trivia is available through the
/// physical and logical spans, so this layer does not guess whether a nested
/// block is an object, an array, a table, or literal text.
#[derive(Debug)]
pub(crate) struct Candidate {
    pub(crate) head: usize,
    pub(crate) block: std::ops::Range<usize>,
    pub(crate) children: Vec<Candidate>,
}

pub(crate) fn candidates(logical: &[LogicalLine<'_>], physical: &[Line<'_>]) -> Vec<Candidate> {
    let mut candidates = Vec::new();
    let mut ancestors: Vec<Candidate> = Vec::new();
    for (index, line) in logical.iter().enumerate() {
        if line.text.is_empty() {
            continue;
        }
        let indent = physical[line.physical.start].indent;
        while matches!(
            ancestors.last(),
            Some(parent) if physical[logical[parent.head].physical.start].indent >= indent
        ) {
            attach(&mut ancestors, &mut candidates, index);
        }
        ancestors.push(Candidate {
            head: index,
            block: index + 1..index + 1,
            children: Vec::new(),
        });
    }
    while !ancestors.is_empty() {
        attach(&mut ancestors, &mut candidates, logical.len());
    }
    candidates
}

fn attach(ancestors: &mut Vec<Candidate>, roots: &mut Vec<Candidate>, end: usize) {
    let mut child = ancestors.pop().expect("nonempty pending lines");
    if !child.children.is_empty() {
        child.block.end = end;
    }
    if let Some(parent) = ancestors.last_mut() {
        parent.children.push(child);
    } else {
        roots.push(child);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lexer::{logical_lines, physical_lines};

    #[test]
    fn groups_child_candidates_without_committing_to_a_form() {
        let physical =
            physical_lines("address\n  # note\n  zip 10115\n  geo\n    lat 52.53\n\nname Anna")
                .unwrap();
        let logical = logical_lines(&physical);
        let document = candidates(&logical, &physical);
        assert_eq!(document.len(), 2);
        let address = &document[0];
        assert_eq!(address.head, 0);
        assert_eq!(address.block, 1..6);
        assert_eq!(
            address
                .children
                .iter()
                .map(|line| line.head)
                .collect::<Vec<_>>(),
            [2, 3]
        );
        assert_eq!(address.children[1].children[0].head, 4);
        assert_eq!(document[1].head, 6);
    }
}
