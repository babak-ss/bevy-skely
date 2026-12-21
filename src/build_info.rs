//! Build identity (name, version, track, commit) surfaced in the log, window title and a corner label.
//!
//! CI sets `RELEASE_NAME`, `RELEASE_TRACK` and `RELEASE_COMMIT` at compile time; without
//! track and commit the build is a dev build (`+dev`).

use bevy::prelude::*;

#[derive(Resource, Reflect, Clone, Debug)]
#[reflect(Resource)]
pub struct BuildInfo {
    pub name: &'static str,
    pub version: &'static str,
    pub track: Option<&'static str>,
    pub commit: Option<&'static str>,
}

impl BuildInfo {
    pub const fn compiled() -> Self {
        Self {
            name: match option_env!("RELEASE_NAME") {
                Some(name) => name,
                None => env!("CARGO_PKG_NAME"),
            },
            version: env!("CARGO_PKG_VERSION"),
            track: option_env!("RELEASE_TRACK"),
            commit: option_env!("RELEASE_COMMIT"),
        }
    }

    /// `0.3.0 (web, a1b2c3d)` for shipped builds, `0.3.0+dev` otherwise.
    pub fn display(&self) -> String {
        match (self.track, self.commit) {
            (Some(track), Some(commit)) => format!("{} ({track}, {commit})", self.version),
            _ => format!("{}+dev", self.version),
        }
    }

    /// Window / page title: `<name> <version>`, plus `+dev` for dev builds.
    pub fn title(&self) -> String {
        match (self.track, self.commit) {
            (Some(_), Some(_)) => format!("{} {}", self.name, self.version),
            _ => format!("{} {}+dev", self.name, self.version),
        }
    }
}

pub struct BuildInfoPlugin {
    pub show_label: bool,
}

impl Default for BuildInfoPlugin {
    fn default() -> Self {
        Self { show_label: true }
    }
}

impl Plugin for BuildInfoPlugin {
    fn build(&self, app: &mut App) {
        app.register_type::<BuildInfo>()
            .insert_resource(BuildInfo::compiled())
            .add_systems(Startup, (log_build_info, set_window_titles));
        if self.show_label {
            app.add_systems(Startup, spawn_label);
        }
    }
}

fn log_build_info(info: Res<BuildInfo>) {
    info!("{} {}", info.name, info.display());
}

fn set_window_titles(info: Res<BuildInfo>, mut windows: Query<&mut Window>) {
    for mut window in &mut windows {
        window.title = info.title();
    }
    // winit ignores the window title on the web, so set the page title itself.
    #[cfg(target_arch = "wasm32")]
    if let Some(document) = web_sys::window().and_then(|w| w.document()) {
        document.set_title(&info.title());
    }
}

fn spawn_label(mut commands: Commands, info: Res<BuildInfo>) {
    commands.spawn((
        Name::new("VersionLabel"),
        Text::new(info.display()),
        TextFont {
            font_size: FontSize::Px(12.0),
            ..default()
        },
        TextColor(Color::srgba(1.0, 1.0, 1.0, 0.4)),
        Node {
            position_type: PositionType::Absolute,
            right: px(8),
            bottom: px(8),
            ..default()
        },
    ));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app_with(plugin: BuildInfoPlugin) -> App {
        let mut app = App::new();
        app.add_plugins(MinimalPlugins).add_plugins(plugin);
        app.world_mut().spawn(Window::default());
        app.update();
        app
    }

    fn label_count(app: &mut App) -> usize {
        let world = app.world_mut();
        world
            .query::<&Name>()
            .iter(world)
            .filter(|n| n.as_str() == "VersionLabel")
            .count()
    }

    #[test]
    fn shipped_display_names_track_and_commit() {
        let b = BuildInfo {
            name: "game",
            version: "0.3.0",
            track: Some("web"),
            commit: Some("a1b2c3d"),
        };
        assert_eq!(b.display(), "0.3.0 (web, a1b2c3d)");
        assert_eq!(b.title(), "game 0.3.0");
    }

    #[test]
    fn dev_display_is_plus_dev() {
        let b = BuildInfo {
            name: "game",
            version: "0.3.0",
            track: None,
            commit: None,
        };
        assert_eq!(b.display(), "0.3.0+dev");
        assert_eq!(b.title(), "game 0.3.0+dev");
    }

    #[test]
    fn plugin_sets_resource_title_and_label() {
        let mut app = app_with(BuildInfoPlugin::default());
        assert!(app.world().get_resource::<BuildInfo>().is_some());
        let expected = BuildInfo::compiled().title();
        let world = app.world_mut();
        let titles: Vec<String> = world
            .query::<&Window>()
            .iter(world)
            .map(|w| w.title.clone())
            .collect();
        assert_eq!(titles, vec![expected]);
        assert_eq!(label_count(&mut app), 1);
    }

    #[test]
    fn label_off_spawns_no_label() {
        let mut app = app_with(BuildInfoPlugin { show_label: false });
        assert_eq!(label_count(&mut app), 0);
    }
}
