// Writes the Swift bindings (scripts/build-engine.sh runs it). Not part of the app.
fn main() {
    uniffi::uniffi_bindgen_main()
}
