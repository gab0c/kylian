//! Reads samples from a WAV upload while it is still arriving.

/// Accepts only what transcription needs without conversion: 16 kHz mono 16-bit PCM. Everything
/// else is left to FFmpeg once the upload is complete.
#[derive(Default)]
pub struct WavStream {
    header: Vec<u8>,
    /// How many bytes of samples are still to come, once the header has been read.
    remaining: Option<usize>,
    odd_byte: Option<u8>,
}

#[derive(Debug, Eq, PartialEq)]
pub struct Unsupported;

/// A header longer than this is not one a dictation client writes.
const MAX_HEADER_BYTES: usize = 4096;

impl WavStream {
    /// Returns the samples completed by `bytes`, which is empty until the header has been read.
    pub fn read(&mut self, bytes: &[u8]) -> Result<Vec<i16>, Unsupported> {
        if self.remaining.is_some() {
            return Ok(self.samples(bytes));
        }
        self.header.extend_from_slice(bytes);
        match find_data(&self.header)? {
            Some((offset, size)) => {
                self.remaining = Some(size);
                let data = self.header.split_off(offset);
                Ok(self.samples(&data))
            }
            None if self.header.len() > MAX_HEADER_BYTES => Err(Unsupported),
            None => Ok(Vec::new()),
        }
    }

    fn samples(&mut self, bytes: &[u8]) -> Vec<i16> {
        // A finished file can have more than samples in it, such as a title at the end.
        let remaining = self.remaining.get_or_insert(0);
        let bytes = &bytes[..bytes.len().min(*remaining)];
        *remaining -= bytes.len();
        let mut bytes = self
            .odd_byte
            .take()
            .into_iter()
            .chain(bytes.iter().copied());
        let mut samples = Vec::new();
        while let Some(low) = bytes.next() {
            match bytes.next() {
                Some(high) => samples.push(i16::from_le_bytes([low, high])),
                None => self.odd_byte = Some(low),
            }
        }
        samples
    }
}

/// Finds where the samples start and how many bytes they take, or `None` while the header is
/// incomplete.
fn find_data(header: &[u8]) -> Result<Option<(usize, usize)>, Unsupported> {
    let known = header.len().min(4);
    if header[..known] != b"RIFF"[..known] {
        return Err(Unsupported);
    }
    if header.len() < 12 {
        return Ok(None);
    }
    if &header[8..12] != b"WAVE" {
        return Err(Unsupported);
    }
    let mut offset = 12;
    let mut format_ok = false;
    while let Some(chunk) = header.get(offset..offset + 8) {
        let size = u32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]) as usize;
        let body = offset + 8;
        match &chunk[..4] {
            b"data" if format_ok => {
                // A client that is still recording cannot know the size and writes 0 or the maximum.
                let unknown = size == 0 || size == u32::MAX as usize;
                return Ok(Some((body, if unknown { usize::MAX } else { size })));
            }
            b"data" => return Err(Unsupported),
            b"fmt " => {
                let Some(format) = header.get(body..body + 16) else {
                    return Ok(None);
                };
                // PCM, mono, 16,000 samples per second, 16 bits per sample.
                format_ok = format[..4] == [1, 0, 1, 0]
                    && format[4..8] == 16_000_u32.to_le_bytes()
                    && format[14..16] == [16, 0];
            }
            _ => {}
        }
        offset = body.saturating_add(size).saturating_add(size % 2);
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::{Unsupported, WavStream};

    fn header(channels: u16, size: u32) -> Vec<u8> {
        let mut bytes = b"RIFF\xff\xff\xff\xffWAVELIST\x03\0\0\0abc\0fmt \x10\0\0\0\x01\0".to_vec();
        bytes.extend(channels.to_le_bytes());
        bytes.extend(16_000_u32.to_le_bytes());
        bytes.extend(32_000_u32.to_le_bytes());
        bytes.extend([2, 0, 16, 0]);
        bytes.extend(b"data");
        bytes.extend(size.to_le_bytes());
        bytes
    }

    #[test]
    fn reads_the_same_samples_however_the_upload_is_split() {
        let samples = [1, 0, 2, 0, 0xff, 0xff];
        let title = b"LIST\x02\0\0\0hi";
        for upload in [
            [&header(1, u32::MAX)[..], &samples].concat(),
            [&header(1, 6)[..], &samples, title].concat(),
        ] {
            for size in 1..upload.len() {
                let mut stream = WavStream::default();
                let samples: Vec<i16> = upload
                    .chunks(size)
                    .flat_map(|chunk| stream.read(chunk).unwrap())
                    .collect();
                assert_eq!(samples, [1, 2, -1]);
            }
        }
    }

    #[test]
    fn leaves_other_formats_to_ffmpeg() {
        assert_eq!(WavStream::default().read(&header(2, 6)), Err(Unsupported));
        assert_eq!(WavStream::default().read(b"fLaC"), Err(Unsupported));
        assert_eq!(WavStream::default().read(&[0; 5000]), Err(Unsupported));
    }
}
