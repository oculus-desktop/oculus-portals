/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: "Always allow" for screen sharing and remote control. Downstream only.
 * Why: xdg-desktop-portal remembers a choice only for apps that ask it to, so the backend keeps
 * its own grant, one per app and portal. System Settings lists and removes them.
 * Removal condition: drop if the frontend or elementary/portals gains an equivalent.
 */

public class Grant : Object {
    public const string SCREEN_CAST_TABLE = "oculus-screencast-always";
    public const string REMOTE_DESKTOP_TABLE = "oculus-remote-desktop-always";

    private const string VENDOR = "Pantheon";
    // 1 and 2 were restore data only, written by RemoteDesktop before there were grants
    private const uint FORMAT = 3;

    public uint32 devices;
    public string[] monitors;
    public bool is_virtual;
    public bool clipboard;

    public Grant (uint32 devices, string[] monitors, bool is_virtual, bool clipboard) {
        this.devices = devices;
        this.monitors = monitors;
        this.is_virtual = is_virtual;
        this.clipboard = clipboard;
    }

    // The same (suv) is the portal's restore_data and the data of the stored grant
    public Variant serialize () {
        return new Variant (
            "(suv)", VENDOR, FORMAT,
            new Variant ("(u^asbb)", devices, monitors, is_virtual, clipboard)
        );
    }

    public static Grant? parse (Variant? data) {
        if (data == null || !data.is_of_type (new VariantType ("(suv)"))
            || data.get_child_value (0).get_string () != VENDOR
            || data.get_child_value (1).get_uint32 () != FORMAT) {
            return null;
        }

        var stored = data.get_child_value (2).get_variant ();
        if (!stored.is_of_type (new VariantType ("(uasbb)"))) {
            return null;
        }

        return new Grant (
            stored.get_child_value (0).get_uint32 (),
            stored.get_child_value (1).dup_strv (),
            stored.get_child_value (2).get_boolean (),
            stored.get_child_value (3).get_boolean ()
        );
    }

    // True if the remembered screens answer this request and all of them are still there
    public bool fits (ScreenCast.Session screen) {
        if ((monitors.length == 0 && !is_virtual)
            || (monitors.length > 0 && !(ScreenCast.SourceType.MONITOR in screen.selected_types))
            || (is_virtual && !(ScreenCast.SourceType.VIRTUAL in screen.selected_types))
            || (!screen.multiple_allowed && monitors.length + (is_virtual ? 1 : 0) > 1)) {
            return false;
        }

        var tracker = new ScreenCast.MonitorTracker ();
        foreach (unowned var connector in monitors) {
            var found = false;
            foreach (var monitor in tracker.monitors) {
                found = found || monitor.connector == connector;
            }
            if (!found) {
                return false;
            }
        }

        return true;
    }

    // Null if the app has no grant. An app without an ID never has one.
    public static async Grant? lookup (string table, string app_id) {
        if (app_id == "") {
            return null;
        }

        try {
            PermissionStore store = yield Bus.get_proxy (
                BusType.SESSION,
                "org.freedesktop.impl.portal.PermissionStore",
                "/org/freedesktop/impl/portal/PermissionStore"
            );

            Variant permissions, data;
            yield store.lookup (table, app_id, out permissions, out data);
            return parse (data);
        } catch (Error e) {
            // Nothing is stored for this app, or the table does not exist yet
            debug ("No grant for %s: %s", app_id, e.message);
            return null;
        }
    }

    public async void save (string table, string app_id) {
        if (app_id == "") {
            return;
        }

        var permissions = new VariantBuilder (new VariantType ("a{sas}"));
        permissions.add ("{s^as}", app_id, new string[] { "yes" });

        try {
            PermissionStore store = yield Bus.get_proxy (
                BusType.SESSION,
                "org.freedesktop.impl.portal.PermissionStore",
                "/org/freedesktop/impl/portal/PermissionStore"
            );
            yield store.set (table, true, app_id, permissions.end (), serialize ());
        } catch (Error e) {
            warning ("Could not remember the choice for %s: %s", app_id, e.message);
        }
    }
}

[DBus (name = "org.freedesktop.impl.portal.PermissionStore")]
private interface PermissionStore : Object {
    public abstract async void lookup (
        string table, string id,
        [DBus (signature = "a{sas}")] out Variant permissions,
        out Variant data
    ) throws DBusError, IOError;
    public abstract async void set (
        string table, bool create, string id,
        [DBus (signature = "a{sas}")] Variant app_permissions,
        Variant data
    ) throws DBusError, IOError;
}
