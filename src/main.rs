#![cfg_attr(not(feature = "dev"), windows_subsystem = "windows")]

#[cfg(all(target_arch = "wasm32", feature = "dev"))]
compile_error!("web builds use --no-default-features");

mod app;
mod build_info;
#[cfg(feature = "dev")]
mod dev;

#[cfg(target_arch = "wasm32")]
use bevy::asset::AssetMetaCheck;
use bevy::prelude::*;
use bevy::window::WindowResolution;

fn main() -> AppExit {
    let window = Window {
        title: env!("CARGO_PKG_NAME").into(),
        // Fixed logical size + scale 1.0 => 1280x720 PNGs on any display.
        resolution: WindowResolution::new(1280, 720).with_scale_factor_override(1.0),
        // The web page provides `<canvas id="bevy">`.
        #[cfg(target_arch = "wasm32")]
        canvas: Some("#bevy".into()),
        ..default()
    };
    let default_plugins = DefaultPlugins.set(WindowPlugin {
        primary_window: Some(window),
        ..default()
    });
    // The static host has no `.meta` files; skip the requests (they 404 otherwise).
    #[cfg(target_arch = "wasm32")]
    let default_plugins = default_plugins.set(AssetPlugin {
        meta_check: AssetMetaCheck::Never,
        ..default()
    });

    let mut app = App::new();
    app.add_plugins(default_plugins).add_plugins(app::AppPlugin);

    #[cfg(feature = "dev")]
    app.add_plugins(dev::DevPlugin);

    app.run()
}
