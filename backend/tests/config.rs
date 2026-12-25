use std::{env, ffi::OsString, fs};

use local_dictation_backend::config::{
    expand_path, validate_language, validate_ollama_model, AppConfig,
};
use serial_test::serial;

struct EnvVarGuard {
    name: &'static str,
    original: Option<OsString>,
}

impl EnvVarGuard {
    fn set(name: &'static str, value: impl AsRef<std::ffi::OsStr>) -> Self {
        let guard = Self {
            name,
            original: env::var_os(name),
        };
        env::set_var(name, value);
        guard
    }

    fn remove(name: &'static str) -> Self {
        let guard = Self {
            name,
            original: env::var_os(name),
        };
        env::remove_var(name);
        guard
    }
}

impl Drop for EnvVarGuard {
    fn drop(&mut self) {
        if let Some(value) = &self.original {
            env::set_var(self.name, value);
        } else {
            env::remove_var(self.name);
        }
    }
}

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
fn accepts_only_known_transcription_engines() {
    let mut config = AppConfig::default();
    config.transcription.default_language = "ja".to_string();
    assert!(config.validate().is_ok());
    config.transcription.engine = "cloud".to_string();
    assert!(config.validate().is_err());
}

#[test]
fn rejects_upload_limit_that_cannot_include_multipart_overhead() {
    let mut config = AppConfig::default();
    config.server.max_upload_bytes = u64::MAX;

    let error = config.validate().unwrap_err();
    assert!(error.to_string().contains("max_upload_bytes is too large"));
}

#[test]
fn rejects_upload_limit_above_operational_cap() {
    let mut config = AppConfig::default();
    config.server.max_upload_bytes = 100 * 1024 * 1024 + 1;

    let error = config.validate().unwrap_err();
    assert!(error.to_string().contains("must not exceed 104857600"));
}

#[test]
fn rejects_audio_duration_that_cannot_include_ffmpeg_guard_second() {
    let mut config = AppConfig::default();
    config.server.max_audio_duration_seconds = u64::MAX;

    let error = config.validate().unwrap_err();
    assert!(error
        .to_string()
        .contains("max_audio_duration_seconds is too large"));
}

#[test]
fn rejects_audio_duration_above_operational_cap() {
    let mut config = AppConfig::default();
    config.server.max_audio_duration_seconds = 3_601;

    let error = config.validate().unwrap_err();
    assert!(error
        .to_string()
        .contains("max_audio_duration_seconds must not exceed 3600"));
}

#[test]
fn rejects_concurrency_above_tokio_semaphore_capacity() {
    let mut config = AppConfig::default();
    config.server.max_concurrent_jobs = tokio::sync::Semaphore::MAX_PERMITS + 1;

    let error = config.validate().unwrap_err();
    assert!(error
        .to_string()
        .contains("max_concurrent_jobs must not exceed"));
}

#[test]
fn rejects_concurrency_above_operational_cap() {
    let mut config = AppConfig::default();
    config.server.max_concurrent_jobs = 33;

    let error = config.validate().unwrap_err();
    assert!(error
        .to_string()
        .contains("max_concurrent_jobs must not exceed 32"));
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
fn validates_ollama_model_names() {
    assert!(validate_ollama_model("llama3.2:3b"));
    assert!(validate_ollama_model("qwen2.5-coder:7b-instruct"));
    assert!(!validate_ollama_model(""));
    assert!(validate_ollama_model(" model "));
    assert!(!validate_ollama_model("model name"));
}

#[test]
fn expands_home_paths() {
    let expanded = expand_path("~/example");
    assert!(!expanded.starts_with("~/"));
}

#[test]
#[serial]
fn default_config_uses_dot_config_under_home() {
    let home = tempfile::tempdir().unwrap();
    let config_dir = home.path().join(".config/local-dictation");
    fs::create_dir_all(&config_dir).unwrap();
    fs::write(config_dir.join("config.toml"), "[server]\nport = 9011\n").unwrap();

    let _config = EnvVarGuard::remove("LOCAL_DICTATION_CONFIG");
    let _port = EnvVarGuard::remove("LOCAL_DICTATION_PORT");
    let _xdg = EnvVarGuard::remove("XDG_CONFIG_HOME");
    let _home = EnvVarGuard::set("HOME", home.path());

    let config = AppConfig::load().unwrap();
    assert_eq!(config.server.port, 9011);
}

#[test]
#[serial]
fn explicit_xdg_config_home_overrides_home_default() {
    let home = tempfile::tempdir().unwrap();
    let xdg = tempfile::tempdir().unwrap();
    let config_dir = xdg.path().join("local-dictation");
    fs::create_dir_all(&config_dir).unwrap();
    fs::write(config_dir.join("config.toml"), "[server]\nport = 9012\n").unwrap();

    let _config = EnvVarGuard::remove("LOCAL_DICTATION_CONFIG");
    let _port = EnvVarGuard::remove("LOCAL_DICTATION_PORT");
    let _home = EnvVarGuard::set("HOME", home.path());
    let _xdg = EnvVarGuard::set("XDG_CONFIG_HOME", xdg.path());

    let config = AppConfig::load().unwrap();
    assert_eq!(config.server.port, 9012);
}

#[test]
#[serial]
fn env_overrides_are_supported_through_load() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("config.toml");
    fs::write(&path, "").unwrap();

    let _config = EnvVarGuard::set("LOCAL_DICTATION_CONFIG", &path);
    let _port = EnvVarGuard::set("LOCAL_DICTATION_PORT", "8788");

    let config = AppConfig::load().unwrap();
    assert_eq!(config.server.port, 8788);
}

fn parakeet(settings: &str) -> AppConfig {
    toml::from_str(&format!(
        "[transcription]\nengine = \"parakeet\"\n{settings}"
    ))
    .unwrap()
}

#[test]
fn parakeet_runs_in_process_when_it_has_a_model_directory() {
    let mut config = parakeet("model_dir = \"~/models/small\"");
    config.validate().unwrap();
    assert!(config.transcription.runs_parakeet_in_process());
    assert_eq!(
        config.transcription.model_dir,
        expand_path("~/models/small")
    );
    config.transcription.num_threads = 65;
    assert!(config.validate().is_err());

    // The directory also wins over settings for parakeet-cli.
    let mut config = parakeet(
        "model_dir = \"/models/small\"\nbinary_path = \"parakeet-cli\"\nmodel_path = \"/m.bin\"",
    );
    config.validate().unwrap();
    assert!(config.transcription.runs_parakeet_in_process());
}

#[test]
fn parakeet_runs_parakeet_cli_without_a_model_directory() {
    let mut config = parakeet("binary_path = \"/bin/parakeet-cli\"\nmodel_path = \"/m.bin\"");
    config.validate().unwrap();
    assert!(!config.transcription.runs_parakeet_in_process());
    config.transcription.default_language = "ja".to_string();
    assert!(config.validate().is_err());
}

#[test]
fn parakeet_without_either_form_is_refused_with_both_options_named() {
    for settings in [
        "",
        "model_dir = \" \"",
        "binary_path = \"parakeet-cli\"",
        // whisper-cli can't run Parakeet models.
        "model_path = \"/m.bin\"",
        "binary_path = \"/bin/whisper-cli\"\nmodel_path = \"/m.bin\"",
    ] {
        let error = parakeet(settings).validate().unwrap_err().to_string();
        for name in ["model_dir", "binary_path", "model_path", "parakeet-cli"] {
            assert!(error.contains(name), "{settings:?}: {error}");
        }
    }
}

#[test]
fn a_model_directory_does_not_change_whisper() {
    let mut config = AppConfig::default();
    config.transcription.model_dir = "/models/small".to_string();
    config.validate().unwrap();
    assert!(!config.transcription.runs_parakeet_in_process());
}
