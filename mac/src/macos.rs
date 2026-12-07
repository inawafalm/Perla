use gpui::*;

actions!(herdr, [About, Quit, Hide, HideOthers, ShowAll, Settings, PairPhone]);

pub fn init(cx: &mut App) {
    cx.on_action(|_: &About, _| about());
    cx.on_action(|_: &Quit, cx| cx.quit());
    cx.on_action(|_: &Hide, cx| cx.hide());
    cx.on_action(|_: &HideOthers, cx| cx.hide_other_apps());
    cx.on_action(|_: &ShowAll, cx| cx.unhide_other_apps());
    cx.on_action(|_: &Settings, _| crate::mods::request(crate::mods::Request::Run { name: "app.settings".into(), args: serde_json::Value::Null }));
    cx.on_action(|_: &PairPhone, _| crate::mods::request(crate::mods::Request::Run { name: "perla.pair".into(), args: serde_json::Value::Null }));
    cx.set_menus([Menu::new("Perla").items([
        MenuItem::action("About Perla", About),
        MenuItem::separator(),
        MenuItem::action("Settings…", Settings),
        MenuItem::action("Pair iPhone or iPad…", PairPhone),
        MenuItem::separator(),
        MenuItem::os_submenu("Services", SystemMenuType::Services),
        MenuItem::separator(),
        MenuItem::action("Hide Perla", Hide),
        MenuItem::action("Hide Others", HideOthers),
        MenuItem::action("Show All", ShowAll),
        MenuItem::separator(),
        MenuItem::action("Quit Perla", Quit),
    ])]);
}

/// Under the version in the About panel: Perla is built on Herdr, whose notices it keeps.
const CREDITS: &str = "Perla is built on Herdr (herdr.dev) by the Herdr authors, used under the Apache License 2.0. \
Herdr's license and third-party notices are in the app's Contents/Resources folder.";

/// macOS's own About panel, named Perla whatever the bundle is called.
fn about() {
    use objc2::MainThreadMarker;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2_app_kit::{NSAboutPanelOptionApplicationName, NSAboutPanelOptionApplicationVersion, NSAboutPanelOptionCredits, NSApplication};
    use objc2_foundation::{NSAttributedString, NSDictionary, NSString};

    let Some(mtm) = MainThreadMarker::new() else { return };
    let app = NSApplication::sharedApplication(mtm);
    let name: Retained<AnyObject> = Retained::into_super(Retained::into_super(NSString::from_str("Perla")));
    let version: Retained<AnyObject> = Retained::into_super(Retained::into_super(NSString::from_str(env!("CARGO_PKG_VERSION"))));
    let credits: Retained<AnyObject> = Retained::into_super(Retained::into_super(NSAttributedString::from_nsstring(&NSString::from_str(CREDITS))));
    // SAFETY: AppKit's own keys, each with the value type the About panel documents.
    unsafe {
        let options = NSDictionary::<NSString, AnyObject>::from_retained_objects(
            &[NSAboutPanelOptionApplicationName, NSAboutPanelOptionApplicationVersion, NSAboutPanelOptionCredits],
            &[name, version, credits],
        );
        app.orderFrontStandardAboutPanelWithOptions(&options);
    }
    #[allow(deprecated)]
    app.activateIgnoringOtherApps(true);
}

pub fn action(name: &str) -> Option<Box<dyn Action>> {
    match name {
        "app.quit" => Some(Box::new(Quit)),
        "app.hide" => Some(Box::new(Hide)),
        "app.hide_others" => Some(Box::new(HideOthers)),
        "app.show_all" => Some(Box::new(ShowAll)),
        "app.settings" => Some(Box::new(Settings)),
        _ => None,
    }
}
