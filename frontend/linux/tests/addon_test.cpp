// Drives the real addon inside a headless Fcitx with a scripted helper.

#include <chrono>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <future>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <fcitx-config/rawconfig.h>
#include <testfrontend_public.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/macros.h>
#include <fcitx-utils/testing.h>
#include <fcitx/addonmanager.h>
#include <fcitx/event.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>

using namespace fcitx;
using namespace std::chrono_literals;

const std::string LogPath = TEST_DIR "/helper.log";
const Key Hotkey(FcitxKey_Control_R, KeyStates(), 105);
const Key F9(FcitxKey_F9, KeyStates(), 75);
const Key Escape(FcitxKey_Escape, KeyStates(), 9);
const Key LetterC(FcitxKey_c, KeyState::Ctrl, 54);

class Test {
public:
    explicit Test(Instance *instance) : instance_(instance) {
        commits_ = instance->watchEvent(
            EventType::InputContextCommitString, EventWatcherPhase::PreInputMethod,
            [this](Event &event) {
                committed_ += static_cast<CommitStringEvent &>(event).text();
            });
    }

    void run() {
        onLoop([this] {
            frontend_ = instance_->addonManager().addon("testfrontend");
            FCITX_ASSERT(frontend_);
            FCITX_ASSERT(instance_->addonManager().addon("kylian"));
            window_ = frontend_->call<ITestFrontend::createInputContext>("app");
            context()->focusIn();
        });
        // Some versions of Fcitx announce the active input method first.
        for (int i = 0; i < 50 && status().empty(); i++) {
            std::this_thread::sleep_for(10ms);
        }
        waitFor([this] { return status().empty(); });

        begin("holding the key inserts the text and reports it");
        press(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        press(Hotkey); // A repeat must not start anything new.
        std::this_thread::sleep_for(350ms);
        release(Hotkey);
        expect("café 🎉", "stop\ninserted\n");
        FCITX_ASSERT(status().empty());

        begin("an ordinary hotkey stays out of the application", "default",
              "F9");
        FCITX_ASSERT(press(F9));
        FCITX_ASSERT(press(F9)) << "repeats as well";
        std::this_thread::sleep_for(350ms);
        FCITX_ASSERT(release(F9));
        expect("café 🎉", "stop\ninserted\n");

        begin("tapping starts hands-free recording and tapping again inserts it");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        std::this_thread::sleep_for(350ms);
        FCITX_ASSERT(status() == "Listening…");
        tap(Hotkey);
        expect("café 🎉", "stop\ninserted\n");
        FCITX_ASSERT(status().empty());

        begin("tapping works with an ordinary hotkey", "default", "F9");
        FCITX_ASSERT(press(F9));
        FCITX_ASSERT(release(F9));
        waitFor([this] { return status() == "Listening…"; });
        FCITX_ASSERT(press(F9));
        FCITX_ASSERT(press(F9)) << "repeats while stopping";
        FCITX_ASSERT(release(F9));
        expect("café 🎉", "stop\ninserted\n");
        FCITX_ASSERT(status().empty());

        begin("Escape cancels hands-free recording");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        FCITX_ASSERT(press(Escape));
        FCITX_ASSERT(release(Escape));
        expect("", "cancelled\n");
        FCITX_ASSERT(status().empty());

        begin("a shortcut with the hotkey does not stop hands-free recording");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        FCITX_ASSERT(!press(Hotkey));
        FCITX_ASSERT(!press(LetterC));
        release(LetterC);
        release(Hotkey);
        std::this_thread::sleep_for(100ms);
        FCITX_ASSERT(status() == "Listening…");
        tap(Hotkey);
        expect("café 🎉", "stop\ninserted\n");

        begin("leaving the field during hands-free recording keeps the text",
              "slow");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        onLoop([this] { context()->focusOut(); });
        std::this_thread::sleep_for(600ms);
        expect("", "stop\n");
        onLoop([this] { context()->focusIn(); });
        tap(Hotkey);
        waitFor([] {
            return log().find("inserted\n") != std::string::npos &&
                   log().find("cancelled\n") != std::string::npos;
        });
        FCITX_ASSERT(committed() == "slow text");
        FCITX_ASSERT(status().empty());

        begin("Escape cancels a recording and stays out of the application");
        press(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        FCITX_ASSERT(press(Escape));
        FCITX_ASSERT(release(Escape));
        release(Hotkey);
        expect("", "cancelled\n");
        FCITX_ASSERT(status().empty());
        FCITX_ASSERT(!press(Escape)) << "Escape works normally again";
        release(Escape);

        begin("Escape cancels a running transcription", "slow");
        hold();
        FCITX_ASSERT(press(Escape));
        release(Escape);
        expect("", "stop\nnot inserted\n");

        begin("a shortcut with the hotkey still reaches the application");
        FCITX_ASSERT(!press(Hotkey));
        FCITX_ASSERT(!press(LetterC));
        release(LetterC);
        release(Hotkey);
        expect("", "cancelled\n");

        begin("text without a field waits for a tap, even if recording fails",
              "slow");
        dictateAndLeave();
        expect("", "stop\n");
        dictateAndLeave();
        expect("", "stop\nstop\n");
        begin("tapping inserts everything that waited", "unavailable");
        press(Hotkey);
        std::this_thread::sleep_for(100ms);
        release(Hotkey);
        expect("slow text slow text", "inserted\ninserted\n");

        begin("other windows closing do not disturb a recording");
        press(Hotkey);
        onLoop([this] {
            frontend_->call<ITestFrontend::destroyInputContext>(
                frontend_->call<ITestFrontend::createInputContext>("other"));
        });
        std::this_thread::sleep_for(350ms);
        release(Hotkey);
        expect("café 🎉", "stop\ninserted\n");

        begin("waiting text is inserted only once");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        FCITX_ASSERT(committed().empty());
        FCITX_ASSERT(press(Escape));
        FCITX_ASSERT(release(Escape));
        expect("", "cancelled\n");

        begin("an error inserts nothing", "error");
        hold();
        expect("", "stop\nnot inserted\n");
        FCITX_ASSERT(status().empty());

        begin("a crashed helper does not block the next dictation", "crash");
        hold();
        waitFor([this] { return status().empty(); });
        begin("dictation after a crash");
        hold();
        expect("café 🎉", "stop\ninserted\n");

        begin("password fields are left alone");
        setCapabilities(CapabilityFlag::Password);
        hold();
        setCapabilities(CapabilityFlags());
        std::this_thread::sleep_for(100ms);
        expect("", "");

        begin("moving into a password field keeps the text out of it", "slow");
        hold();
        setCapabilities(CapabilityFlag::Password);
        std::this_thread::sleep_for(600ms);
        expect("", "stop\n");
        setCapabilities(CapabilityFlags());
        press(Hotkey);
        release(Hotkey);
        // The tap started a second helper, so the two log in any order.
        waitFor([] {
            return log().find("inserted\n") != std::string::npos &&
                   log().find("cancelled\n") != std::string::npos;
        });
        FCITX_ASSERT(committed() == "slow text");

        begin("moving into a password field during hands-free stops safely",
              "slow");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening…"; });
        setCapabilities(CapabilityFlag::Password);
        tap(Hotkey);
        std::this_thread::sleep_for(600ms);
        expect("", "stop\n");
        setCapabilities(CapabilityFlags());
        tap(Hotkey);
        waitFor([] {
            return log().find("inserted\n") != std::string::npos &&
                   log().find("cancelled\n") != std::string::npos;
        });
        FCITX_ASSERT(committed() == "slow text");

        begin("live preview updates the popup while speaking and finalizing",
              "preview");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening: First words and café 🎉"; });
        FCITX_ASSERT(committed().empty()) << "preview never touches the document";
        tap(Hotkey);
        waitFor([this] { return status() == "First words and café 🎉 …"; });
        expect("First words and café 🎉!", "stop\ninserted\n");
        FCITX_ASSERT(status().empty());

        begin("Escape cancels a live preview without inserting anything",
              "preview");
        tap(Hotkey);
        waitFor([this] { return status() == "Listening: First words and café 🎉"; });
        FCITX_ASSERT(press(Escape));
        FCITX_ASSERT(release(Escape));
        expect("", "cancelled\n");
        FCITX_ASSERT(status().empty());

        begin("long live previews are clipped cleanly on a UTF-8 word boundary",
              "longpreview");
        tap(Hotkey);
        waitFor([this] { return status().rfind("Listening: …", 0) == 0; });
        FCITX_ASSERT(status().find("café 🎉") != std::string::npos) << status();
        tap(Hotkey);
        expect("long final", "stop\ninserted\n");

        begin("a text field that is closed while recording");
        press(Hotkey);
        std::this_thread::sleep_for(350ms);
        onLoop([this] {
            frontend_->call<ITestFrontend::destroyInputContext>(window_);
            window_ = frontend_->call<ITestFrontend::createInputContext>("app");
        });
        std::this_thread::sleep_for(200ms);
        expect("", "stop\n");

        onLoop([this] {
            frontend_->call<ITestFrontend::destroyInputContext>(window_);
            commits_.reset();
            instance_->exit();
        });
    }

private:
    // Fcitx is single-threaded, so everything that touches it runs there.
    void onLoop(const std::function<void()> &task) {
        std::promise<void> done;
        instance_->eventDispatcher().schedule([&] {
            task();
            done.set_value();
        });
        done.get_future().wait();
    }

    InputContext *context() {
        return instance_->inputContextManager().findByUUID(window_);
    }

    bool key(const Key &key, bool isRelease) {
        bool accepted = false;
        onLoop([&] {
            accepted = frontend_->call<ITestFrontend::sendKeyEvent>(
                window_, key, isRelease);
        });
        return accepted;
    }
    bool press(const Key &which) { return key(which, false); }
    bool release(const Key &which) { return key(which, true); }
    void tap(const Key &which) {
        press(which);
        release(which);
    }
    void hold() {
        press(Hotkey);
        std::this_thread::sleep_for(350ms);
        release(Hotkey);
    }

    void dictateAndLeave() {
        press(Hotkey);
        std::this_thread::sleep_for(350ms);
        onLoop([this] { context()->focusOut(); });
        std::this_thread::sleep_for(600ms);
    }

    std::string committed() {
        std::string committed;
        onLoop([&] { committed = committed_; });
        return committed;
    }

    void setCapabilities(CapabilityFlags flags) {
        onLoop([&] { context()->setCapabilityFlags(flags); });
    }

    std::string status() {
        std::string status;
        onLoop([&] { status = context()->inputPanel().auxUp().toString(); });
        return status;
    }

    static std::string log() {
        std::stringstream content;
        content << std::ifstream(LogPath).rdbuf();
        return content.str();
    }

    void begin(const std::string &name, const std::string &profile = "default",
               const std::string &hotkey = "Control_R") {
        FCITX_INFO() << "--- " << name;
        std::ofstream(LogPath, std::ios::trunc);
        onLoop([&] {
            committed_.clear();
            RawConfig config;
            config.setValueByPath("Profile", profile);
            config.setValueByPath("Hotkey/0", hotkey);
            instance_->addonManager().addon("kylian")->setConfig(config);
        });
    }

    static void waitFor(const std::function<bool()> &condition) {
        for (int i = 0; i < 300; i++) {
            if (condition()) {
                return;
            }
            std::this_thread::sleep_for(10ms);
        }
        FCITX_ASSERT(false) << "timed out, helper log: " << log();
    }

    void expect(const std::string &committed, const std::string &expectedLog) {
        waitFor([&] { return log().size() >= expectedLog.size(); });
        FCITX_ASSERT(this->committed() == committed) << this->committed();
        FCITX_ASSERT(log() == expectedLog) << "helper log: " << log();
    }

    Instance *instance_;
    AddonInstance *frontend_ = nullptr;
    ICUUID window_;
    std::string committed_;
    std::unique_ptr<HandlerTableEntry<EventHandler>> commits_;
};

int main() {
    setupTestingEnvironment(TEST_DIR, {FCITX_INSTALL_ADDONDIR}, {"data"});
    setenv("KYLIAN_TEST_LOG", LogPath.c_str(), 1);
    char name[] = "addon-test";
    char disable[] = "--disable=all";
    char enable[] = "--enable=kylian,testfrontend,testim,testui";
    char *argv[] = {name, disable, enable};
    Instance instance(FCITX_ARRAY_SIZE(argv), argv);
    instance.addonManager().registerDefaultLoader(nullptr);
    Test test(&instance);
    std::thread thread([&test] { test.run(); });
    instance.exec();
    thread.join();
    return 0;
}
