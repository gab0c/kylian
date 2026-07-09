use std::{env, fs};

use local_dictation_backend::config::{expand_path, validate_language, AppConfig};
use serial_test::serial;

#[test]
fn defaults_are_valid() {
    let mut config = AppConfig::default();
    config.validate().unwrap();
    assert_eq!(config.server.host, "127.0.0.1");
    assert_eq!(config.server.port, 8787);
}

#[test]
fn missing_default_config_is_allowed() {
    let config = AppConfig::load_from_optional_file(None, false).unwrap();
    assert_eq!(config.server.port, 8787);
}

#[test]
fn explicit_missing_config_fails() {
    let path = std::path::PathBuf::from("/tmp/local-dictation-definitely-missing.toml");
    let err = AppConfig::load_from_optional_file(Some(path), true).unwrap_err();
    assert!(err.to_string().contains("does not exist"));
}

#[test]
fn toml_file_overrides_defaults() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("config.toml");
    fs::write(
        &path,
        r#"
        [server]
        port = 9000

        [rewrite]
        enabled = false
        "#,
    )
    .unwrap();
    let config = AppConfig::load_from_optional_file(Some(path), true).unwrap();
    assert_eq!(config.server.port, 9000);
    assert!(!config.rewrite.enabled);
}

#[test]
fn rejects_non_loopback_ollama_url() {
    let mut config = AppConfig::default();
    config.rewrite.base_url = "http://example.com:11434".to_string();
    assert!(config.validate().is_err());
}

#[test]
fn validates_language_contract() {
    assert!(validate_language("en").is_ok());
    assert!(validate_language("eng").is_ok());
    assert!(validate_language("auto").is_ok());
    assert!(validate_language("EN").is_err());
    assert!(validate_language("english").is_err());
}

#[test]
fn expands_home_paths() {
    let expanded = expand_path("~/example");
    assert!(!expanded.starts_with("~/"));
}

#[test]
#[serial]
fn env_overrides_are_supported_through_load() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("config.toml");
    fs::write(&path, "").unwrap();
    env::set_var("LOCAL_DICTATION_CONFIG", &path);
    env::set_var("LOCAL_DICTATION_PORT", "8788");
    let config = AppConfig::load().unwrap();
    env::remove_var("LOCAL_DICTATION_PORT");
    env::remove_var("LOCAL_DICTATION_CONFIG");
    assert_eq!(config.server.port, 8788);
}
