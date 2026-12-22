//! Application root. Register gameplay/app plugins here; keep dev tooling in `dev/`.

use bevy::prelude::*;

pub struct AppPlugin;

impl Plugin for AppPlugin {
    fn build(&self, app: &mut App) {
        app.add_plugins(crate::build_info::BuildInfoPlugin::default())
            .add_systems(Startup, spawn_camera);
    }
}

// Placeholder so UI renders in the blank skeleton; games replace it with their own camera.
fn spawn_camera(mut commands: Commands) {
    commands.spawn((Camera2d, Name::new("MainCamera")));
}
