//! Application root. Register gameplay/app plugins here; keep dev tooling in `dev/`.

use bevy::prelude::*;

pub struct AppPlugin;

impl Plugin for AppPlugin {
    fn build(&self, app: &mut App) {
        app.add_plugins(crate::build_info::BuildInfoPlugin::default());
    }
}
