//! Generates the Swift bindings, header and modulemap from the built library.
//! Run by `scripts/build-xcframework.sh`.

fn main() {
    uniffi::uniffi_bindgen_swift()
}
