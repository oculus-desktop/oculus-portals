/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.GlobalShortcuts backend. Downstream only.
 * Why: mutter has no portal-facing shortcut API, and Pantheon has no backend, so push-to-talk,
 * screen recorders and similar cannot bind shortcuts on Wayland. Gala already exposes
 * org.gnome.Shell.GrabAccelerators (used by the dock); this translates the portal onto it.
 * Removal condition: drop if elementary/portals ships a GlobalShortcuts backend.
 */

namespace GlobalShortcuts {
    public struct Accelerator {
        public string name;
        public uint mode_flags;
        public uint grab_flags;
    }

    public struct Shortcut {
        public string id;
        public HashTable<string, Variant> properties;
    }
}

[DBus (name = "org.gnome.Shell")]
private interface Gala.ShellAccelerators : Object {
    public abstract uint[] grab_accelerators (global::GlobalShortcuts.Accelerator[] accelerators) throws DBusError, IOError;
    public abstract bool ungrab_accelerators (uint[] actions) throws DBusError, IOError;

    public signal void accelerator_activated (uint action, HashTable<string, Variant> details);
    public signal void accelerator_deactivated (uint action, HashTable<string, Variant> details);
}

[DBus (name = "org.freedesktop.impl.portal.Session")]
public class GlobalShortcuts.Session : Object {
    public signal void closed (HashTable<string, Variant> details);

    public uint version { get; default = 1; }

    internal string app_id { get; set; default = ""; }
    // shortcut id -> compositor action (0 = no trigger or the compositor refused it)
    internal HashTable<string, uint> actions = new HashTable<string, uint> (str_hash, str_equal);
    internal HashTable<string, string> descriptions = new HashTable<string, string> (str_hash, str_equal);
    internal HashTable<string, string> triggers = new HashTable<string, string> (str_hash, str_equal);

    internal signal void release_grabs ();

    [DBus (name = "Close")]
    public void close () throws DBusError, IOError {
        release_grabs ();
        closed (new HashTable<string, Variant> (str_hash, str_equal));
    }
}

[DBus (name = "org.freedesktop.impl.portal.GlobalShortcuts")]
public class GlobalShortcuts.Portal : Object {
    private const uint RESPONSE_OK = 0;
    private const uint RESPONSE_CANCELLED = 1;
    // Meta.KeyBindingFlags.TRIGGER_RELEASE: also report the key release (Deactivated)
    private const uint META_KEY_BINDING_TRIGGER_RELEASE = 1 << 7;

    [DBus (name = "version")]
    public uint version { get; default = 1; }

    public signal void activated (ObjectPath session_handle, string shortcut_id, uint64 timestamp, HashTable<string, Variant> options);
    public signal void deactivated (ObjectPath session_handle, string shortcut_id, uint64 timestamp, HashTable<string, Variant> options);

    private DBusConnection connection;
    private HashTable<string, Session> sessions = new HashTable<string, Session> (str_hash, str_equal);
    private Gala.ShellAccelerators? shell = null;
    private KeyFile store = new KeyFile ();
    private string store_path;

    public Portal (DBusConnection connection) {
        this.connection = connection;
        store_path = Path.build_filename (Environment.get_user_config_dir (), "com.oculusdesktop.portals", "global-shortcuts.ini");
        try {
            store.load_from_file (store_path, KeyFileFlags.NONE);
        } catch (Error e) {
            // first run
        }
    }

    private bool ensure_shell () {
        if (shell != null) {
            return true;
        }

        try {
            shell = Bus.get_proxy_sync<Gala.ShellAccelerators> (SESSION, "org.gnome.Shell", "/org/gnome/Shell");
            shell.accelerator_activated.connect ((action, parameters) => dispatch (action, parameters, true));
            shell.accelerator_deactivated.connect ((action, parameters) => dispatch (action, parameters, false));
            return true;
        } catch (Error e) {
            warning ("Compositor accelerator service unavailable: %s", e.message);
            shell = null;
            return false;
        }
    }

    private void dispatch (uint action, HashTable<string, Variant> parameters, bool pressed) {
        uint64 timestamp = 0;
        if ("timestamp" in parameters) {
            timestamp = (uint64) (uint32) parameters["timestamp"];
        }

        sessions.foreach ((handle, session) => {
            session.actions.foreach ((id, session_action) => {
                if (session_action != action) {
                    return;
                }

                var options = new HashTable<string, Variant> (str_hash, str_equal);
                if (pressed) {
                    activated (new ObjectPath (handle), id, timestamp, options);
                } else {
                    deactivated (new ObjectPath (handle), id, timestamp, options);
                }
            });
        });
    }

    private static HashTable<string, Variant> empty_results () {
        return new HashTable<string, Variant> (str_hash, str_equal);
    }

    /**
     * Portal triggers look like "CTRL+ALT+a" or "LOGO+Shift+F5"; the compositor wants GTK accelerators
     * ("<Control><Alt>a"). Returns "" when there is no usable trigger.
     */
    internal static string to_accelerator (string trigger) {
        var parts = trigger.split ("+");
        if (parts.length == 0 || parts[parts.length - 1].strip () == "") {
            return "";
        }

        var builder = new StringBuilder ();
        for (int i = 0; i < parts.length - 1; i++) {
            switch (parts[i].strip ().up ()) {
                case "CTRL":
                case "CONTROL":
                    builder.append ("<Control>");
                    break;
                case "ALT":
                    builder.append ("<Alt>");
                    break;
                case "SHIFT":
                    builder.append ("<Shift>");
                    break;
                case "LOGO":
                case "SUPER":
                    builder.append ("<Super>");
                    break;
                case "NUM":
                    break;
                default:
                    return "";
            }
        }
        builder.append (parts[parts.length - 1].strip ());

        uint key;
        Gdk.ModifierType mods;
        if (!Gtk.accelerator_parse (builder.str, out key, out mods) || key == 0) {
            return "";
        }

        return builder.str;
    }

    private static string describe_trigger (string accelerator) {
        uint key = 0;
        Gdk.ModifierType mods = 0;
        if (accelerator == "" || !Gtk.accelerator_parse (accelerator, out key, out mods)) {
            return "";
        }
        return Gtk.accelerator_get_label (key, mods);
    }

    private string store_group (string app_id) {
        return app_id != "" ? app_id : "(host)";
    }

    private bool stored_trigger (string group, string id, out string accelerator) {
        accelerator = "";
        try {
            if (store.has_key (group, id)) {
                accelerator = store.get_string (group, id);
                return true;
            }
        } catch (Error e) {
            debug ("Unreadable stored shortcut %s/%s: %s", group, id, e.message);
        }
        return false;
    }

    private void save_store () {
        try {
            DirUtils.create_with_parents (Path.get_dirname (store_path), 0700);
            store.save_to_file (store_path);
        } catch (Error e) {
            warning ("Could not save shortcuts: %s", e.message);
        }
    }

    public async void create_session (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        if (!ensure_shell ()) {
            throw new IOError.FAILED ("Compositor shortcut service is not available");
        }

        var session = new Session () { app_id = app_id };
        try {
            var register_id = connection.register_object (session_handle, session);
            sessions[session_handle] = session;
            session.release_grabs.connect (() => release (session));
            session.closed.connect (() => {
                connection.unregister_object (register_id);
                sessions.remove (session_handle);
            });
        } catch (Error e) {
            throw new DBusError.OBJECT_PATH_IN_USE (e.message);
        }

        response = RESPONSE_OK;
        results = empty_results ();
    }

    private void release (Session session) {
        uint[] actions = {};
        session.actions.foreach ((id, action) => {
            if (action != 0) {
                actions += action;
            }
        });
        session.actions.remove_all ();

        if (actions.length > 0 && shell != null) {
            try {
                shell.ungrab_accelerators (actions);
            } catch (Error e) {
                debug ("Could not ungrab accelerators: %s", e.message);
            }
        }
    }

    private Variant shortcuts_variant (Session session) {
        var builder = new VariantBuilder (new VariantType ("a(sa{sv})"));
        session.descriptions.foreach ((id, description) => {
            var props = new VariantBuilder (new VariantType ("a{sv}"));
            props.add ("{sv}", "description", new Variant.string (description));
            props.add ("{sv}", "trigger_description", new Variant.string (describe_trigger (session.triggers[id] ?? "")));
            builder.add ("(sa{sv})", id, props);
        });
        return builder.end ();
    }

    public async void bind_shortcuts (
        ObjectPath handle,
        ObjectPath session_handle,
        Shortcut[] shortcuts,
        string parent_window,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var session = sessions[session_handle];
        if (session == null) {
            throw new DBusError.FAILED ("Unknown session");
        }

        var group = store_group (session.app_id);
        var wanted = new HashTable<string, string> (str_hash, str_equal);       // id -> accelerator
        var wanted_desc = new HashTable<string, string> (str_hash, str_equal);  // id -> description
        bool needs_consent = false;

        foreach (var shortcut in shortcuts) {
            string description = "";
            if ("description" in shortcut.properties) {
                description = (string) shortcut.properties["description"];
            }

            string accelerator;
            if (stored_trigger (group, shortcut.id, out accelerator)) {
                // previously approved; may be "" for no trigger
            } else {
                accelerator = "";
                if ("preferred_trigger" in shortcut.properties) {
                    accelerator = to_accelerator ((string) shortcut.properties["preferred_trigger"]);
                }
                needs_consent = true;
            }

            wanted[shortcut.id] = accelerator;
            wanted_desc[shortcut.id] = description;
        }

        if (needs_consent && !(yield ask_permission (session.app_id, parent_window, wanted, wanted_desc))) {
            response = RESPONSE_CANCELLED;
            results = empty_results ();
            return;
        }

        release (session);
        session.descriptions.remove_all ();
        session.triggers.remove_all ();

        wanted.foreach ((id, accelerator) => {
            uint action = 0;
            if (accelerator != "" && ensure_shell ()) {
                try {
                    var grabbed = shell.grab_accelerators ({ Accelerator () { name = accelerator, mode_flags = 0, grab_flags = META_KEY_BINDING_TRIGGER_RELEASE } });
                    action = grabbed.length > 0 ? grabbed[0] : 0;
                } catch (Error e) {
                    warning ("Could not grab %s: %s", accelerator, e.message);
                }
            }

            session.actions[id] = action;
            session.descriptions[id] = wanted_desc[id];
            // a trigger the compositor refused (already in use) is reported as unbound
            session.triggers[id] = action != 0 ? accelerator : "";
            store.set_string (group, id, action != 0 ? accelerator : "");
        });
        save_store ();

        response = RESPONSE_OK;
        results = empty_results ();
        results["shortcuts"] = shortcuts_variant (session);
    }

    private async bool ask_permission (
        string app_id,
        string parent_window,
        HashTable<string, string> accelerators,
        HashTable<string, string> descriptions
    ) {
        var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) {
            margin_start = 12,
            margin_end = 12
        };
        accelerators.foreach ((id, accelerator) => {
            var trigger = describe_trigger (accelerator);
            var label = new Gtk.Label ("%s: %s".printf (
                descriptions[id] != "" ? descriptions[id] : id,
                trigger != "" ? trigger : _("no shortcut")
            )) {
                halign = Gtk.Align.START,
                wrap = true
            };
            list.append (label);
        });

        var dialog = new PortalDialog () {
            title = _("An application wants to set shortcuts"),
            secondary_icon = new ThemedIcon ("preferences-desktop-keyboard"),
            secondary_text = _("These shortcuts will work even when the application is not in focus:"),
            content = list,
            parent_handle = parent_window,
            allow_label = _("Allow"),
            cancel_label = _("Deny")
        };

        if (app_id != "") {
            var app_info = new DesktopAppInfo (app_id + ".desktop");
            if (app_info != null) {
                dialog.primary_icon = app_info.get_icon ();
                dialog.title = _("“%s” wants to set shortcuts").printf (app_info.get_display_name ());
            }
        }

        bool allowed = false;
        dialog.response.connect ((r) => {
            allowed = r == PortalDialog.ResponseType.ALLOW;
            dialog.destroy ();
            ask_permission.callback ();
        });
        dialog.present ();
        yield;
        return allowed;
    }

    public async void list_shortcuts (
        ObjectPath handle,
        ObjectPath session_handle,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var session = sessions[session_handle];
        if (session == null) {
            throw new DBusError.FAILED ("Unknown session");
        }

        results = empty_results ();
        if (session.descriptions.size () == 0) {
            // not bound yet in this session: report what an earlier session bound
            var builder = new VariantBuilder (new VariantType ("a(sa{sv})"));
            var group = store_group (session.app_id);
            if (store.has_group (group)) {
                try {
                    foreach (var id in store.get_keys (group)) {
                        var props = new VariantBuilder (new VariantType ("a{sv}"));
                        props.add ("{sv}", "description", new Variant.string (id));
                        props.add ("{sv}", "trigger_description", new Variant.string (describe_trigger (store.get_string (group, id))));
                        builder.add ("(sa{sv})", id, props);
                    }
                } catch (Error e) {
                    warning ("Could not read stored shortcuts: %s", e.message);
                }
            }
            results["shortcuts"] = builder.end ();
        } else {
            results["shortcuts"] = shortcuts_variant (session);
        }
        response = RESPONSE_OK;
    }
}
