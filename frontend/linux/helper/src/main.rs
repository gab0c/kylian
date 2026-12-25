//! Records one dictation, sends it to the Kylian backend and prints the text.
//!
//! The Fcitx5 addon starts one process per dictation and talks to it over
//! stdin and stdout; see `session` for the protocol.

mod backend;
mod microphone;
mod session;

use std::process::ExitCode;

use tokio::io::{stdin, stdout, BufReader};

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    let (Some(url), Some(profile), None) = (args.next(), args.next(), args.next()) else {
        eprintln!("usage: kylian-dictate <backend-url> <profile>");
        return ExitCode::from(2);
    };
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("kylian-dictate: {error}");
            return ExitCode::FAILURE;
        }
    };
    let result = runtime.block_on(session::run(
        microphone::DefaultMicrophone,
        &backend::Backend::new(url, profile),
        BufReader::new(stdin()),
        stdout(),
    ));
    // Tokio reads stdin on a thread that cannot be interrupted. Do not wait for it.
    runtime.shutdown_background();
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("kylian-dictate: {error}");
            ExitCode::FAILURE
        }
    }
}
