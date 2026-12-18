# KeyForge App Store Review Preflight Checklist (Guideline 4.4)

Run this checklist before TestFlight external beta or App Store submission:

1. **Guideline 4.4.1 (Custom Keyboard Rules):**
   - Record a short App Review demo video showing full typing, swipe, emoji, text expansion, calculator, and personal dictionary working with **Allow Full Access: OFF**.
   - Verify the Globe key (`needsInputModeSwitchKey`) appears on non-Face-ID devices and hides cleanly when iOS renders the system Globe key below the keyboard.
   - Confirm zero app-launching calls from `KeyForgeKeyboard` (reference search inserts plain text/links only).
2. **Guideline 2.3.1 & 5.1.2(i) (Optional BYOK AI Disclosure):**
   - Disclose the off-by-default BYOK AI and HTTPS webhook feature explicitly in App Review Notes (never describe or ship it as a hidden feature).
   - Verify the per-provider consent toggle blocks all AI dispatch until checked, and verify the 1-line payload preview and OTP/secret warning render before dispatch.
   - Confirm HTTPS-only enforcement rejects `http://` URLs with zero plain-HTTP ATS exceptions in `Info.plist`.
3. **Privacy Manifest & Policy URL (`ITMS-91053`):**
   - Publish `PRIVACY.md` at a live HTTPS Privacy Policy URL (required once Full Access is requested).
   - Re-run `scripts/build-ios-rust.sh` and verify every `nm -u` required-reason symbol matches `PrivacyInfo.xcprivacy` in both `KeyForgeApp` and `KeyForgeKeyboard`.
4. **Physical iPhone Hardware Verification:**
   - Run Instruments `VM Tracker` on the oldest target physical iPhone: verify peak `phys_footprint < 35 MB` alongside `os_proc_available_memory()` during sustained tap, swipe, and GIF browsing.
   - Verify `ColdLaunchToFirstKey` `os_signpost` latency is `<= 150 to 200 ms` on physical hardware.
   - Verify Full Access ON -> OFF -> ON transitions and repeated suspend/resume cycles produce zero `0xdead10cc` kills.
5. **Supply-Chain Audit:**
   - Confirm `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, and `cargo deny check` all pass cleanly.
