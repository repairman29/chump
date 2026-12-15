//! Integration tests for the `chump-idea-drop` binary.
//! These tests pin the exit codes and behaviors that the review identified as uncaught mutants.

use std::env;
use std::path::PathBuf;
use std::process::Command;

fn get_binary_path() -> PathBuf {
    PathBuf::from(env!("CARGO_BIN_EXE_chump-idea-drop"))
}

fn get_migrations_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../migrations/dropped_ideas_v1.sql")
}

#[test]
fn cli_exit_code_2_when_cite_is_missing() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    let output = Command::new(get_binary_path())
        .arg("my sentence")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .output()
        .expect("failed to run binary");

    assert_eq!(
        output.status.code(),
        Some(2),
        "Expected exit code 2 when --cite is missing, got {:?}. stderr: {}",
        output.status.code(),
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_exit_code_2_when_sentence_is_missing() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    let output = Command::new(get_binary_path())
        .arg("--cite")
        .arg("my-citation")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .output()
        .expect("failed to run binary");

    assert_eq!(
        output.status.code(),
        Some(2),
        "Expected exit code 2 when sentence is missing, got {:?}. stderr: {}",
        output.status.code(),
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_exit_code_2_when_cite_flag_has_no_value() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    let output = Command::new(get_binary_path())
        .arg("my sentence")
        .arg("--cite")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .output()
        .expect("failed to run binary");

    assert_eq!(
        output.status.code(),
        Some(2),
        "Expected exit code 2 when --cite has no value, got {:?}. stderr: {}",
        output.status.code(),
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_nonzero_exit_for_whitespace_only_sentence() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    let output = Command::new(get_binary_path())
        .arg("   ")
        .arg("--cite")
        .arg("my-citation")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .output()
        .expect("failed to run binary");

    // Should exit non-zero; the empty-sentence check in drop_idea returns an error
    // which propagates up with ? and becomes exit code 1
    assert!(
        !output.status.success(),
        "Expected non-zero exit for whitespace-only sentence, got exit code 0. stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn cli_success_stores_idea_in_db() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    let output = Command::new(get_binary_path())
        .arg("my test idea")
        .arg("--cite")
        .arg("test-session-123")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .env("CHUMP_IDEA_DROP_MIGRATION", get_migrations_path())
        .output()
        .expect("failed to run binary");

    assert!(
        output.status.success(),
        "Expected exit code 0 on success, got {:?}. stderr: {}",
        output.status.code(),
        String::from_utf8_lossy(&output.stderr)
    );

    // Verify the idea was stored in the database
    let conn = rusqlite::Connection::open(&db_path).expect("failed to open DB");
    let mut stmt = conn
        .prepare("SELECT sentence, citation, status FROM dropped_ideas WHERE citation = ?1")
        .unwrap();
    let rows: Vec<_> = stmt
        .query_map([&"test-session-123"], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
            ))
        })
        .unwrap()
        .collect::<std::result::Result<Vec<_>, _>>()
        .unwrap();

    assert_eq!(rows.len(), 1, "Expected exactly 1 row in database");
    assert_eq!(rows[0].0, "my test idea");
    assert_eq!(rows[0].1, "test-session-123");
    assert_eq!(rows[0].2, "pending");
}

#[test]
fn cli_refuses_multiple_positional_args_with_exit_code_2() {
    let tempdir = tempfile::tempdir().unwrap();
    let db_path = tempdir.path().join("ideas.db");

    // This is a regression test for the data loss bug where multiple positional
    // arguments silently overwrite the sentence. The binary should refuse this
    // case with exit code 2 to prevent data loss.

    let output = Command::new(get_binary_path())
        .arg("first")
        .arg("second")
        .arg("third")
        .arg("--cite")
        .arg("multi-arg-test")
        .env("CHUMP_IDEA_DROP_DB", &db_path)
        .env("CHUMP_IDEA_DROP_MIGRATION", get_migrations_path())
        .output()
        .expect("failed to run binary");

    assert_eq!(
        output.status.code(),
        Some(2),
        "Expected exit code 2 when multiple positional arguments are provided, got {:?}. stderr: {}",
        output.status.code(),
        String::from_utf8_lossy(&output.stderr)
    );
}
