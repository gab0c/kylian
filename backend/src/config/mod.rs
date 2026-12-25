use std::{
    env, fs,
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use url::Url;

use crate::{
    errors::ConfigError, profiles::Profile, transcription::parakeet_cli::supports_language,
};

pub const MULTIPART_BODY_OVERHEAD_BYTES: u64 = 16 * 1024;
pub const MAX_CONFIGURED_UPLOAD_BYTES: u64 = 100 * 1024 * 1024;
pub const MAX_CONFIGURED_AUDIO_DURATION_SECONDS: u64 = 60 * 60;
pub const MAX_CONFIGURED_CONCURRENT_JOBS: usize = 32;
pub const MAX_CONFIGURED_THREADS: usize = 64;
pub const WHISPER_CPP_ENGINE: &str = "whisper_cpp";
pub const PARAKEET_ENGINE: &str = "parakeet";

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(default)]
pub struct AppConfig {
    pub server: ServerConfig,
    pub audio: AudioConfig,
    pub transcription: TranscriptionConfig,
    pub rewrite: RewriteConfig,
    pub history: HistoryConfig,
    pub logging: LoggingConfig,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct ServerConfig {
    pub host: String,
    pub port: u16,
    pub max_upload_bytes: u64,
    pub max_audio_duration_seconds: u64,
    pub max_concurrent_jobs: usize,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct AudioConfig {
    pub ffmpeg_binary_path: String,
    pub processing_timeout_seconds: u64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct TranscriptionConfig {
    /// `whisper_cpp` runs whisper-cli per request. `parakeet` keeps a model
    /// loaded in this process if `model_dir` is set, and otherwise runs
    /// parakeet-cli from `binary_path` with `model_path`.
    pub engine: String,
    /// Directory holding a Parakeet model to run in this process.
    pub model_dir: String,
    /// Inference threads for the model in `model_dir`. Zero picks a value for
    /// this machine.
    pub num_threads: usize,
    pub binary_path: String,
    pub model_path: String,
    pub default_language: String,
    pub timeout_seconds: u64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct RewriteConfig {
    pub enabled: bool,
    pub provider: String,
    pub base_url: String,
    pub model: String,
    pub timeout_seconds: u64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct HistoryConfig {
    pub enabled: bool,
    pub database_path: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default)]
pub struct LoggingConfig {
    pub level: String,
    pub log_transcripts: bool,
}

impl Default for ServerConfig {
    fn default() -> Self {
        Self {
            host: "127.0.0.1".to_string(),
            port: 8787,
            max_upload_bytes: 26_214_400,
            max_audio_duration_seconds: 600,
            max_concurrent_jobs: 1,
        }
    }
}

impl Default for AudioConfig {
    fn default() -> Self {
        Self {
            ffmpeg_binary_path: "ffmpeg".to_string(),
            processing_timeout_seconds: 90,
        }
    }
}

impl Default for TranscriptionConfig {
    fn default() -> Self {
        Self {
            engine: WHISPER_CPP_ENGINE.to_string(),
            model_dir: String::new(),
            num_threads: 0,
            binary_path: "whisper-cli".to_string(),
            model_path: String::new(),
            default_language: "en".to_string(),
            timeout_seconds: 300,
        }
    }
}

impl TranscriptionConfig {
    pub fn runs_parakeet_in_process(&self) -> bool {
        self.engine == PARAKEET_ENGINE && !self.model_dir.trim().is_empty()
    }

    /// The default binary, whisper-cli, does not run Parakeet models.
    fn has_parakeet_cli(&self) -> bool {
        Path::new(self.binary_path.trim())
            .file_stem()
            .is_some_and(|name| name != "whisper-cli")
            && !self.model_path.trim().is_empty()
    }
}

impl Default for RewriteConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            provider: "ollama".to_string(),
            base_url: "http://127.0.0.1:11434".to_string(),
            model: "llama3.1:8b".to_string(),
            timeout_seconds: 60,
        }
    }
}

impl Default for HistoryConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            database_path: "~/.local/share/local-dictation/history.sqlite3".to_string(),
        }
    }
}

impl Default for LoggingConfig {
    fn default() -> Self {
        Self {
            level: "info".to_string(),
            log_transcripts: false,
        }
    }
}

impl AppConfig {
    pub fn load() -> Result<Self, ConfigError> {
        let (path, explicit) = default_config_path();
        let mut config = Self::load_from_optional_file(path, explicit)?;
        config.apply_env()?;
        config.validate()?;
        Ok(config)
    }

    pub fn load_from_optional_file(
        path: Option<PathBuf>,
        explicit: bool,
    ) -> Result<Self, ConfigError> {
        let mut config = Self::default();
        if let Some(path) = path {
            if path.exists() {
                let text = fs::read_to_string(&path).map_err(|source| ConfigError::ReadFile {
                    path: path.clone(),
                    source,
                })?;
                config = toml::from_str(&text)
                    .map_err(|source| ConfigError::ParseFile { path, source })?;
            } else if explicit {
                return Err(ConfigError::FileMissing(path));
            }
        }
        Ok(config)
    }

    fn apply_env(&mut self) -> Result<(), ConfigError> {
        if let Ok(value) = env::var("LOCAL_DICTATION_HOST") {
            self.server.host = value;
        }
        set_env_parse("LOCAL_DICTATION_PORT", &mut self.server.port)?;
        set_env_parse(
            "LOCAL_DICTATION_MAX_UPLOAD_BYTES",
            &mut self.server.max_upload_bytes,
        )?;
        set_env_parse(
            "LOCAL_DICTATION_MAX_AUDIO_DURATION_SECONDS",
            &mut self.server.max_audio_duration_seconds,
        )?;
        set_env_parse(
            "LOCAL_DICTATION_MAX_CONCURRENT_JOBS",
            &mut self.server.max_concurrent_jobs,
        )?;
        set_env_string(
            "LOCAL_DICTATION_FFMPEG_BINARY",
            &mut self.audio.ffmpeg_binary_path,
        );
        set_env_string(
            "LOCAL_DICTATION_TRANSCRIPTION_ENGINE",
            &mut self.transcription.engine,
        );
        set_env_string(
            "LOCAL_DICTATION_MODEL_DIR",
            &mut self.transcription.model_dir,
        );
        set_env_parse(
            "LOCAL_DICTATION_THREADS",
            &mut self.transcription.num_threads,
        )?;
        set_env_string(
            "LOCAL_DICTATION_WHISPER_BINARY",
            &mut self.transcription.binary_path,
        );
        set_env_string(
            "LOCAL_DICTATION_WHISPER_MODEL",
            &mut self.transcription.model_path,
        );
        set_env_string(
            "LOCAL_DICTATION_DEFAULT_LANGUAGE",
            &mut self.transcription.default_language,
        );
        set_env_string("LOCAL_DICTATION_OLLAMA_URL", &mut self.rewrite.base_url);
        set_env_string("LOCAL_DICTATION_OLLAMA_MODEL", &mut self.rewrite.model);
        set_env_parse("LOCAL_DICTATION_REWRITE_ENABLED", &mut self.rewrite.enabled)?;
        set_env_string(
            "LOCAL_DICTATION_DATABASE_PATH",
            &mut self.history.database_path,
        );
        set_env_parse("LOCAL_DICTATION_HISTORY_ENABLED", &mut self.history.enabled)?;
        set_env_string("LOCAL_DICTATION_LOG_LEVEL", &mut self.logging.level);
        set_env_parse(
            "LOCAL_DICTATION_LOG_TRANSCRIPTS",
            &mut self.logging.log_transcripts,
        )?;
        Ok(())
    }

    pub fn validate(&mut self) -> Result<(), ConfigError> {
        if self.server.port == 0 {
            return Err(ConfigError::InvalidValue(
                "server.port must be nonzero".to_string(),
            ));
        }
        if self.server.max_upload_bytes == 0 {
            return Err(ConfigError::InvalidValue(
                "server.max_upload_bytes must be nonzero".to_string(),
            ));
        }
        let multipart_body_bytes = self
            .server
            .max_upload_bytes
            .checked_add(MULTIPART_BODY_OVERHEAD_BYTES)
            .ok_or_else(|| {
                ConfigError::InvalidValue(
                    "server.max_upload_bytes is too large for multipart framing".to_string(),
                )
            })?;
        usize::try_from(multipart_body_bytes).map_err(|_| {
            ConfigError::InvalidValue(
                "server.max_upload_bytes exceeds this platform's body-size limit".to_string(),
            )
        })?;
        if self.server.max_upload_bytes > MAX_CONFIGURED_UPLOAD_BYTES {
            return Err(ConfigError::InvalidValue(format!(
                "server.max_upload_bytes must not exceed {MAX_CONFIGURED_UPLOAD_BYTES} (100 MiB)"
            )));
        }
        if self.server.max_audio_duration_seconds == 0 {
            return Err(ConfigError::InvalidValue(
                "server.max_audio_duration_seconds must be nonzero".to_string(),
            ));
        }
        if self
            .server
            .max_audio_duration_seconds
            .checked_add(1)
            .is_none()
        {
            return Err(ConfigError::InvalidValue(
                "server.max_audio_duration_seconds is too large".to_string(),
            ));
        }
        if self.server.max_audio_duration_seconds > MAX_CONFIGURED_AUDIO_DURATION_SECONDS {
            return Err(ConfigError::InvalidValue(format!(
                "server.max_audio_duration_seconds must not exceed \
                 {MAX_CONFIGURED_AUDIO_DURATION_SECONDS}"
            )));
        }
        if self.server.max_concurrent_jobs == 0 {
            return Err(ConfigError::InvalidValue(
                "server.max_concurrent_jobs must be nonzero".to_string(),
            ));
        }
        if self.server.max_concurrent_jobs > tokio::sync::Semaphore::MAX_PERMITS {
            return Err(ConfigError::InvalidValue(format!(
                "server.max_concurrent_jobs must not exceed {}",
                tokio::sync::Semaphore::MAX_PERMITS
            )));
        }
        if self.server.max_concurrent_jobs > MAX_CONFIGURED_CONCURRENT_JOBS {
            return Err(ConfigError::InvalidValue(format!(
                "server.max_concurrent_jobs must not exceed {MAX_CONFIGURED_CONCURRENT_JOBS}"
            )));
        }
        if self.audio.processing_timeout_seconds == 0
            || self.transcription.timeout_seconds == 0
            || self.rewrite.timeout_seconds == 0
        {
            return Err(ConfigError::InvalidValue(
                "timeouts must be nonzero".to_string(),
            ));
        }
        match self.transcription.engine.as_str() {
            WHISPER_CPP_ENGINE => {}
            PARAKEET_ENGINE => {
                if self.transcription.runs_parakeet_in_process() {
                    self.transcription.model_dir = expand_path(&self.transcription.model_dir);
                } else if !self.transcription.has_parakeet_cli() {
                    return Err(ConfigError::InvalidValue(
                        "the parakeet engine needs either transcription.model_dir, or \
                         transcription.binary_path and transcription.model_path for parakeet-cli"
                            .to_string(),
                    ));
                }
            }
            _ => {
                return Err(ConfigError::InvalidValue(
                    "transcription.engine must be \"whisper_cpp\" or \"parakeet\"".to_string(),
                ));
            }
        }
        if self.transcription.num_threads > MAX_CONFIGURED_THREADS {
            return Err(ConfigError::InvalidValue(format!(
                "transcription.num_threads must not exceed {MAX_CONFIGURED_THREADS}"
            )));
        }
        if self.rewrite.provider != "ollama" {
            return Err(ConfigError::InvalidValue(
                "only rewrite.provider = \"ollama\" is supported".to_string(),
            ));
        }
        if !validate_ollama_model(&self.rewrite.model) {
            return Err(ConfigError::InvalidValue(
                "rewrite.model must be a non-empty Ollama model reference".to_string(),
            ));
        }
        if Profile::parse(&self.transcription.default_language).is_ok() {
            return Err(ConfigError::InvalidValue(
                "transcription.default_language must be a language code, not a profile".to_string(),
            ));
        }
        validate_language(&self.transcription.default_language)
            .map_err(|_| ConfigError::InvalidValue("transcription.default_language must be auto or a lowercase 2-3 letter language code".to_string()))?;
        if self.transcription.engine == PARAKEET_ENGINE
            && !self.transcription.runs_parakeet_in_process()
            && !supports_language(&self.transcription.default_language)
        {
            return Err(ConfigError::InvalidValue(
                "transcription.default_language is not supported by parakeet-cli".to_string(),
            ));
        }
        validate_loopback_url(&self.rewrite.base_url)?;
        self.history.database_path = expand_path(&self.history.database_path);
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LanguageValidationError;

pub fn validate_language(value: &str) -> Result<(), LanguageValidationError> {
    if value == "auto" {
        return Ok(());
    }
    let valid_len = value.len() == 2 || value.len() == 3;
    if valid_len && value.bytes().all(|b| b.is_ascii_lowercase()) {
        Ok(())
    } else {
        Err(LanguageValidationError)
    }
}

pub fn expand_path(value: &str) -> String {
    if value == "~" {
        if let Some(home) = dirs::home_dir() {
            return home.to_string_lossy().into_owned();
        }
    }
    if let Some(stripped) = value.strip_prefix("~/") {
        if let Some(home) = dirs::home_dir() {
            return home.join(stripped).to_string_lossy().into_owned();
        }
    }
    value.to_string()
}

fn default_config_path() -> (Option<PathBuf>, bool) {
    if let Ok(path) = env::var("LOCAL_DICTATION_CONFIG") {
        return (Some(PathBuf::from(path)), true);
    }

    let config_root = env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| dirs::home_dir().map(|home| home.join(".config")));

    (
        config_root.map(|dir| dir.join("local-dictation").join("config.toml")),
        false,
    )
}

fn set_env_string(name: &str, target: &mut String) {
    if let Ok(value) = env::var(name) {
        *target = value;
    }
}

fn set_env_parse<T>(name: &'static str, target: &mut T) -> Result<(), ConfigError>
where
    T: std::str::FromStr,
    T::Err: std::fmt::Display,
{
    if let Ok(value) = env::var(name) {
        *target = value.parse::<T>().map_err(|source| ConfigError::EnvParse {
            name,
            value,
            message: source.to_string(),
        })?;
    }
    Ok(())
}

fn validate_loopback_url(value: &str) -> Result<(), ConfigError> {
    let url = Url::parse(value).map_err(|_| {
        ConfigError::InvalidValue("rewrite.base_url must be a valid URL".to_string())
    })?;
    if url.scheme() != "http" && url.scheme() != "https" {
        return Err(ConfigError::InvalidValue(
            "rewrite.base_url must use http or https".to_string(),
        ));
    }
    let Some(host) = url.host_str() else {
        return Err(ConfigError::InvalidValue(
            "rewrite.base_url must include a host".to_string(),
        ));
    };
    if host == "localhost" {
        return Ok(());
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        if ip.is_loopback() {
            return Ok(());
        }
    }
    Err(ConfigError::InvalidValue(
        "rewrite.base_url must point to localhost or a loopback IP".to_string(),
    ))
}

pub fn validate_ollama_model(value: &str) -> bool {
    let value = value.trim();
    !value.is_empty()
        && value.chars().count() <= 200
        && value
            .chars()
            .all(|character| !character.is_whitespace() && !character.is_control())
}
