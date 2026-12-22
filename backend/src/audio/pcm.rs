//! In-memory handling of the 16 kHz mono PCM that streaming clients send.

use std::io::Cursor;

use crate::errors::AudioError;

pub const SAMPLE_RATE: u32 = 16_000;
pub const BYTES_PER_SECOND: u64 = SAMPLE_RATE as u64 * 2;

const SILENCE_RMS: f64 = 0.0015;
const MIN_SAMPLES: usize = SAMPLE_RATE as usize * 80 / 1000;

/// Little-endian signed 16-bit samples to floats. A trailing odd byte is dropped.
pub fn from_s16le(bytes: &[u8]) -> Vec<f32> {
    bytes
        .chunks_exact(2)
        .map(|pair| f32::from(i16::from_le_bytes([pair[0], pair[1]])) / 32_768.0)
        .collect()
}

/// Decodes a 16 kHz mono 16-bit WAV without FFmpeg. Other audio belongs on
/// `/v1/dictate`, which normalizes it.
pub fn from_wav(bytes: &[u8]) -> Result<Vec<f32>, AudioError> {
    let mut reader =
        hound::WavReader::new(Cursor::new(bytes)).map_err(|_| AudioError::InvalidAudio)?;
    let spec = reader.spec();
    if spec.sample_rate != SAMPLE_RATE
        || spec.channels != 1
        || spec.bits_per_sample != 16
        || spec.sample_format != hound::SampleFormat::Int
    {
        return Err(AudioError::UnsupportedFormat);
    }
    reader
        .samples::<i16>()
        .map(|sample| {
            sample
                .map(|value| f32::from(value) / 32_768.0)
                .map_err(|_| AudioError::InvalidAudio)
        })
        .collect()
}

/// Speech models invent words for silence, so callers skip them for it.
pub fn is_silent(samples: &[f32]) -> bool {
    if samples.len() < MIN_SAMPLES {
        return true;
    }
    let energy: f64 = samples.iter().map(|s| f64::from(*s).powi(2)).sum();
    (energy / samples.len() as f64).sqrt() < SILENCE_RMS
}

/// Splits long audio into pieces of at most `max` samples, cutting at the
/// quietest moment in the last `search` samples so words stay whole.
pub fn split_at_pauses(samples: &[f32], max: usize, search: usize) -> Vec<&[f32]> {
    const WINDOW: usize = SAMPLE_RATE as usize / 10;
    let mut pieces = Vec::new();
    let mut rest = samples;
    while rest.len() > max {
        let from = max.saturating_sub(search);
        let cut = (from..max.saturating_sub(WINDOW))
            .step_by(WINDOW / 2)
            .min_by(|a, b| {
                let energy = |start: usize| {
                    rest[start..start + WINDOW]
                        .iter()
                        .map(|s| s * s)
                        .sum::<f32>()
                };
                energy(*a).total_cmp(&energy(*b))
            })
            .map_or(max, |start| start + WINDOW / 2);
        let (piece, tail) = rest.split_at(cut);
        pieces.push(piece);
        rest = tail;
    }
    pieces.push(rest);
    pieces
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_pcm_and_ignores_a_trailing_byte() {
        assert_eq!(from_s16le(&[0x00, 0x80, 0x00, 0x40, 0x01]), [-1.0, 0.5]);
    }

    #[test]
    fn rejects_wav_that_needs_conversion() {
        let mut bytes = Cursor::new(Vec::new());
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: 48_000,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let writer = hound::WavWriter::new(&mut bytes, spec).unwrap();
        writer.finalize().unwrap();
        assert!(matches!(
            from_wav(bytes.get_ref()),
            Err(AudioError::UnsupportedFormat)
        ));
        assert!(matches!(from_wav(b"nope"), Err(AudioError::InvalidAudio)));
    }

    #[test]
    fn silence_is_quiet_or_too_short() {
        assert!(is_silent(&[0.0; 16_000]));
        assert!(is_silent(&[0.5; 100]));
        assert!(!is_silent(&[0.1; 16_000]));
    }

    #[test]
    fn long_audio_is_cut_in_the_pause_without_losing_samples() {
        let mut samples = vec![0.5_f32; 100_000];
        samples[50_000..54_000].fill(0.0);
        let pieces = split_at_pauses(&samples, 60_000, 20_000);
        assert_eq!(pieces.iter().map(|p| p.len()).sum::<usize>(), 100_000);
        assert_eq!(pieces.len(), 2);
        assert!((50_000..54_000).contains(&pieces[0].len()));
    }
}
