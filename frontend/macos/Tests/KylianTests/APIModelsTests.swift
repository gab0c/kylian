import Foundation
import Testing
@testable import Kylian

@Suite
struct APIModelsTests {
    @Test
    func dictateResponseDecodesProcessingAndDeliveryState() throws {
        let data = Data(
            """
            {
              "id": "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3",
              "raw_text": "raw",
              "final_text": "raw",
              "mode": "standard",
              "profile": "formal",
              "language": "en",
              "cleanup_status": "failed",
              "rewrite_error_code": "ollama_unavailable",
              "delivery_status": "pending",
              "timings": {
                "transcription_ms": 12,
                "rewrite_ms": 3,
                "total_ms": 15
              }
            }
            """.utf8
        )

        let response = try JSONDecoder().decode(DictateResponse.self, from: data)

        #expect(response.mode == .standard)
        #expect(response.cleanupStatus == .failed)
        #expect(response.rewriteErrorCode == .ollamaUnavailable)
        #expect(response.deliveryStatus == .pending)
        #expect(response.finalText == "raw")
    }

    @Test
    func historySummaryDecodesClipboardFallback() throws {
        let data = Data(
            """
            {
              "id": "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3",
              "created_at": "2026-07-25T12:00:00Z",
              "mode": "standard",
              "profile": "default",
              "language": "en",
              "text_preview": "hello",
              "cleanup_status": "applied",
              "rewrite_error_code": null,
              "delivery_status": "copied_to_clipboard",
              "timings": {
                "transcription_ms": 12,
                "rewrite_ms": 3,
                "total_ms": 15
              },
              "client_metadata": null
            }
            """.utf8
        )

        let response = try JSONDecoder().decode(HistorySummary.self, from: data)

        #expect(response.deliveryStatus == .copiedToClipboard)
        #expect(response.cleanupStatus == .applied)
    }

    @Test
    func noSpeechErrorProvidesMicrophoneGuidance() {
        let error = DictationClientError.api(
            statusCode: 422,
            code: "no_speech_detected",
            message: "No speech was detected."
        )

        #expect(
            error.errorDescription
                == "No speech was detected. Check Sound > Input or reconnect the selected microphone, then try again."
        )
    }

    @Test
    func knownApiCodesUseCalmGuidanceWithoutTechnicalSuffixes() {
        let cases: [(code: String, expected: String)] = [
            (
                "transcription_failed",
                "Transcription failed. Check the backend log, then try again."
            ),
            (
                "audio_too_long",
                "That dictation was too long. Try a shorter one."
            ),
            (
                "model_file_missing",
                "The transcription model is missing. Run scripts/bootstrap-whisper-cpp.sh, then restart the backend."
            ),
            (
                "internal_error",
                "Something went wrong in the backend. Check its log, then try again."
            )
        ]

        for (code, expected) in cases {
            let error = DictationClientError.api(
                statusCode: 500,
                code: code,
                message: "backend message"
            )

            #expect(error.errorDescription == expected)
            #expect(error.errorDescription?.contains("HTTP") == false)
            #expect(error.errorDescription?.contains(code) == false)
        }
    }

    @Test
    func unknownApiCodesFallBackToTheBackendMessageWithoutMetadata() {
        let error = DictationClientError.api(
            statusCode: 500,
            code: "some_future_code",
            message: "Something calm from the backend."
        )

        #expect(error.errorDescription == "Something calm from the backend.")
    }

    @Test
    func httpStatusWithoutEnvelopeIsCalmAndActionable() {
        let error = DictationClientError.httpStatus(502)

        #expect(
            error.errorDescription
                == "The backend returned an unexpected response (HTTP 502). Try again."
        )
    }

    @Test
    func connectivityFailuresExplainHowToRecover() {
        let error = URLError(.cannotConnectToHost)

        #expect(
            DictationClientError.failureMessage(for: error)
                == "Kylian couldn't reach the backend. Start it with scripts/dev.sh, then try again."
        )
    }

    @Test
    func failureMessagePrefersApiGuidanceAndPassesOtherErrorsThrough() {
        let apiError = DictationClientError.api(
            statusCode: 503,
            code: "transcription_binary_missing",
            message: "Transcription binary is not available"
        )
        #expect(
            DictationClientError.failureMessage(for: apiError)
                == "The backend can't find whisper.cpp. Run scripts/bootstrap-whisper-cpp.sh, then restart it."
        )

        let other = TestFailure.persistence
        #expect(
            DictationClientError.failureMessage(for: other)
                == other.localizedDescription
        )
    }
}
