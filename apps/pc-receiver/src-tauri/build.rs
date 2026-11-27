fn main() {
    #[cfg(target_os = "macos")]
    {
        for source in [
            "src/mac_clipboard.m",
            "src/mac_power.m",
            "src/mac_focus.m",
            "src/mac_permissions.m",
        ] {
            println!("cargo:rerun-if-changed={source}");
        }
        cc::Build::new()
            .file("src/mac_clipboard.m")
            .file("src/mac_power.m")
            .file("src/mac_focus.m")
            .file("src/mac_permissions.m")
            .flag("-fobjc-arc")
            .compile("pk_clipboard");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=ApplicationServices");
        println!("cargo:rustc-link-lib=framework=IOKit");
        println!("cargo:rustc-link-lib=framework=CoreBluetooth");
    }
    #[cfg(target_os = "windows")]
    {
        println!("cargo:rerun-if-changed=src/windows_power.c");
        cc::Build::new()
            .file("src/windows_power.c")
            .compile("pk_windows_power");
        println!("cargo:rustc-link-lib=PowrProf");
    }
    tauri_build::build()
}
