use std::collections::BTreeSet;
use std::process::Command;

#[test]
fn cold_boundary_review_matches_the_committed_sources() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    check_review(&root, "rust-shell-cold-boundary-review.json", 41, |path| {
        path.starts_with(".chezmoiscripts/") || (path.starts_with("modules/") && path.ends_with("/doctor.sh"))
    });
    check_review(&root, "rust-shell-tooling-boundary-review.json", 15, |path| {
        path.starts_with(".github/scripts/") || matches!(path, "scripts/benchmark-run.sh" | "scripts/proof.sh")
    });
    check_review(&root, "rust-setup-service-boundary-review.json", 21, |path| {
        matches!(path, "lib/apply-defaults.sh" | "lib/brew-cask-adoption.sh" | "lib/mac-baseline.sh" | "lib/launchagent-args.sh" | "lib/launchagent-duplicates.sh" | "macos-apps.sh")
    });
    check_review(&root, "rust-plugin-workspace-boundary-review.json", 10, |path| {
        matches!(path, "lib/plugin-extensions.sh" | "lib/plugin.sh" | "lib/weekly-metrics.sh" | "lib/workspace-discovery.sh")
    });
    check_review(&root, "rust-safety-boundary-review.json", 2, |path| {
        matches!(path, "lib/gh-public-leak.sh" | "lib/secret-scan.sh")
    });
}

#[test]
#[should_panic(expected = "fixture.json: README.md bytes 1-12")]
fn stale_review_names_the_receipt_source_and_range() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let entry = serde_json::json!({
        "path": "README.md", "source_object": "stale", "start": 1, "end": 12,
        "owner": "dotfiles", "state": "exception", "reason": "fixture exception"
    });
    check_entries(&root, "fixture.json", &[entry], |_| true);
}

fn check_review(root: &std::path::Path, name: &str, expected: usize, valid_path: impl Fn(&str) -> bool) {
    let review: serde_json::Value = serde_json::from_slice(
        &std::fs::read(root.join("tests/fixtures/migration-receipts").join(name)).unwrap(),
    ).unwrap();
    let entries = review["entries"].as_array().unwrap();
    assert_eq!(entries.len(), expected);
    check_entries(root, name, entries, valid_path);
}

fn check_entries(root: &std::path::Path, name: &str, entries: &[serde_json::Value], valid_path: impl Fn(&str) -> bool) {
    let mut seen = BTreeSet::new();
    let mut stale = Vec::new();
    for entry in entries {
        let path = entry["path"].as_str().unwrap();
        let object = entry["source_object"].as_str().unwrap();
        let start = entry["start"].as_u64().unwrap() as usize;
        let end = entry["end"].as_u64().unwrap() as usize;
        assert!(valid_path(path));
        assert_eq!(entry["owner"], "dotfiles");
        assert_eq!(entry["state"], "exception");
        assert!(entry["reason"].as_str().unwrap().contains("exception"));
        assert!(seen.insert((path.to_owned(), start, end)));
        let actual = Command::new("git").current_dir(&root).args(["rev-parse", &format!("HEAD:{path}")]).output().unwrap();
        assert!(actual.status.success(), "{name}: cannot read HEAD:{path} bytes {start}-{end}");
        let current = String::from_utf8(actual.stdout).unwrap();
        if current.trim() != object {
            stale.push(format!("{name}: {path} bytes {start}-{end} pins {object}, HEAD has {}", current.trim()));
            continue;
        }
        let blob = Command::new("git").current_dir(&root).args(["cat-file", "blob", object]).output().unwrap();
        assert!(blob.status.success());
        assert!(start < end && end <= blob.stdout.len());
    }
    assert!(stale.is_empty(), "{}\nReview each program and update its source_object, start and end.", stale.join("\n"));
}
