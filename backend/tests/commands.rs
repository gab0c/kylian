use std::path::PathBuf;

use local_dictation_backend::{
    audio::FfmpegAudioProcessor,
    config::{AudioConfig, ServerConfig, TranscriptionConfig},
    transcription::{ParakeetCliTranscriptionEngine, WhisperCliTranscriptionEngine},
};

#[test]
fn ffmpeg_command_uses_fixed_arguments() {
    let processor = FfmpegAudioProcessor::new(AudioConfig::default(), ServerConfig::default());
    let args = processor.command_args(
        &PathBuf::from("/tmp/in file.webm"),
        &PathBuf::from("/tmp/out file.wav"),
    );
    assert_eq!(args[0], "-nostdin");
    assert!(args.contains(&"-map".to_string()));
    assert!(args.contains(&"0:a:0".to_string()));
    assert!(args.contains(&"16000".to_string()));
    assert_eq!(args.last().unwrap(), "/tmp/out file.wav");
}

#[test]
fn whisper_command_uses_fixed_arguments() {
    let config = TranscriptionConfig {
        model_path: "/models/base.bin".to_string(),
        ..TranscriptionConfig::default()
    };
    let engine = WhisperCliTranscriptionEngine::new(config);
    let args = engine.command_args(
        &PathBuf::from("/tmp/prepared.wav"),
        &PathBuf::from("/tmp/transcript"),
        "en",
        &[],
    );
    let expected: Vec<String> = vec![
        "--model",
        "/models/base.bin",
        "--file",
        "/tmp/prepared.wav",
        "--language",
        "en",
        "--output-txt",
        "--output-file",
        "/tmp/transcript",
        "--no-prints",
        "--no-timestamps",
    ]
    .into_iter()
    .map(String::from)
    .collect();
    assert_eq!(args, expected);
}

#[test]
fn parakeet_command_uses_fixed_arguments() {
    let config = TranscriptionConfig {
        engine: "parakeet".to_string(),
        model_path: "/models/parakeet.bin".to_string(),
        ..TranscriptionConfig::default()
    };
    let engine = ParakeetCliTranscriptionEngine::new(config);
    let args = engine.command_args(
        &PathBuf::from("/tmp/prepared.wav"),
        &PathBuf::from("/tmp/transcript"),
    );
    assert_eq!(
        args,
        [
            "--model",
            "/models/parakeet.bin",
            "--file",
            "/tmp/prepared.wav",
            "--output-txt",
            "--output-file",
            "/tmp/transcript",
            "--no-prints",
        ]
    );
}

#[test]
fn accepted_mime_aliases_match_plan() {
    for content_type in [
        "audio/webm",
        "audio/mp4",
        "audio/x-m4a",
        "audio/wav",
        "audio/x-wav",
        "audio/vnd.wave",
        "audio/flac",
        "audio/x-flac",
        "audio/mpeg",
        "audio/mp3",
        "audio/webm; codecs=opus",
    ] {
        assert!(local_dictation_backend::audio::is_supported_content_type(
            content_type
        ));
    }
    assert!(!local_dictation_backend::audio::is_supported_content_type(
        "video/mp4"
    ));
}

#[test]
fn whisper_prompt_is_one_literal_bounded_argument() {
    let engine = WhisperCliTranscriptionEngine::new(TranscriptionConfig::default());
    let args =
        |terms: &[String]| engine.command_args("audio".as_ref(), "out".as_ref(), "en", terms);
    let base = args(&[]);
    let terms = ["Kylian", "OpenAI API", "x, y; $(echo hi) --file"].map(String::from);
    let hinted = args(&terms);
    assert_eq!(hinted[..base.len()], base);
    assert_eq!(
        &hinted[base.len()..],
        ["--prompt", "Kylian, OpenAI API, x, y; $(echo hi) --file"]
    );
    assert_eq!(args(&vec!["é".repeat(100); 41]), base);
    assert_eq!(args(&vec!["x".to_string(); 201]), base);
    assert_eq!(args(&["bad\0term".to_string()]), base);
}
