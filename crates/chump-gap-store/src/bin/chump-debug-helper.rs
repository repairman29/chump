//! `chump-debug-helper --smoke` (INFRA-1652): print the last claim's outcome/cost/failure class.
fn main() {
    let ambient = std::env::var("CHUMP_LOCK_DIR")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| std::path::PathBuf::from(".chump-locks"))
        .join("ambient.jsonl");
    match chump_gap_store::last_claim_completed_summary(&ambient) {
        Some(s) => println!("{s}"),
        None => println!("no ClaimCompleted event found in {}", ambient.display()),
    }
}
