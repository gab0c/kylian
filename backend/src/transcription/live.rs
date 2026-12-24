//! Transcribes a dictation while the user is still speaking.
//!
//! Every pause in the speech, or every few seconds without one, starts a pass of the engine. If the
//! user is done, the text is ready, or nearly ready, by the time the upload ends.
//!
//! A pass covers what is new and a few seconds before it, so the work left at the end stays small
//! however long the user talks. Its text is joined to the earlier text at a point where both have
//! the same words at the same time. Words near the edge of a pass are unreliable, and so is the full
//! stop an engine puts after whatever it heard last. Joining before the edge drops both. Without
//! such a point, the pass is repeated with more context, which covers a short dictation as a whole.

use std::{
    future::Future,
    ops::Range,
    pin::Pin,
    sync::Arc,
    time::{Duration, Instant},
};

use async_trait::async_trait;
use tokio::{sync::mpsc, task::JoinHandle, time::timeout};

use crate::errors::TranscriptionError;

const SAMPLE_RATE: usize = 16_000;

/// Speech is measured in slices of 20 ms.
const SLICE: usize = SAMPLE_RATE / 50;
const PAUSE_SLICES: usize = 8;
/// Quiet audio kept around the speech. Single words are recognised best with little of it.
const MARGIN_SLICES: usize = 7;
/// Loudness is judged against the last 30 seconds.
const LEVEL_HISTORY_SLICES: usize = 30 * 50;
/// With less contrast than this, speech and background cannot be told apart.
const MIN_CONTRAST_DB: f32 = 12.0;

/// Speech without a pause is transcribed this often.
const MAX_WAIT_SLICES: usize = 4 * 50;
/// How far a pass reaches back into earlier text at first, in hundredths of a second.
const OVERLAP_CS: usize = 150;
/// The start of a pass moves back by up to this much more to fall into a gap between words.
const GAP_SEARCH_CS: usize = 200;
/// Texts are joined about this long before the end of the earlier one.
const EDGE_CS: usize = 120;
/// How much the time of the same word may differ between passes.
const TIME_TOLERANCE_CS: usize = 30;
/// After silence this long, a pass starts afresh instead of listening to it again.
const LONG_SILENCE_CS: usize = 300;
/// How often a pass is repeated with four times the overlap if its text does not fit.
const MAX_RETRIES: u32 = 2;
/// Sound that gave no words is listened to again for this long, in case the engine missed some.
const MAX_REPEAT_CS: usize = 2_000;

/// A client sends audio all the time while it records. After a gap like this it is gone, and must not
/// keep the engine from the next dictation.
const MAX_SILENT_CONNECTION: Duration = Duration::from_secs(10);

/// One piece of recognised text, with its time in hundredths of a second. A word starts with a space.
#[derive(Clone, Debug, PartialEq)]
pub struct Token {
    pub text: String,
    pub start_cs: usize,
    pub end_cs: usize,
}

/// Turns 16 kHz mono samples into text.
#[async_trait]
pub trait SpeechDecoder: Send + Sync {
    /// Gets ready for the next call to `decode` in the background.
    fn warm_up(&self);
    /// Dropping the future stops the work.
    async fn decode(&self, samples: Vec<i16>) -> Result<Vec<Token>, TranscriptionError>;
}

/// A dictation in progress. Dropping it stops all work on it.
pub struct LiveTranscription {
    audio: Option<mpsc::UnboundedSender<Vec<i16>>>,
    task: JoinHandle<Result<String, TranscriptionError>>,
}

impl LiveTranscription {
    /// `polish` gets the complete text once, before it is returned.
    pub fn start(
        decoder: Arc<dyn SpeechDecoder>,
        polish: impl FnOnce(String) -> String + Send + 'static,
    ) -> Self {
        // Bounded by the upload limit, which is enforced before samples get here.
        let (sender, receiver) = mpsc::unbounded_channel();
        Self {
            audio: Some(sender),
            task: tokio::spawn(async move { transcribe(decoder, receiver).await.map(polish) }),
        }
    }

    pub fn push(&self, samples: Vec<i16>) {
        if let Some(audio) = &self.audio {
            // Fails only if the task already ended with an error, which `finish` reports.
            let _ = audio.send(samples);
        }
    }

    /// Call once all audio has arrived, so that the last pass can start.
    pub fn end_audio(&mut self) {
        self.audio = None;
    }

    pub async fn finish(mut self) -> Result<String, TranscriptionError> {
        self.end_audio();
        (&mut self.task)
            .await
            .map_err(|_| TranscriptionError::Failed)?
    }
}

impl Drop for LiveTranscription {
    fn drop(&mut self) {
        self.task.abort();
    }
}

type Decoding = Pin<Box<dyn Future<Output = Result<Vec<Token>, TranscriptionError>> + Send>>;

struct Running {
    pass: Pass,
    started: Instant,
    decoding: Decoding,
}

async fn transcribe(
    decoder: Arc<dyn SpeechDecoder>,
    mut audio: mpsc::UnboundedReceiver<Vec<i16>>,
) -> Result<String, TranscriptionError> {
    let start = |dictation: &Dictation, pass: Pass| {
        let decoder = decoder.clone();
        let samples = dictation.samples[pass.audio.clone()].to_vec();
        Running {
            pass,
            started: Instant::now(),
            decoding: Box::pin(async move { decoder.decode(samples).await }),
        }
    };

    decoder.warm_up();
    let mut dictation = Dictation::default();
    let mut running: Option<Running> = None;
    // Time taken per unit of work, to judge at the end what is quicker.
    let mut pace = 0.2;
    loop {
        tokio::select! {
            samples = timeout(MAX_SILENT_CONNECTION, audio.recv()) => match samples {
                Ok(Some(samples)) => dictation.push(&samples),
                Ok(None) => break,
                Err(_) => return Err(TranscriptionError::Failed),
            },
            tokens = async { running.as_mut().expect("guarded by the condition").decoding.as_mut().await },
                if running.is_some() =>
            {
                if let Some(done) = running.take() {
                    pace = done.started.elapsed().as_secs_f64() / done.pass.work();
                    dictation.accept(&done.pass, tokens?);
                }
            }
        }
        if running.is_none() {
            running = dictation.next_pass().map(|pass| start(&dictation, pass));
        }
        // Another pass will follow only if the user goes on. Until then, leave the CPU to this one.
        let covered = running
            .as_ref()
            .map_or(dictation.heard, |running| running.pass.heard);
        if dictation.unheard_speech(covered).is_some() {
            decoder.warm_up();
        }
    }

    // Everything has arrived. Let a pass finish if it covers all speech, or if it is so far along
    // that waiting for it is quicker than covering the same speech again.
    if let Some(Running { pass, started, .. }) = &running {
        let remaining = pass.work() * pace - started.elapsed().as_secs_f64();
        let saved = (pass.heard - dictation.heard) as f64 / SAMPLE_RATE as f64 * pace;
        if dictation.speech_after(pass.heard) && remaining > saved {
            running = None;
        }
    }
    loop {
        let next = match running.take() {
            Some(running) => running,
            None => match dictation.last_pass() {
                Some(pass) => start(&dictation, pass),
                None => break,
            },
        };
        dictation.accept(&next.pass, next.decoding.await?);
    }
    let text = dictation.text();
    if text.is_empty() {
        Err(TranscriptionError::NoSpeechDetected)
    } else {
        Ok(text)
    }
}

/// One run of the engine over part of the dictation.
#[derive(Clone, Debug, PartialEq)]
struct Pass {
    /// The samples given to the engine.
    audio: Range<usize>,
    /// The sample up to which everything said is covered afterwards.
    heard: usize,
}

impl Pass {
    /// Seconds of audio, and about as much on top as every pass costs regardless of its length.
    fn work(&self) -> f64 {
        self.audio.len() as f64 / SAMPLE_RATE as f64 + 0.5
    }
}

#[derive(Default)]
struct Dictation {
    samples: Vec<i16>,
    /// Loudness of each complete slice, in decibels below full scale.
    levels: Vec<f32>,
    /// The latest loudness that separated speech from background.
    threshold: Option<f32>,
    /// The text so far, with times counted from the start of the dictation.
    tokens: Vec<Token>,
    /// The sample up to which `tokens` accounts for everything.
    heard: usize,
    /// How often the latest passes could not be joined. Each time quadruples the overlap.
    retries: u32,
}

impl Dictation {
    fn push(&mut self, samples: &[i16]) {
        self.samples.extend_from_slice(samples);
        while let Some(slice) = self
            .samples
            .get(self.levels.len() * SLICE..(self.levels.len() + 1) * SLICE)
        {
            self.levels.push(level(slice));
        }
        // Half a minute of silence has no contrast either, but the earlier speech told the level.
        self.threshold = self.current_threshold().or(self.threshold);
    }

    fn threshold(&self) -> Option<f32> {
        self.threshold
    }

    /// The loudness that separates speech from background, if there is enough contrast to tell.
    fn current_threshold(&self) -> Option<f32> {
        let mut recent =
            self.levels[self.levels.len().saturating_sub(LEVEL_HISTORY_SLICES)..].to_vec();
        if recent.is_empty() {
            return None;
        }
        recent.sort_by(f32::total_cmp);
        let background = recent[recent.len() / 10];
        let speech = recent[recent.len() * 98 / 100];
        (speech - background >= MIN_CONTRAST_DB).then(|| (background + 5.0).max(speech - 50.0))
    }

    /// First and last slice of speech at or after a sample. A click or a tap is too short to count.
    fn speech_from(&self, sample: usize, threshold: f32) -> Option<(usize, usize)> {
        const WINDOW: usize = 8;
        const LOUD: usize = 4;
        let first_slice = sample.div_ceil(SLICE);
        let levels = self.levels.get(first_slice..)?;
        let mut found: Option<(usize, usize)> = None;
        let mut loud = 0;
        for (index, level) in levels.iter().enumerate() {
            loud += usize::from(*level > threshold);
            if index >= WINDOW {
                loud -= usize::from(levels[index - WINDOW] > threshold);
            }
            if loud >= LOUD && *level > threshold {
                let (first, _) = found.unwrap_or_else(|| {
                    let window = (index + 1).saturating_sub(WINDOW)..=index;
                    let start = window.clone().find(|&i| levels[i] > threshold);
                    (first_slice + start.unwrap_or(index), 0)
                });
                found = Some((first, first_slice + index));
            }
        }
        found
    }

    /// Whether anything was said after a sample. Without enough contrast to tell, assume so.
    fn speech_after(&self, sample: usize) -> bool {
        match self.threshold() {
            Some(threshold) => self.speech_from(sample, threshold).is_some(),
            None => self.samples.len() > sample,
        }
    }

    /// First and last slice of speech after a sample, if it clearly is speech.
    fn unheard_speech(&self, sample: usize) -> Option<(usize, usize)> {
        self.speech_from(sample, self.threshold()?)
    }

    /// The pass to start now, if the user paused or has been talking for a while.
    fn next_pass(&self) -> Option<Pass> {
        let (first, last) = self.unheard_speech(self.heard)?;
        let paused = self.levels.len() - 1 - last >= PAUSE_SLICES;
        let overdue = self.levels.len() - first >= MAX_WAIT_SLICES;
        (paused || overdue).then(|| self.pass(first, last))
    }

    /// The pass needed once all audio has arrived, if the text does not cover everything yet.
    fn last_pass(&self) -> Option<Pass> {
        if self.heard > 0 && !self.speech_after(self.heard) {
            return None;
        }
        self.unheard_speech(self.heard)
            .map(|(first, last)| self.pass(first, last))
            // Better to transcribe background noise than to drop speech that was hard to detect.
            .or_else(|| {
                (self.samples.len() > self.heard).then_some(Pass {
                    audio: 0..self.samples.len(),
                    heard: self.samples.len(),
                })
            })
    }

    /// Covers the unheard speech between two slices, and enough earlier speech to join the texts.
    fn pass(&self, first: usize, last: usize) -> Pass {
        let end = ((last + 1 + MARGIN_SLICES) * SLICE).min(self.samples.len());
        let fresh = first.saturating_sub(MARGIN_SLICES) * SLICE;
        Pass {
            audio: self.overlap_start(fresh)..end,
            // Not the end of the recording: the next word may have started, too short to notice yet.
            heard: (last + 1) * SLICE,
        }
    }

    /// Where a pass has to start so that its text can be joined to the earlier text.
    fn overlap_start(&self, fresh: usize) -> usize {
        let Some(latest) = self.tokens.last() else {
            // Without any words yet, earlier passes may have missed some.
            let since = if self.heard == 0 { 0 } else { MAX_REPEAT_CS };
            return fresh.saturating_sub(to_sample(since));
        };
        // The engine can stop in the middle of speech, so the time since the last word may not have
        // been silent. The end of a word is not exact, hence the allowance.
        let silent = !self.threshold.is_some_and(|threshold| {
            self.speech_from(to_sample(latest.end_cs + 50), threshold)
                .is_some_and(|(first, _)| first.saturating_sub(MARGIN_SLICES) * SLICE < fresh)
        });
        let since = if silent {
            LONG_SILENCE_CS
        } else {
            MAX_REPEAT_CS
        };
        if fresh >= to_sample(latest.end_cs + since) && self.retries == 0 {
            return fresh;
        }
        let beginning = self.beginning();
        let Some(target) = latest.end_cs.checked_sub(OVERLAP_CS << (2 * self.retries)) else {
            return beginning;
        };
        // The widest gap between words in the search range, so that no word is cut in half. Of a
        // long silence only the part in that range counts.
        let earliest = target.saturating_sub(GAP_SEARCH_CS);
        (1..self.tokens.len())
            .filter(|&index| self.tokens[index].is_word_start())
            .map(|index| self.tokens[index - 1].end_cs..self.tokens[index].start_cs)
            .filter(|gap| gap.start <= target && gap.end >= earliest)
            .map(|gap| gap.start.max(earliest)..gap.end)
            .max_by_key(|gap| gap.len())
            .map_or(beginning, |gap| self.quietest(gap).max(beginning))
    }

    /// Where a pass over the whole dictation starts. Skips a long silence before the first word.
    fn beginning(&self) -> usize {
        self.tokens.first().map_or(0, |first| {
            to_sample(first.start_cs.saturating_sub(LONG_SILENCE_CS)) / SLICE * SLICE
        })
    }

    /// The quietest sample position in a gap between two words.
    fn quietest(&self, gap: Range<usize>) -> usize {
        let from = to_sample(gap.start) / SLICE;
        let to = (to_sample(gap.end) / SLICE).min(self.levels.len() - 1);
        (from..=to)
            .min_by(|a, b| self.levels[*a].total_cmp(&self.levels[*b]))
            .unwrap_or(from)
            * SLICE
    }

    /// Joins the text of a pass to the earlier text, or arranges for a pass with more context.
    fn accept(&mut self, pass: &Pass, mut tokens: Vec<Token>) {
        let offset = pass.audio.start * 100 / SAMPLE_RATE;
        for token in &mut tokens {
            token.start_cs += offset;
            token.end_cs += offset;
        }
        let whole = pass.audio.start <= self.beginning();
        match self.splice(&tokens, offset, whole) {
            Some((keep, skip)) => {
                self.tokens.truncate(keep);
                self.tokens.extend(tokens.drain(skip..));
            }
            None => {
                self.retries += 1;
                return;
            }
        }
        self.retries = 0;
        self.heard = pass.heard;
    }

    /// How many tokens of the earlier text to keep, and how many of the later one to skip. `None`
    /// asks for a pass with more context.
    fn splice(&self, later: &[Token], offset: usize, whole: bool) -> Option<(usize, usize)> {
        let all = self.tokens.len();
        let last_try = self.retries >= MAX_RETRIES;
        let Some(latest) = self.tokens.last().map(|token| token.end_cs) else {
            return Some((0, 0));
        };
        if later.is_empty() {
            // The engine sometimes returns nothing for clear speech. That never replaces words.
            let enough = whole || last_try || latest + MAX_REPEAT_CS <= offset;
            return enough.then_some((all, 0));
        }
        if latest <= offset {
            return Some((all, 0));
        }
        let (keep, skip) = if whole {
            (0, 0)
        } else {
            // A pass starts between two words, so it can also be joined there. That is safe after a
            // long silence, and otherwise better than listening to a long dictation all over again.
            let start = self.tokens.partition_point(|token| token.end_cs <= offset);
            let clean = last_try || self.silent_before(start);
            joint(&self.tokens, later).or_else(|| clean.then_some((start, 0)))?
        };
        // The engine can also skip a sentence. Do not let the gap replace words heard before.
        if !skips_words(&self.tokens[keep..], &later[skip..]) {
            Some((keep, skip))
        } else {
            let new = |token: &Token| token.is_word_start() && token.start_cs >= latest;
            // Without the full stop the engine puts after whatever it heard last.
            let keep = words(&self.tokens).last().map_or(all, |word| word.end);
            Some((keep, later.iter().position(new).unwrap_or(later.len())))
        }
    }

    fn silent_before(&self, token: usize) -> bool {
        let (Some(next), Some(before)) = (self.tokens.get(token), token.checked_sub(1)) else {
            return false;
        };
        next.start_cs >= self.tokens[before].end_cs + LONG_SILENCE_CS
    }

    fn text(&self) -> String {
        let text: String = self
            .tokens
            .iter()
            .map(|token| token.text.as_str())
            .collect();
        text.trim().to_string()
    }
}

impl Token {
    fn is_word_start(&self) -> bool {
        self.text.starts_with(' ')
    }
}

struct Word {
    /// Lowercase letters and digits only, since passes can differ in the rest.
    letters: String,
    start_cs: usize,
    /// The first token after the word, which can be punctuation.
    end: usize,
}

fn words(tokens: &[Token]) -> Vec<Word> {
    let mut words: Vec<Word> = Vec::new();
    for (index, token) in tokens.iter().enumerate() {
        if token.is_word_start() || words.is_empty() {
            words.push(Word {
                letters: String::new(),
                start_cs: token.start_cs,
                end: index,
            });
        }
        let letters = token.text.chars().filter(|c| c.is_alphanumeric());
        let letters: String = letters.flat_map(char::to_lowercase).collect();
        if let (Some(word), false) = (words.last_mut(), letters.is_empty()) {
            word.letters.push_str(&letters);
            word.end = index + 1;
        }
    }
    words.retain(|word| !word.letters.is_empty());
    words
}

/// Finds two neighbouring words that both texts have at the same time. Returns how many tokens of
/// the earlier text to keep and how many of the later one to skip.
fn joint(earlier: &[Token], later: &[Token]) -> Option<(usize, usize)> {
    let target = earlier.last()?.end_cs.saturating_sub(EDGE_CS);
    let (earlier, later) = (words(earlier), words(later));
    let same = |a: &Word, b: &Word| {
        a.letters == b.letters && a.start_cs.abs_diff(b.start_cs) <= TIME_TOLERANCE_CS
    };
    let pairs = earlier.windows(2).flat_map(|a| {
        let matches = later
            .windows(2)
            .filter(move |b| same(&a[0], &b[0]) && same(&a[1], &b[1]));
        matches.map(move |b| (a, b))
    });
    // If the user repeats a word, several pairs have the same letters. The times tell them apart.
    pairs
        .min_by_key(|(a, b)| {
            let apart = |word: usize| a[word].start_cs.abs_diff(b[word].start_cs);
            (a[1].start_cs.abs_diff(target), apart(0) + apart(1))
        })
        .map(|(a, b)| (a[1].end, b[1].end))
}

/// Whether the later text has nothing at all where the earlier one has several words in a row.
fn skips_words(earlier: &[Token], later: &[Token]) -> bool {
    const SEVERAL: usize = 4;
    const NEARBY_CS: usize = 50;
    let later = words(later);
    let mut missing = 0;
    words(earlier).iter().any(|word| {
        let near = |other: &Word| other.start_cs.abs_diff(word.start_cs) <= NEARBY_CS;
        missing = if later.iter().any(near) {
            0
        } else {
            missing + 1
        };
        missing >= SEVERAL
    })
}

fn to_sample(cs: usize) -> usize {
    cs * SAMPLE_RATE / 100
}

fn level(slice: &[i16]) -> f32 {
    let energy: f64 = slice.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
    let mean = energy / slice.len() as f64 / (32_768.0 * 32_768.0);
    (10.0 * mean.max(1e-10).log10()) as f32
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use async_trait::async_trait;

    use super::{LiveTranscription, SpeechDecoder, Token, SAMPLE_RATE};
    use crate::errors::TranscriptionError;

    /// Stands in for the engine. Each word is a tone whose loudness says which word it is. Like a
    /// real engine, it ends a sentence at a long gap and at the end of whatever it is given.
    #[derive(Default)]
    struct ToneDecoder {
        passes: Mutex<Vec<usize>>,
        broken: bool,
        /// Hears different words in every pass.
        unsteady: bool,
    }

    #[async_trait]
    impl SpeechDecoder for ToneDecoder {
        fn warm_up(&self) {}

        async fn decode(&self, samples: Vec<i16>) -> Result<Vec<Token>, TranscriptionError> {
            let mut passes = self.passes.lock().unwrap();
            passes.push(samples.len());
            let accent = if self.unsteady {
                passes.len().to_string()
            } else {
                String::new()
            };
            if self.broken {
                return Err(TranscriptionError::Failed);
            }
            let mut words: Vec<(usize, usize, i16)> = Vec::new();
            for (index, sample) in samples.iter().enumerate().filter(|(_, s)| s.abs() >= 1_000) {
                match words.last_mut() {
                    Some((_, end, _)) if index - *end < ms(60) => *end = index,
                    _ => words.push((index, index, sample.abs())),
                }
            }
            let mut tokens = Vec::new();
            for (index, &(start, end, loudness)) in words.iter().enumerate() {
                let next = words.get(index + 1).map(|word| word.0);
                let cs = |sample: usize| sample * 100 / SAMPLE_RATE;
                tokens.push(Token {
                    text: format!(" w{}{accent}", loudness / 1_000),
                    start_cs: cs(start),
                    end_cs: cs(end),
                });
                if next.is_none_or(|next| next - end >= ms(600)) {
                    tokens.push(Token {
                        text: ".".to_string(),
                        start_cs: cs(end),
                        end_cs: cs(end),
                    });
                }
            }
            Ok(tokens)
        }
    }

    fn ms(milliseconds: usize) -> usize {
        milliseconds * SAMPLE_RATE / 1_000
    }

    fn quiet(milliseconds: usize) -> Vec<i16> {
        (0..ms(milliseconds))
            .map(|i| if i % 2 == 0 { 8 } else { -8 })
            .collect()
    }

    fn say(words: std::ops::RangeInclusive<i16>) -> Vec<i16> {
        words
            .flat_map(|word| {
                let tone =
                    (0..ms(300)).map(move |i| word * 1_000 * if i % 2 == 0 { 1 } else { -1 });
                tone.chain(quiet(100))
            })
            .collect()
    }

    /// Sends audio in the small pieces a phone would, then finishes.
    async fn dictate(
        decoder: &Arc<ToneDecoder>,
        audio: &[Vec<i16>],
    ) -> (Result<String, TranscriptionError>, usize) {
        let live = LiveTranscription::start(decoder.clone(), |text| text);
        for samples in audio.concat().chunks(ms(100)) {
            live.push(samples.to_vec());
            for _ in 0..5 {
                tokio::task::yield_now().await;
            }
        }
        let passes_while_talking = decoder.passes.lock().unwrap().len();
        (live.finish().await, passes_while_talking)
    }

    #[tokio::test]
    async fn the_text_is_ready_when_the_user_pauses_before_finishing() {
        let decoder = Arc::new(ToneDecoder::default());
        // The tap on Done is audible, but it is not speech.
        let tap = vec![9_000; ms(20)];
        let audio = [quiet(400), say(1..=3), quiet(400), tap, quiet(100)];
        let (text, passes_while_talking) = dictate(&decoder, &audio).await;
        assert_eq!(text.unwrap(), "w1 w2 w3.");
        assert_eq!(passes_while_talking, 1);
        assert_eq!(decoder.passes.lock().unwrap().len(), 1);
    }

    #[test]
    fn a_repeated_word_is_joined_to_itself() {
        let no = |start_cs| Token {
            text: " no".to_string(),
            start_cs,
            end_cs: start_cs + 16,
        };
        let earlier = [no(304), no(328), no(352), no(456)];
        assert_eq!(super::joint(&earlier, &earlier), Some((3, 3)));
        // The second word alone would point to the wrong one here.
        let earlier = [no(320), no(352), no(376), no(456)];
        let later = [no(320), no(336), no(360), no(456)];
        assert_eq!(super::joint(&earlier, &later), Some((2, 2)));
    }

    #[tokio::test]
    async fn a_pause_inside_a_sentence_leaves_no_trace() {
        let decoder = Arc::new(ToneDecoder::default());
        let audio = [quiet(400), say(1..=2), quiet(350), say(3..=4)];
        let (text, _) = dictate(&decoder, &audio).await;
        assert_eq!(text.unwrap(), "w1 w2 w3 w4.");
    }

    #[tokio::test]
    async fn a_long_dictation_leaves_little_to_do_at_the_end() {
        let decoder = Arc::new(ToneDecoder::default());
        let sentence = [say(1..=4), quiet(700)].concat();
        let audio = [quiet(400), sentence.repeat(20), say(5..=7)];
        let (text, _) = dictate(&decoder, &audio).await;
        let expected = format!("{}w5 w6 w7.", "w1 w2 w3 w4. ".repeat(20));
        assert_eq!(text.unwrap(), expected);
        let passes = decoder.passes.lock().unwrap();
        assert!(passes.iter().all(|&length| length < 10 * SAMPLE_RATE));
    }

    #[tokio::test]
    async fn a_long_silence_is_not_listened_to_again() {
        let decoder = Arc::new(ToneDecoder::default());
        let audio = [
            quiet(400),
            say(1..=6),
            quiet(20_000),
            say(7..=9),
            quiet(400),
        ];
        let (text, _) = dictate(&decoder, &audio).await;
        assert_eq!(text.unwrap(), "w1 w2 w3 w4 w5 w6. w7 w8 w9.");
        let passes = decoder.passes.lock().unwrap();
        assert!(passes.iter().all(|&length| length < 4 * SAMPLE_RATE));
    }

    #[tokio::test]
    async fn texts_that_disagree_are_never_mixed() {
        let decoder = Arc::new(ToneDecoder {
            unsteady: true,
            ..ToneDecoder::default()
        });
        let audio = [
            quiet(400),
            say(1..=9),
            quiet(400),
            say(1..=9),
            quiet(400),
            say(1..=9),
        ];
        let (text, _) = dictate(&decoder, &audio).await;
        // Everything comes from one pass over the whole dictation, the only text sure to be whole.
        let accent = decoder.passes.lock().unwrap().len();
        let sentence: Vec<_> = (1..=9).map(|word| format!("w{word}{accent}")).collect();
        assert_eq!(text.unwrap(), format!("{0} {0} {0}.", sentence.join(" ")));
    }

    #[tokio::test]
    async fn a_sudden_change_in_volume_loses_nothing() {
        let scale = |samples: Vec<i16>, percent: i16| -> Vec<i16> {
            samples
                .iter()
                .map(|s| (i32::from(*s) * i32::from(percent) / 100) as i16)
                .collect()
        };
        // The words stay above what the stand-in engine can hear, 20 dB apart.
        let (loud, soft) = (scale(say(11..=13), 100), scale(say(11..=13), 10));
        for audio in [[loud.clone(), soft.clone()], [soft, loud]] {
            let decoder = Arc::new(ToneDecoder::default());
            let audio = [
                quiet(400),
                audio[0].clone(),
                quiet(500),
                audio[1].clone(),
                quiet(400),
            ];
            let words = dictate(&decoder, &audio).await.0.unwrap();
            assert_eq!(words.split_whitespace().count(), 6, "{words}");
        }
    }

    #[tokio::test]
    async fn speech_that_does_not_stand_out_is_still_transcribed() {
        let decoder = Arc::new(ToneDecoder::default());
        // No quiet moment at all, so there is no telling speech from background.
        let audio = [vec![2_000; ms(900)]];
        let (text, passes_while_talking) = dictate(&decoder, &audio).await;
        assert_eq!(text.unwrap(), "w2.");
        assert_eq!(passes_while_talking, 0);
    }

    #[tokio::test(start_paused = true)]
    async fn a_lost_connection_frees_the_engine() {
        let decoder = Arc::new(ToneDecoder::default());
        let live = LiveTranscription::start(decoder.clone(), |text| text);
        live.push(say(1..=3));
        tokio::time::sleep(super::MAX_SILENT_CONNECTION * 2).await;
        // The task held the other reference.
        assert_eq!(Arc::strong_count(&decoder), 1);
        assert!(live.finish().await.is_err());
    }

    #[tokio::test]
    async fn an_engine_failure_is_reported_so_the_whole_recording_can_be_used() {
        let decoder = Arc::new(ToneDecoder {
            broken: true,
            ..ToneDecoder::default()
        });
        let audio = [quiet(400), say(1..=3), quiet(400)];
        assert!(dictate(&decoder, &audio).await.0.is_err());
    }

    /// Gives the same answers as the tone engine, except where a test overrides one pass.
    struct Scripted {
        tones: ToneDecoder,
        /// Which pass to override, and how many of its tokens to return.
        short: Vec<(usize, usize)>,
        /// Words with these numbers are missing from every pass but the first that has them.
        skipped: std::ops::RangeInclusive<usize>,
    }

    #[async_trait]
    impl SpeechDecoder for Scripted {
        fn warm_up(&self) {}

        async fn decode(&self, samples: Vec<i16>) -> Result<Vec<Token>, TranscriptionError> {
            let mut tokens = self.tones.decode(samples).await?;
            let pass = self.tones.passes.lock().unwrap().len();
            if pass > 2 {
                tokens.retain(|token| {
                    let word = token.text.trim_start_matches(" w").parse();
                    word.map_or(true, |word| !self.skipped.contains(&word))
                });
            }
            if let Some((_, keep)) = self.short.iter().find(|(number, _)| *number == pass) {
                tokens.truncate(*keep);
            }
            Ok(tokens)
        }
    }

    async fn scripted(short: Vec<(usize, usize)>, audio: &[Vec<i16>]) -> (String, Vec<usize>) {
        listen(short, 0..=0, audio).await
    }

    async fn listen(
        short: Vec<(usize, usize)>,
        skipped: std::ops::RangeInclusive<usize>,
        audio: &[Vec<i16>],
    ) -> (String, Vec<usize>) {
        let decoder = Arc::new(Scripted {
            tones: ToneDecoder::default(),
            short,
            skipped,
        });
        let live = LiveTranscription::start(decoder.clone(), |text| text);
        for samples in audio.concat().chunks(ms(100)) {
            live.push(samples.to_vec());
            for _ in 0..5 {
                tokio::task::yield_now().await;
            }
        }
        let text = live.finish().await.unwrap();
        let passes = decoder.tones.passes.lock().unwrap().clone();
        (text, passes)
    }

    #[tokio::test]
    async fn a_short_sentence_after_a_long_silence_does_not_start_over() {
        let audio = [
            quiet(400),
            say(1..=30),
            quiet(12_000),
            say(1..=2),
            quiet(400),
            say(3..=4),
        ];
        let (text, passes) = scripted(vec![], &audio).await;
        assert!(text.ends_with("w29 w30. w1 w2 w3 w4."), "{text}");
        assert!(*passes.last().unwrap() < 7 * SAMPLE_RATE, "{passes:?}");
    }

    #[tokio::test]
    async fn a_long_silence_at_the_end_needs_no_more_work() {
        let audio = [quiet(400), say(1..=9), quiet(40_000)];
        let (text, passes) = scripted(vec![], &audio).await;
        assert_eq!(text, "w1 w2 w3 w4 w5 w6 w7 w8 w9.");
        assert!(passes.iter().all(|&length| length < 5 * SAMPLE_RATE));
    }

    #[tokio::test]
    async fn speech_the_engine_stopped_before_is_listened_to_again() {
        let audio = [quiet(400), say(1..=30), quiet(400), say(1..=9)];
        let (whole, _) = scripted(vec![], &audio).await;
        for pass in 2..=3 {
            for keep in [0, 3] {
                let (text, passes) = scripted(vec![(pass, keep)], &audio).await;
                assert_eq!(text, whole, "pass {pass}, {keep} tokens, {passes:?}");
            }
        }
    }

    #[tokio::test]
    async fn a_sentence_that_later_passes_skip_is_kept() {
        let audio = [quiet(400), say(1..=30)];
        let (whole, _) = scripted(vec![], &audio).await;
        // Heard by the first two passes, near the end of the second.
        let (text, passes) = listen(vec![], 14..=20, &audio).await;
        assert_eq!(text, whole, "{passes:?}");
    }

    #[tokio::test]
    async fn work_stays_bounded_if_the_texts_of_a_long_dictation_never_agree() {
        let decoder = Arc::new(ToneDecoder {
            unsteady: true,
            ..ToneDecoder::default()
        });
        // Longer than the first eight doublings of the overlap, which used to repeat forever.
        let audio = [say(1..=9).repeat(220), quiet(600), say(1..=3)];
        let live = LiveTranscription::start(decoder.clone(), |text| text);
        for samples in audio {
            live.push(samples);
            for _ in 0..9 {
                tokio::task::yield_now().await;
            }
        }
        let words = live.finish().await.unwrap().split_whitespace().count();
        assert_eq!(words, 9 * 220 + 3);
        let passes = decoder.passes.lock().unwrap();
        assert!(
            passes[1..].iter().all(|&length| length < 40 * SAMPLE_RATE),
            "{passes:?}"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn a_complete_dictation_can_wait_for_its_turn() {
        let decoder = Arc::new(ToneDecoder::default());
        let mut live = LiveTranscription::start(decoder.clone(), |text| text);
        live.push([quiet(400), say(1..=3)].concat());
        live.end_audio();
        tokio::time::sleep(super::MAX_SILENT_CONNECTION * 2).await;
        assert_eq!(live.finish().await.unwrap(), "w1 w2 w3.");
    }
}
