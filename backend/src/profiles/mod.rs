use serde::Serialize;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Profile {
    Default,
    Email,
    Notes,
    Code,
    Casual,
    Raw,
}

impl Profile {
    pub const ALL: [Profile; 6] = [
        Profile::Default,
        Profile::Email,
        Profile::Notes,
        Profile::Code,
        Profile::Casual,
        Profile::Raw,
    ];

    pub fn parse(value: &str) -> Result<Self, ProfileParseError> {
        match value {
            "default" => Ok(Self::Default),
            "email" => Ok(Self::Email),
            "notes" => Ok(Self::Notes),
            "code" => Ok(Self::Code),
            "casual" => Ok(Self::Casual),
            "raw" => Ok(Self::Raw),
            _ => Err(ProfileParseError),
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::Default => "default",
            Self::Email => "email",
            Self::Notes => "notes",
            Self::Code => "code",
            Self::Casual => "casual",
            Self::Raw => "raw",
        }
    }

    pub fn description(self) -> &'static str {
        match self {
            Self::Default => "Natural cleanup while preserving meaning",
            Self::Email => "Professional, concise email-ready text",
            Self::Notes => "Structured notes and bullets where appropriate",
            Self::Code => "Preserve technical terms, identifiers, and code-like phrases",
            Self::Casual => "Friendly conversational wording",
            Self::Raw => "Return the transcription unchanged",
        }
    }

    pub fn rewrites(self) -> bool {
        self != Self::Raw
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ProfileParseError;
