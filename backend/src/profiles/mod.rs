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
            Self::Default => "Light, natural cleanup that preserves tone and meaning",
            Self::Casual => "Relaxed conversational wording that preserves meaning",
            Self::VeryCasual => {
                "Lowercase, very informal current wording without invented slang or intent"
            }
            Self::Formal => "Polished, professional wording without added facts",
            Self::Happy => "Warm, positive wording that preserves the underlying message",
            Self::SummaryNotes => "A concise summary or structured notes with useful bullets",
        }
    }

    pub fn rewrites(self) -> bool {
        true
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ProfileParseError;
