// Hold or tap a key, speak, and the text appears at the cursor.
//
// This addon owns the key, the status popup and the insertion. Recording and
// the backend belong to the `kylian-dictate` helper, which runs once per
// dictation. helper/src/session.rs describes how the two talk.

#include <fcntl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <memory>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <fcitx-config/configuration.h>
#include <fcitx-config/iniparser.h>
#include <notifications_public.h>
#include <fcitx-utils/event.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/unixfd.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addoninstance.h>
#include <fcitx/addonmanager.h>
#include <fcitx/event.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>

namespace kylian {

using namespace fcitx;

constexpr auto ConfigPath = "conf/kylian.conf";
// A press shorter than this toggles hands-free recording; a longer one stops
// on release.
constexpr auto TapLimit = std::chrono::milliseconds(300);

// What the helper understands, see helper/src/session.rs.
constexpr std::string_view Stop = "stop\n";
constexpr std::string_view Inserted = "inserted\n";

FCITX_CONFIGURATION(
    Config,
    KeyListOption hotkey{this,
                         "Hotkey",
                         "Dictation key",
                         {Key("Control_R")},
                         KeyListConstrain({KeyConstrainFlag::AllowModifierLess,
                                           KeyConstrainFlag::AllowModifierOnly})};
    Option<std::string> profile{this, "Profile", "Profile", "default"};
    Option<std::string> backend{this, "Backend", "Backend address",
                                "http://127.0.0.1:8787"};);

// Starts the helper and returns our end of the socket that is its stdin and
// stdout. Closing it cancels the dictation.
UnixFD startHelper(const Config &config) {
    int fds[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0) {
        return {};
    }
    UnixFD ours = UnixFD::own(fds[0]);
    UnixFD theirs = UnixFD::own(fds[1]);
    fcntl(ours.fd(), F_SETFL, O_NONBLOCK);

    const char *argv[] = {KYLIAN_HELPER, config.backend->c_str(),
                          config.profile->c_str(), nullptr};
    const pid_t child = fork();
    if (child < 0) {
        return {};
    }
    if (child == 0) {
        // Fork twice so that init, not Fcitx, reaps the helper.
        const pid_t helper = fork();
        if (helper == 0) {
            dup2(theirs.fd(), STDIN_FILENO);
            dup2(theirs.fd(), STDOUT_FILENO);
            execv(argv[0], const_cast<char **>(argv));
        }
        _exit(helper < 0 ? 1 : 0);
    }
    int status = 0;
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {
    }
    return ours;
}

void tell(const UnixFD &helper, std::string_view command) {
    // The helper may already be gone, which its closed socket reports.
    [[maybe_unused]] auto sent =
        send(helper.fd(), command.data(), command.size(), MSG_NOSIGNAL);
}

// Shows a popup at the cursor. Unlike preedit text it never touches the
// document, so cancelling leaves the text and the selection as they were.
void showStatus(InputContext *ic, const std::string &status) {
    ic->inputPanel().setAuxUp(status.empty() ? Text() : Text(status));
    ic->updateUserInterface(UserInterfaceComponent::InputPanel);
}

// Keeps the cursor popup compact during long dictations by showing the tail
// on a UTF-8 word boundary.
std::string clipPreview(std::string_view text) {
    constexpr size_t MaxChars = 72;
    constexpr size_t KeepChars = 70;
    std::vector<size_t> starts;
    starts.reserve(text.size());
    for (size_t i = 0; i < text.size(); ++i) {
        if ((static_cast<unsigned char>(text[i]) & 0xC0) != 0x80) {
            starts.push_back(i);
        }
    }
    if (starts.size() <= MaxChars) {
        return std::string(text);
    }
    size_t cutIndex = starts.size() - KeepChars;
    const size_t searchEnd = std::min(starts.size(), cutIndex + 16);
    for (size_t i = cutIndex; i < searchEnd; ++i) {
        if (text[starts[i]] == ' ' && i + 1 < starts.size()) {
            cutIndex = i + 1;
            break;
        }
    }
    return "…" + std::string(text.substr(starts[cutIndex]));
}

void insert(InputContext *ic, const std::string &text) {
    // Keeps what the active input method was composing, such as half a Korean
    // syllable. One commit for all of it: compositors can drop the first of two.
    const auto pending = ic->inputPanel().clientPreedit().toStringForCommit();
    ic->reset();
    ic->commitString(pending + text);
}

// Dictated text must never end up in a password field, nor a password in the
// dictation history.
bool isPassword(InputContext *ic) {
    return ic->capabilityFlags().test(CapabilityFlag::Password);
}

class Kylian final : public AddonInstance {
public:
    explicit Kylian(Instance *instance) : instance_(instance) {
        reloadConfig();
        keyWatcher_ = instance->watchEvent(
            EventType::InputContextKeyEvent, EventWatcherPhase::PreInputMethod,
            [this](Event &event) { onKey(static_cast<KeyEvent &>(event)); });
        focusWatcher_ = instance->watchEvent(
            EventType::InputContextFocusOut, EventWatcherPhase::Default,
            [this](Event &event) {
                auto *ic = static_cast<InputContextEvent &>(event).inputContext();
                if (target_.get() == ic) {
                    showStatus(ic, "");
                }
                onFieldLeft(ic);
            });
        // A window that closes does not lose focus first.
        closeWatcher_ = instance->watchEvent(
            EventType::InputContextDestroyed, EventWatcherPhase::Default,
            [this](Event &event) {
                onFieldLeft(
                    static_cast<InputContextEvent &>(event).inputContext());
            });
    }

    const Configuration *getConfig() const override { return &config_; }
    void setConfig(const RawConfig &config) override {
        config_.load(config, true);
        safeSaveAsIni(config_, ConfigPath);
    }
    void reloadConfig() override { readAsIni(config_, ConfigPath); }

private:
    enum class State { Idle, Holding, HandsFree, Transcribing };

    bool isRecording() const {
        return state_ == State::Holding || state_ == State::HandsFree;
    }

    // Text that lost its text field, kept until the user says where it goes.
    struct Waiting {
        std::string text;
        UnixFD helper;
    };

    // Keeps a key away from the application. A modifier does nothing on its own
    // and is passed on, because GNOME would otherwise turn Ctrl+C into "c".
    void take(KeyEvent &event) {
        if (!event.key().isModifier()) {
            event.filterAndAccept();
        }
        if (!event.isRelease()) {
            held_.insert(event.rawKey().code());
            heldIn_ = event.inputContext()->watch();
        }
    }

    void onKey(KeyEvent &event) {
        const int code = event.rawKey().code();
        if (held_.count(code)) {
            // Repeats and the release belong to us like the press.
            take(event);
            if (event.isRelease()) {
                held_.erase(code);
                if (code == hotkeyCode_) {
                    hotkeyCode_ = 0;
                    onHotkeyReleased(event.inputContext());
                }
            }
            return;
        }
        if (event.isRelease() || !code) {
            return;
        }
        // Compare only the symbol: modifiers of the hotkey may still be down.
        if (state_ != State::Idle && event.key().sym() == FcitxKey_Escape) {
            take(event);
            hotkeyCode_ = 0;
            finish();
            return;
        }
        // Another key makes a held modifier an ordinary shortcut like Ctrl+C.
        if (hotkeyIsModifier_ && held_.count(hotkeyCode_)) {
            hotkeyCode_ = 0;
            if (state_ == State::Holding) {
                finish();
            }
            return;
        }
        auto *ic = event.inputContext();
        if (event.key().checkKeyList(*config_.hotkey) &&
            (state_ == State::HandsFree || !isPassword(ic))) {
            take(event);
            if (state_ == State::Holding ||
                (state_ == State::HandsFree && hotkeyCode_ != 0)) {
                return;
            }
            hotkeyCode_ = code;
            hotkeyIsModifier_ = event.key().isModifier();
            pressedAt_ = std::chrono::steady_clock::now();
            if (state_ == State::Idle) {
                start(ic);
            }
        }
    }

    void start(InputContext *ic) {
        helper_ = startHelper(config_);
        if (!helper_.isValid()) {
            notify("Dictation could not start.");
            return;
        }
        target_ = ic->watch();
        inbox_.clear();
        preview_.clear();
        listening_ = false;
        state_ = State::Holding;
        helperEvents_ = instance_->eventLoop().addIOEvent(
            helper_.fd(), IOEventFlag::In,
            [this](EventSourceIO *, int, IOEventFlags) {
                onHelperEvent();
                return true;
            });
    }

    void onHotkeyReleased(InputContext *ic) {
        const bool tapped =
            std::chrono::steady_clock::now() - pressedAt_ < TapLimit;
        if (state_ == State::HandsFree) {
            transcribe();
            return;
        }
        if (state_ == State::Holding) {
            if (!tapped) {
                transcribe();
                return;
            }
            if (!waiting_.empty() || isPassword(ic)) {
                finish();
            } else {
                state_ = State::HandsFree;
                return;
            }
        }
        if (tapped && !waiting_.empty() && !isPassword(ic)) {
            std::string text;
            for (const auto &dictation : waiting_) {
                text += (text.empty() ? "" : " ") + dictation.text;
            }
            insert(ic, text);
            for (const auto &dictation : waiting_) {
                tell(dictation.helper, Inserted);
            }
            waiting_.clear();
        }
    }

    void onFieldLeft(InputContext *ic) {
        if (heldIn_.get() == ic) {
            // Releases may now go somewhere we cannot see.
            held_.clear();
            hotkeyCode_ = 0;
        }
        if (target_.get() != ic) {
            return;
        }
        target_.unwatch();
        // Never leave the microphone on.
        if (isRecording()) {
            transcribe();
        }
    }

    void transcribe() {
        tell(helper_, Stop);
        state_ = State::Transcribing;
        updateStatus();
    }

    void updateStatus() {
        auto *ic = target_.get();
        if (!ic) {
            return;
        }
        if (isRecording()) {
            if (!preview_.empty()) {
                showStatus(ic, "Listening: " + clipPreview(preview_));
            } else if (listening_) {
                showStatus(ic, "Listening…");
            }
        } else if (state_ == State::Transcribing) {
            showStatus(ic,
                       preview_.empty() ? "…" : clipPreview(preview_) + " …");
        }
    }

    void onHelperEvent() {
        char buffer[4096];
        const auto size = read(helper_.fd(), buffer, sizeof(buffer));
        if (size < 0 && (errno == EAGAIN || errno == EINTR)) {
            return;
        }
        if (size <= 0) {
            finish();
            notify("Dictation stopped unexpectedly.");
            return;
        }
        inbox_.append(buffer, size);
        for (auto end = inbox_.find('\0');
             state_ != State::Idle && end != std::string::npos;
             end = inbox_.find('\0')) {
            const auto message = inbox_.substr(0, end);
            inbox_.erase(0, end + 1);
            onHelperMessage(message);
        }
    }

    void onHelperMessage(std::string_view message) {
        constexpr std::string_view preview = "preview:";
        constexpr std::string_view text = "text:";
        constexpr std::string_view error = "error:";
        if (message == "listening") {
            listening_ = true;
            updateStatus();
        } else if (message.substr(0, preview.size()) == preview) {
            preview_ = std::string(message.substr(preview.size()));
            updateStatus();
        } else if (message.substr(0, text.size()) == text) {
            onText(std::string(message.substr(text.size())));
        } else if (message.substr(0, error.size()) == error) {
            finish();
            notify(std::string(message.substr(error.size())));
        }
    }

    void onText(const std::string &text) {
        auto *ic = target_.get();
        auto helper = finish();
        if (ic && !isPassword(ic)) {
            insert(ic, text);
            tell(helper, Inserted);
            return;
        }
        waiting_.push_back({text, std::move(helper)});
        notify("Your text is ready. Click where it should go and tap " +
               Key::keyListToString(*config_.hotkey,
                                    KeyStringFormat::Localized) +
               ".");
    }

    // Ends the dictation. The helper stops once the returned socket is gone.
    UnixFD finish() {
        state_ = State::Idle;
        listening_ = false;
        preview_.clear();
        // This can run inside the event's own callback, so it stays allocated
        // until the next dictation.
        helperEvents_->setEnabled(false);
        if (auto *ic = target_.get()) {
            showStatus(ic, "");
        }
        target_.unwatch();
        return std::move(helper_);
    }

    void notify(const std::string &message) {
        auto *notifications =
            instance_->addonManager().addon("notifications", true);
        if (!notifications) {
            FCITX_WARN() << "Kylian: " << message;
            return;
        }
        notifications->call<INotifications::sendNotification>(
            "Kylian", 0, "audio-input-microphone", "Kylian", message,
            std::vector<std::string>{}, -1, nullptr, nullptr);
    }

    Instance *instance_;
    Config config_;
    std::unique_ptr<HandlerTableEntry<EventHandler>> keyWatcher_;
    std::unique_ptr<HandlerTableEntry<EventHandler>> focusWatcher_;
    std::unique_ptr<HandlerTableEntry<EventHandler>> closeWatcher_;

    // Keycodes of the keys we took that are still down, and where.
    std::set<int> held_;
    TrackableObjectReference<InputContext> heldIn_;
    int hotkeyCode_ = 0;
    bool hotkeyIsModifier_ = false;

    State state_ = State::Idle;
    bool listening_ = false;
    std::string preview_;
    std::chrono::steady_clock::time_point pressedAt_;
    // The field that receives the text. Empty once the user has left it.
    TrackableObjectReference<InputContext> target_;
    UnixFD helper_;
    std::unique_ptr<EventSourceIO> helperEvents_;
    std::string inbox_;
    std::vector<Waiting> waiting_;
};

class KylianFactory final : public AddonFactory {
    AddonInstance *create(AddonManager *manager) override {
        return new Kylian(manager->instance());
    }
};

} // namespace kylian

FCITX_ADDON_FACTORY(kylian::KylianFactory)
