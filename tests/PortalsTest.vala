// The portal backends, called over D-Bus the way xdg-desktop-portal calls them

private const string PATH = "/org/freedesktop/portal/desktop";

private Fakes fakes;
private DBusConnection bus;
private string home;
private uint requests = 0;

// A call that is waiting for the person, or done
private class Call {
    public Variant? reply = null;
    public string? failure = null;

    public bool done () {
        return reply != null || failure != null;
    }

    public uint32 response () {
        return reply.get_child_value (0).get_uint32 ();
    }

    public Variant? result (string key) {
        return reply.get_child_value (1).lookup_value (key, null);
    }
}

private Call call (string iface, string method, string parameters, string object_path = PATH) {
    var state = new Call ();
    try {
        bus.call.begin (
            bus.unique_name, object_path, iface, method,
            parameters == "" ? null : Variant.parse (null, parameters), null, DBusCallFlags.NONE, -1, null,
            (obj, res) => {
                try {
                    state.reply = bus.call.end (res);
                } catch (Error e) {
                    state.failure = e.message;
                }
            }
        );
    } catch (VariantParseError e) {
        error ("%s: %s", parameters, e.message);
    }
    return state;
}

private Call portal (string name, string method, string parameters) {
    return call ("org.freedesktop.impl.portal." + name, method, parameters);
}

private void finish (Call state) {
    wait_for (() => state.done ());
    if (state.failure != null) {
        error ("%s", state.failure);
    }
}

private string handle () {
    return "/org/freedesktop/portal/desktop/request/r%u".printf (++requests);
}

private Gtk.Window? window_of (Type type) {
    foreach (var window in Gtk.Window.list_toplevels ()) {
        if (window.get_type ().is_a (type) && window.visible) {
            return (Gtk.Window) window;
        }
    }
    return null;
}

private Gtk.Window shown (Type type) {
    wait_for (() => window_of (type) != null);
    return window_of (type);
}

private void settle (uint ms = 150) {
    var until = get_monotonic_time () + ms * 1000;
    while (get_monotonic_time () < until) {
        MainContext.default ().iteration (false);
        Thread.usleep (2000);
    }
}

private void access_returns_the_answer_and_choices () {
    var state = portal ("Access", "AccessDialog", (
        "(objectpath '%s', 'org.example.Editor', '', 'Camera', 'Sub', 'Body', {'icon': <'camera-symbolic'>, " +
        "'deny_label': <'No'>, 'grant_label': <'Yes'>, 'modal': <false>, 'choices': <[" +
        "('keep', 'Remember', @a(ss) [], 'false'), ('quality', 'Quality', [('lo', 'Low'), ('hi', 'High')], 'lo')]>})"
    ).printf (handle ()));
    var dialog = (Access.Dialog) shown (typeof (Access.Dialog));
    assert_false (dialog.modal);
    assert_cmpstr (dialog.secondary_text, EQ, "Sub\n\nBody");

    var check = (Gtk.CheckButton) all (dialog, typeof (Gtk.CheckButton))[0];
    check.active = true;
    var combo = (Gtk.ComboBox) all (dialog, typeof (Gtk.ComboBox))[0];
    combo.active_id = "hi";
    button_labelled (dialog, "Yes").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    var choices = state.result ("choices");
    assert_cmpstr (choices.print (false), EQ, "[('keep', 'true'), ('quality', 'hi')]");
}

private void access_refusal_and_withdrawal () {
    var request = handle ();
    var options = "(objectpath '%s', '', '', 'T', 'S', '', {'destructive': <true>})";
    var state = portal ("Access", "AccessDialog", options.printf (request));
    var dialog = (Access.Dialog) shown (typeof (Access.Dialog));
    assert_true (dialog.action_type == DESTRUCTIVE);
    button_labelled (dialog, "Don't Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
    assert_null (state.result ("choices"));

    // xdg-desktop-portal closes the request when the app goes away
    request = handle ();
    state = portal ("Access", "AccessDialog", options.printf (request));
    shown (typeof (Access.Dialog));
    finish (call ("org.freedesktop.impl.portal.Request", "Close", "", request));
    finish (state);
    assert_cmpuint (state.response (), EQ, 2);
}

private void access_location_is_worded_for_the_app () {
    var state = portal ("Access", "AccessDialog", (
        "(objectpath '%s', 'org.example.Editor', '', 'T', 'S', '', {'icon': <'find-location-symbolic'>, " +
        "'grant_label': <'Yes'>})"
    ).printf (handle ()));
    var dialog = (PortalDialog) shown (typeof (Access.LocationDialog));
    assert_cmpstr (dialog.title, EQ, "“Editor” wants to access your location");
    // The wording of its buttons is not the app's to choose
    button_labelled (dialog, "Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
}

private void account_details_are_shared_only_if_allowed () {
    var parameters = "(objectpath '%s', 'org.example.Editor', '', {'reason': <'to sign documents'>})";
    var state = portal ("Account", "GetUserInformation", parameters.printf (handle ()));
    var dialog = (Account.Dialog) shown (typeof (Account.Dialog));
    assert_cmpstr (dialog.title, EQ, "“Editor” wants to access your name and photo");
    assert_true ("to sign documents" in dialog.secondary_text);
    wait_for (() => dialog.image_filename != null);
    button_labelled (dialog, "Don't Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
    assert_null (state.result ("name"));

    state = portal ("Account", "GetUserInformation", parameters.printf (handle ()));
    dialog = (Account.Dialog) shown (typeof (Account.Dialog));
    wait_for (() => dialog.image_filename != null);
    button_labelled (dialog, "Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("name").get_string (), EQ, Environment.get_real_name ());
    assert_cmpstr (state.result ("id").get_string (), EQ, Environment.get_user_name ());
    assert_cmpstr (state.result ("image").get_string (), EQ, File.new_for_path (fakes.user.picture).get_uri ());
}

private void account_without_a_picture_shares_no_image () {
    var parameters = "(objectpath '%s', 'org.example.Editor', '', @a{sv} {})";
    // No picture set, or Allow before the account has been read
    foreach (unowned var picture in new string?[] { "", null }) {
        var state = portal ("Account", "GetUserInformation", parameters.printf (handle ()));
        var dialog = (Account.Dialog) shown (typeof (Account.Dialog));
        wait_for (() => dialog.image_filename != null);
        dialog.image_filename = picture;
        button_labelled (dialog, "Allow").clicked ();
        finish (state);
        assert_cmpuint (state.response (), EQ, 0);
        assert_cmpstr (state.result ("name").get_string (), EQ, Environment.get_real_name ());
        assert_null (state.result ("image"));
    }
}

private void app_chooser_returns_the_chosen_app () {
    var request = handle ();
    var state = portal ("AppChooser", "ChooseApplication", (
        "(objectpath '%s', 'org.example.Self', '', ['org.example.Editor', 'org.example.Self'], " +
        "{'content_type': <'text/plain'>, 'filename': <'notes.txt'>, 'modal': <true>})"
    ).printf (request));
    var dialog = (PortalDialog) shown (typeof (AppChooser.Dialog));
    assert_cmpstr (dialog.secondary_text, EQ, "Open “notes.txt” with…");
    var list = (Gtk.ListBox) all (dialog, typeof (Gtk.ListBox))[0];
    // The asking app is not offered to itself
    assert_nonnull (list.get_row_at_index (0));
    assert_null (list.get_row_at_index (1));

    finish (portal ("AppChooser", "UpdateChoices",
        "(objectpath '%s', ['org.example.Editor', 'org.example.Viewer'])".printf (request)));
    assert_nonnull (list.get_row_at_index (1));
    list.row_activated (list.get_row_at_index (1));
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("choice").get_string (), EQ, "org.example.Viewer");
}

private void app_chooser_can_be_cancelled () {
    var state = portal ("AppChooser", "ChooseApplication", (
        "(objectpath '%s', '', '', @as [], {'last_choice': <''>})"
    ).printf (handle ()));
    var dialog = (PortalDialog) shown (typeof (AppChooser.Dialog));
    // Nothing can open it, so there is nothing to agree to
    assert_false (button_labelled (dialog, "Open").sensitive);
    button_labelled (dialog, "Don't Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
}

private PortalDialog choose_between_two (string last_choice, out Call state) {
    state = portal ("AppChooser", "ChooseApplication", (
        "(objectpath '%s', '', '', ['org.example.Editor', 'org.example.Viewer'], {'last_choice': <'%s'>})"
    ).printf (handle (), last_choice));
    return (PortalDialog) shown (typeof (AppChooser.Dialog));
}

private void app_chooser_can_be_closed_without_a_choice () {
    Call state;
    choose_between_two ("", out state).close ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
}

private void app_chooser_with_nothing_to_offer_can_be_closed () {
    var state = portal ("AppChooser", "ChooseApplication",
        "(objectpath '%s', '', '', @as [], @a{sv} {})".printf (handle ()));
    ((Gtk.Window) shown (typeof (AppChooser.Dialog))).close ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
}

private void app_chooser_opens_only_a_selected_app () {
    Call state;
    var dialog = choose_between_two ("", out state);
    var list = (Gtk.ListBox) all (dialog, typeof (Gtk.ListBox))[0];
    var open = button_labelled (dialog, "Open");
    list.unselect_all ();
    assert_false (open.sensitive);

    list.select_row (list.get_row_at_index (1));
    assert_true (open.sensitive);
    open.clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("choice").get_string (), EQ, "org.example.Viewer");
}

private void app_chooser_preselects_the_last_choice () {
    Call state;
    var dialog = choose_between_two ("org.example.Viewer", out state);
    var open = button_labelled (dialog, "Open");
    assert_true (open.sensitive);
    open.clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("choice").get_string (), EQ, "org.example.Viewer");
}

private string autostart_entry (string name) {
    string contents = "";
    try {
        FileUtils.get_contents (
            Path.build_filename (Environment.get_user_config_dir (), "autostart", name), out contents
        );
    } catch (FileError e) {
        return "";
    }
    return contents;
}

private void background_autostart_entries () {
    var state = portal ("Background", "EnableAutostart",
        "('org.example.Editor', true, ['editor', '--title=My Notes'], uint32 1)");
    finish (state);
    assert_true (state.reply.get_child_value (0).get_boolean ());
    var entry = autostart_entry ("org.example.Editor.desktop");
    assert_true ("Name=Editor\n" in entry);
    assert_true ("Exec=editor '--title=My Notes'\n" in entry);
    assert_true ("X-Flatpak=org.example.Editor\n" in entry);

    finish (portal ("Background", "EnableAutostart", "('', true, ['mytool', '--quiet'], uint32 0)"));
    var custom = autostart_entry ("mytool-quiet.desktop");
    assert_true ("Comment=mytool --quiet\n" in custom);
    assert_true ("Name=Custom Command\n" in custom);

    finish (portal ("Background", "EnableAutostart", "('org.example.Editor', false, ['editor'], uint32 0)"));
    assert_cmpstr (autostart_entry ("org.example.Editor.desktop"), EQ, "");
}

private void background_autostart_uses_dbus_activation () {
    // xdg-desktop-portal sends 1 for a D-Bus activatable app
    finish (portal ("Background", "EnableAutostart", "('org.example.Editor', true, ['editor'], uint32 1)"));
    assert_true ("DBusActivatable=true\n" in autostart_entry ("org.example.Editor.desktop"));
    finish (portal ("Background", "EnableAutostart", "('org.example.Editor', true, ['editor'], uint32 0)"));
    assert_true ("DBusActivatable=false\n" in autostart_entry ("org.example.Editor.desktop"));
}

private void background_activity_is_asked_about () {
    string[] actions = { "background.allow", "background.forbid" };
    uint[] results = { 1, 0 };
    for (int i = 0; i < 2; i++) {
        var last = fakes.notifications.last;
        var state = portal ("Background", "NotifyBackground",
            "(objectpath '%s', 'org.example.Editor', 'Editor')".printf (handle ()));
        wait_for (() => fakes.notifications.last == last + 1);
        settle ();
        var action = actions[i];
        fakes.run (() => fakes.notifications.action_invoked (fakes.notifications.last, action));
        finish (state);
        assert_cmpuint (state.response (), EQ, 0);
        assert_cmpuint (state.result ("result").get_uint32 (), EQ, results[i]);
    }
    assert_true ("Editor" in fakes.notifications.body);

    // Dismissing the notification lets the app run this once
    var last = fakes.notifications.last;
    var state = portal ("Background", "NotifyBackground",
        "(objectpath '%s', 'org.example.Editor', 'Editor')".printf (handle ()));
    wait_for (() => fakes.notifications.last == last + 1);
    settle ();
    fakes.run (() => fakes.notifications.notification_closed (fakes.notifications.last, 2));
    finish (state);
    assert_cmpuint (state.result ("result").get_uint32 (), EQ, 2);

    var request = handle ();
    state = portal ("Background", "NotifyBackground",
        "(objectpath '%s', 'org.example.Editor', 'Editor')".printf (request));
    wait_for (() => fakes.notifications.last == last + 2);
    settle ();
    finish (call ("org.freedesktop.impl.portal.Request", "Close", "", request));
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
}

private void background_lists_running_apps () {
    new Background.PendingRequest ("org.example.Waiting");
    var state = portal ("Background", "GetAppState", "");
    finish (state);
    var apps = state.reply.get_child_value (0);
    assert_cmpuint (apps.lookup_value ("org.example.Editor", null).get_uint32 (), EQ, 1);
    assert_nonnull (apps.lookup_value ("org.example.Waiting", null));
}

private string bound (Call state) {
    return state.result ("shortcuts").print (false);
}

private void shortcuts_are_bound_once_allowed () {
    var session = "/org/freedesktop/portal/desktop/session/s1";
    finish (portal ("GlobalShortcuts", "CreateSession",
        "(objectpath '%s', objectpath '%s', 'org.example.Editor', @a{sv} {})".printf (handle (), session)));

    var shortcuts = "(objectpath '%s', objectpath '%s', [" +
        "('talk', {'description': <'Talk'>, 'preferred_trigger': <'CTRL+SHIFT+t'>}), " +
        "('quit', {'description': <'Quit'>, 'preferred_trigger': <'CTRL+q'>}), " +
        "('bad', {'description': <'Bad'>, 'preferred_trigger': <'HYPER+x'>})], '', @a{sv} {})";
    var state = portal ("GlobalShortcuts", "BindShortcuts", shortcuts.printf (handle (), session));
    var dialog = (PortalDialog) shown (typeof (PortalDialog));
    assert_true (has_text (dialog, "Talk: " + Gtk.accelerator_get_label (
        Gdk.Key.t, Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK)));
    assert_true (has_text (dialog, "Bad: no shortcut"));
    button_labelled (dialog, "Deny").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
    assert_cmpuint (fakes.shell.grabbed.length, EQ, 0);

    state = portal ("GlobalShortcuts", "BindShortcuts", shortcuts.printf (handle (), session));
    button_labelled (shown (typeof (PortalDialog)), "Allow").clicked ();
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpuint (fakes.shell.grabbed.length, EQ, 2);
    // The compositor refused Ctrl+Q, so it is reported as unbound
    assert_true ("'quit', {'description': <'Quit'>, 'trigger_description': <''>}" in bound (state));
    assert_false ("'talk', {'description': <'Talk'>, 'trigger_description': <''>}" in bound (state));

    string[] pressed = {};
    var id = bus.signal_subscribe (null, "org.freedesktop.impl.portal.GlobalShortcuts", null, PATH, null,
        DBusSignalFlags.NONE, (c, sender, path, iface, name, parameters) => {
            pressed += "%s %s".printf (name, parameters.get_child_value (1).get_string ());
        });
    settle ();
    var talk = fakes.shell.grabbed[0] == "<Control><Shift>t" ? 1 : 2;
    fakes.run (() => {
        var details = new HashTable<string, Variant> (str_hash, str_equal);
        details["timestamp"] = new Variant.uint32 (7);
        fakes.shell.accelerator_activated (talk, details);
        fakes.shell.accelerator_deactivated (talk, details);
    });
    wait_for (() => pressed.length == 2);
    assert_cmpstr (string.joinv (",", pressed), EQ, "Activated talk,Deactivated talk");
    bus.signal_unsubscribe (id);

    state = portal ("GlobalShortcuts", "ListShortcuts",
        "(objectpath '%s', objectpath '%s')".printf (handle (), session));
    finish (state);
    assert_true ("'talk'" in bound (state));

    finish (call ("org.freedesktop.impl.portal.Session", "Close", "", session));
    assert_cmpuint (fakes.shell.ungrabbed, EQ, 1);

    // A later session gets what was approved, without asking again
    session = "/org/freedesktop/portal/desktop/session/s2";
    finish (portal ("GlobalShortcuts", "CreateSession",
        "(objectpath '%s', objectpath '%s', 'org.example.Editor', @a{sv} {})".printf (handle (), session)));
    state = portal ("GlobalShortcuts", "ListShortcuts",
        "(objectpath '%s', objectpath '%s')".printf (handle (), session));
    finish (state);
    assert_true ("'talk'" in bound (state));
    state = portal ("GlobalShortcuts", "BindShortcuts", shortcuts.printf (handle (), session));
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
}

private void wallpaper_is_copied_into_the_library () {
    var picture = Path.build_filename (home, "sunset.png");
    try {
        FileUtils.set_contents (picture, "picture");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    var settings = new Settings ("org.gnome.desktop.background");
    var before = settings.get_string ("picture-uri");
    var uri = File.new_for_path (picture).get_uri ();
    var wanted = "(objectpath '%s', '', '', '%s', {'set-on': <'%s'>, 'show-preview': <false>})";

    var state = portal ("Wallpaper", "SetWallpaperURI", wanted.printf (handle (), uri, "lockscreen"));
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
    assert_cmpstr (settings.get_string ("picture-uri"), EQ, before);

    state = portal ("Wallpaper", "SetWallpaperURI", wanted.printf (handle (), uri, "both"));
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    var chosen = File.new_for_uri (settings.get_string ("picture-uri"));
    assert_true (chosen.get_path ().has_prefix (Path.build_filename (Environment.get_user_data_dir (), "backgrounds")));
    assert_true (chosen.get_basename ().has_suffix ("-sunset.png"));
    assert_true (chosen.query_exists ());
}

private Call shoot (string options) {
    return portal ("Screenshot", "Screenshot",
        "(objectpath '%s', 'org.example.Editor', '', %s)".printf (handle (), options));
}

private void screenshots_for_an_approved_app () {
    var state = shoot ("{'permission_store_checked': <true>}");
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("uri").get_string (), EQ, "file:///tmp/shot.png");

    fakes.screenshot.works = false;
    Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Couldn't call screenshot*");
    state = shoot ("{'permission_store_checked': <true>}");
    finish (state);
    Test.assert_expected_messages ();
    assert_cmpuint (state.response (), EQ, 1);
    fakes.screenshot.works = true;
}

private void interactive_screenshot () {
    var options = "{'interactive': <true>, 'permission_store_checked': <true>, 'modal': <false>}";
    var state = shoot (options);
    var dialog = (Screenshot.SetupDialog) shown (typeof (Screenshot.SetupDialog));
    dialog.response (Gtk.ResponseType.CLOSE);
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);

    state = shoot (options);
    dialog = (Screenshot.SetupDialog) shown (typeof (Screenshot.SetupDialog));
    dialog.response (Gtk.ResponseType.OK);
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("uri").get_string (), EQ, "file:///tmp/shot.png");
}

private void picking_a_color () {
    var parameters = "(objectpath '%s', '', '', @a{sv} {})";
    var state = portal ("Screenshot", "PickColor", parameters.printf (handle ()));
    finish (state);
    assert_cmpuint (state.response (), EQ, 0);
    assert_cmpstr (state.result ("color").print (false), EQ, "(1.0, 0.5, 0.0)");

    fakes.screenshot.color = "empty";
    state = portal ("Screenshot", "PickColor", parameters.printf (handle ()));
    finish (state);
    assert_cmpuint (state.response (), EQ, 2);
    fakes.screenshot.color = "none";
    Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Couldn't call pick_color*");
    state = portal ("Screenshot", "PickColor", parameters.printf (handle ()));
    finish (state);
    Test.assert_expected_messages ();
    assert_cmpuint (state.response (), EQ, 1);
    fakes.screenshot.color = "good";
}

private void printing_can_be_cancelled_or_withdrawn () {
    var parameters = "(objectpath '%s', 'org.example.Editor', '', 'Print', @a{sv} {}, @a{sv} {}, " +
        "{'supported_output_file_formats': <['pdf']>})";
    var state = portal ("Print", "PreparePrint", parameters.printf (handle ()));
    var dialog = (Gtk.PrintUnixDialog) shown (typeof (Gtk.PrintUnixDialog));
    assert_true (Gtk.PrintCapabilities.GENERATE_PDF in dialog.manual_capabilities);
    assert_false (Gtk.PrintCapabilities.GENERATE_PS in dialog.manual_capabilities);
    dialog.response (Gtk.ResponseType.CANCEL);
    finish (state);
    assert_cmpuint (state.response (), EQ, 1);
    assert_null (state.result ("token"));

    var request = handle ();
    state = portal ("Print", "PreparePrint", parameters.printf (request));
    shown (typeof (Gtk.PrintUnixDialog));
    finish (call ("org.freedesktop.impl.portal.Request", "Close", "", request));
    finish (state);
    assert_cmpuint (state.response (), EQ, 2);
}

private void remembered_screen_choices () {
    var grant = new Grant (3, { "DP-1", "HDMI-1" }, true, false);
    var read = Grant.parse (grant.serialize ());
    assert_cmpuint (read.devices, EQ, 3);
    assert_cmpstr (string.joinv (",", read.monitors), EQ, "DP-1,HDMI-1");
    assert_true (read.is_virtual && !read.clipboard);
    assert_null (Grant.parse (null));
    assert_null (Grant.parse (new Variant.string ("x")));
    assert_null (Grant.parse (new Variant ("(suv)", "Other", (uint32) 3, new Variant.string (""))));
    assert_null (Grant.parse (new Variant ("(suv)", "Pantheon", (uint32) 1, new Variant.string (""))));
    assert_null (Grant.parse (new Variant ("(suv)", "Pantheon", (uint32) 3, new Variant.string (""))));

    var done = false;
    grant.save.begin (Grant.SCREEN_CAST_TABLE, "org.example.Editor", () => done = true);
    wait_for (() => done);
    Grant? found = null;
    done = false;
    Grant.lookup.begin (Grant.SCREEN_CAST_TABLE, "org.example.Editor", (obj, res) => {
        found = Grant.lookup.end (res);
        done = true;
    });
    wait_for (() => done);
    assert_cmpuint (found.devices, EQ, 3);

    // Nothing is remembered for another app, or for an app that cannot be named
    foreach (unowned var id in new string[] { "org.example.Other", "" }) {
        done = false;
        Grant.lookup.begin (Grant.SCREEN_CAST_TABLE, id, (obj, res) => {
            found = Grant.lookup.end (res);
            done = true;
        });
        wait_for (() => done);
        assert_null (found);
    }
}

private void parent_window_handles () {
    try {
        ExternalWindow.from_handle ("mir:1");
        assert_not_reached ();
    } catch (IOError e) {
        assert_true ("Unhandled window type" in e.message);
    }
    try {
        ExternalWindow.from_handle ("x11:zz");
        assert_not_reached ();
    } catch (IOError e) {
        assert_true ("invalid XID" in e.message);
    }
}

private void install_app (string id, string name) {
    try {
        FileUtils.set_contents (
            Path.build_filename (home, "data", "applications", id + ".desktop"),
            "[Desktop Entry]\nType=Application\nName=%s\nIcon=text-editor\nComment=c\nExec=true\n".printf (name)
        );
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

// The portals as exported for the running case
private uint[] exported;

private void remove_tree (string path) {
    try {
        new Subprocess (SubprocessFlags.NONE, "rm", "-rf", path).wait_check ();
    } catch (Error e) {
        error ("%s", e.message);
    }
}

// Each case gets portals of its own, stand-ins that remember nothing and nothing left behind by another
private void set_up (void* fixture) {
    fakes.reset ();
    fakes.user.picture = Path.build_filename (home, "face.png");
    remove_tree (Path.build_filename (home, "config", "autostart"));
    remove_tree (Path.build_filename (home, "data", "backgrounds"));
    new Settings ("org.gnome.desktop.background").reset ("picture-uri");
    exported = {};
    try {
        exported += bus.register_object (PATH, new Access.Portal (bus));
        exported += bus.register_object (PATH, new Account.Portal (bus));
        exported += bus.register_object (PATH, new AppChooser.Portal (bus));
        exported += bus.register_object (PATH, new Background.Portal (bus));
        exported += bus.register_object (PATH, new Screenshot.Portal (bus));
        exported += bus.register_object (PATH, new Wallpaper.Portal (bus));
        exported += bus.register_object (PATH, new GlobalShortcuts.Portal (bus));
        exported += bus.register_object (PATH, new Print.Portal (bus));
    } catch (Error e) {
        error ("%s", e.message);
    }
    settle ();
}

private void tear_down (void* fixture) {
    var toplevels = Gtk.Window.list_toplevels ();
    foreach (unowned var toplevel in toplevels) {
        ((Gtk.Window) toplevel).destroy ();
    }
    foreach (var id in exported) {
        assert_true (bus.unregister_object (id));
    }
    settle ();
}

public static int main (string[] args) {
    try {
        home = DirUtils.make_tmp ("portals-test-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    Environment.set_variable ("HOME", home, true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (home, "config"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (home, "data"), true);
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (home, "cache"), true);
    DirUtils.create_with_parents (Path.build_filename (home, "config"), 0700);
    DirUtils.create_with_parents (Path.build_filename (home, "data", "applications"), 0700);
    install_app ("org.example.Editor", "Editor");
    install_app ("org.example.Viewer", "Viewer");
    install_app ("org.example.Self", "Self");

    if (!start_display_and_bus ()) {
        return 77;
    }
    // Nothing may reach the real system bus either
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    fakes = new Fakes (test_bus.get_bus_address ());
    fakes.user.picture = Path.build_filename (home, "face.png");
    var pixel = new Gdk.MemoryTexture (1, 1, Gdk.MemoryFormat.R8G8B8A8, new Bytes ({ 9, 9, 9, 255 }), 4);
    pixel.save_to_png (fakes.user.picture);
    try {
        bus = Bus.get_sync (BusType.SESSION);
    } catch (Error e) {
        error ("%s", e.message);
    }

    var access = new TestSuite ("access");
    access.add (new TestCase ("answer", set_up, (fixture) => access_returns_the_answer_and_choices (), tear_down));
    access.add (new TestCase ("refusal", set_up, (fixture) => access_refusal_and_withdrawal (), tear_down));
    access.add (new TestCase ("location", set_up, (fixture) => access_location_is_worded_for_the_app (), tear_down));
    TestSuite.get_root ().add_suite ((owned) access);
    var account = new TestSuite ("account");
    account.add (new TestCase ("details", set_up, (fixture) => account_details_are_shared_only_if_allowed (),
        tear_down));
    account.add (new TestCase ("no-picture", set_up, (fixture) => account_without_a_picture_shares_no_image (),
        tear_down));
    TestSuite.get_root ().add_suite ((owned) account);
    var chooser = new TestSuite ("app-chooser");
    chooser.add (new TestCase ("choose", set_up, (fixture) => app_chooser_returns_the_chosen_app (), tear_down));
    chooser.add (new TestCase ("cancel", set_up, (fixture) => app_chooser_can_be_cancelled (), tear_down));
    chooser.add (new TestCase ("close", set_up, (fixture) => app_chooser_can_be_closed_without_a_choice (),
        tear_down));
    chooser.add (new TestCase ("close-empty", set_up,
        (fixture) => app_chooser_with_nothing_to_offer_can_be_closed (), tear_down));
    chooser.add (new TestCase ("selection", set_up, (fixture) => app_chooser_opens_only_a_selected_app (),
        tear_down));
    chooser.add (new TestCase ("last-choice", set_up, (fixture) => app_chooser_preselects_the_last_choice (),
        tear_down));
    TestSuite.get_root ().add_suite ((owned) chooser);
    var background = new TestSuite ("background");
    background.add (new TestCase ("autostart", set_up, (fixture) => background_autostart_entries (), tear_down));
    background.add (new TestCase ("dbus-activation", set_up,
        (fixture) => background_autostart_uses_dbus_activation (), tear_down));
    background.add (new TestCase ("notify", set_up, (fixture) => background_activity_is_asked_about (), tear_down));
    background.add (new TestCase ("state", set_up, (fixture) => background_lists_running_apps (), tear_down));
    TestSuite.get_root ().add_suite ((owned) background);
    var shortcuts = new TestSuite ("shortcuts");
    shortcuts.add (new TestCase ("bind", set_up, (fixture) => shortcuts_are_bound_once_allowed (), tear_down));
    TestSuite.get_root ().add_suite ((owned) shortcuts);
    var wallpaper = new TestSuite ("wallpaper");
    wallpaper.add (new TestCase ("set", set_up, (fixture) => wallpaper_is_copied_into_the_library (), tear_down));
    TestSuite.get_root ().add_suite ((owned) wallpaper);
    var screenshot = new TestSuite ("screenshot");
    screenshot.add (new TestCase ("approved", set_up, (fixture) => screenshots_for_an_approved_app (), tear_down));
    screenshot.add (new TestCase ("interactive", set_up, (fixture) => interactive_screenshot (), tear_down));
    screenshot.add (new TestCase ("color", set_up, (fixture) => picking_a_color (), tear_down));
    TestSuite.get_root ().add_suite ((owned) screenshot);
    var printing = new TestSuite ("print");
    printing.add (new TestCase ("cancel", set_up, (fixture) => printing_can_be_cancelled_or_withdrawn (), tear_down));
    TestSuite.get_root ().add_suite ((owned) printing);
    var grant = new TestSuite ("grant");
    grant.add (new TestCase ("store", set_up, (fixture) => remembered_screen_choices (), tear_down));
    TestSuite.get_root ().add_suite ((owned) grant);
    // Nothing to set up
    Test.add_func ("/parent/handles", parent_window_handles);
    var result = Test.run ();
    bus.exit_on_close = false;
    test_bus.stop ();
    remove_tree (home);
    return result;
}
