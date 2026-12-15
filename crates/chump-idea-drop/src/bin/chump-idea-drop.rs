//! `chump-idea-drop "<one sentence>" --cite <citation>` — record an idea in
//! one call (EFFECTIVE-392 AC1/AC2). `chump-idea-drop list [status]` shows
//! the queue (default: pending).

use chump_idea_drop::{drop_idea, lookup_by_status, open_db};

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("list") {
        let status = args.get(1).map(String::as_str).unwrap_or("pending");
        let conn = open_db()?;
        for i in lookup_by_status(&conn, status)? {
            println!("{}\t{}\t{}\t{}", i.id, i.created_at, i.citation, i.sentence);
        }
        return Ok(());
    }
    let mut sentence = None;
    let mut cite = None;
    let mut positional_count = 0;
    let mut it = args.into_iter();
    while let Some(a) = it.next() {
        if a == "--cite" {
            cite = it.next();
        } else {
            positional_count += 1;
            if positional_count > 1 {
                eprintln!("usage: chump-idea-drop \"<one sentence>\" --cite <citation>\n       chump-idea-drop list [status]");
                eprintln!("error: only one positional argument (the sentence) is allowed");
                std::process::exit(2);
            }
            sentence = Some(a);
        }
    }
    let (Some(sentence), Some(cite)) = (sentence, cite) else {
        eprintln!("usage: chump-idea-drop \"<one sentence>\" --cite <citation>\n       chump-idea-drop list [status]");
        std::process::exit(2);
    };
    let id = drop_idea(&open_db()?, &sentence, &cite)?;
    println!("dropped idea #{id} (pending digest)");
    Ok(())
}
