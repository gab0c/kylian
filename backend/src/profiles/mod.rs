use serde::Serialize;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Profile {
    Default,
    Casual,
    VeryCasual,
    Formal,
    Happy,
    SummaryNotes,
}

impl Profile {
    pub const ALL: [Profile; 6] = [
        Profile::Default,
        Profile::Casual,
        Profile::VeryCasual,
        Profile::Formal,
        Profile::Happy,
        Profile::SummaryNotes,
    ];

    pub fn parse(value: &str) -> Result<Self, ProfileParseError> {
        match value {
            "default" => Ok(Self::Default),
            "casual" => Ok(Self::Casual),
            "very_casual" => Ok(Self::VeryCasual),
            "formal" => Ok(Self::Formal),
            "happy" => Ok(Self::Happy),
            "summary_notes" => Ok(Self::SummaryNotes),
            _ => Err(ProfileParseError),
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::Default => "default",
            Self::Casual => "casual",
            Self::VeryCasual => "very_casual",
            Self::Formal => "formal",
            Self::Happy => "happy",
            Self::SummaryNotes => "summary_notes",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Default => "Default",
            Self::Casual => "Casual",
            Self::VeryCasual => "Very Casual",
            Self::Formal => "Formal",
            Self::Happy => "Happy",
            Self::SummaryNotes => "Summary/Notes",
        }
    }

    pub fn description(self) -> &'static str {
        match self {
            Self::Default => "Preserve the transcription without AI rewriting",
            Self::Casual => "Preserve conversational wording without AI rewriting",
            Self::VeryCasual => "Lowercase the transcription locally without AI rewriting",
            Self::Formal => "Preserve the transcription without AI rewriting",
            Self::Happy => "Preserve the transcription without AI rewriting",
            Self::SummaryNotes => "Preserve the transcription without AI rewriting",
        }
    }

    pub fn rewrites(self) -> bool {
        matches!(self, Self::VeryCasual)
    }

    pub fn apply_local(self, raw_text: &str) -> String {
        match self {
            Self::VeryCasual => raw_text.to_lowercase(),
            Self::Default | Self::Casual | Self::Formal | Self::Happy | Self::SummaryNotes => {
                raw_text.to_string()
            }
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ProfileParseError;
