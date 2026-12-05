/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.InputCapture backend. Downstream only.
 * Why: Input Leap, Deskflow and similar need the InputCapture portal; Pantheon has no backend,
 * so the frontend falls through to nothing. Mutter already implements org.gnome.Mutter.InputCapture
 * (barriers, libei hand-off), so this is a thin translation layer plus a consent dialog.
 * Removal condition: drop if elementary/portals ships its own InputCapture backend.
 */

namespace InputCapture {
    public struct Zone {
        public uint width;
        public uint height;
        public int x;
        public int y;
    }

    public struct Position {
        public int x1;
        public int y1;
        public int x2;
        public int y2;
    }

    public struct Cursor {
        public double x;
        public double y;
    }
}

[DBus (name = "org.gnome.Mutter.InputCapture")]
private interface Mutter.InputCapture : Object {
    public abstract async ObjectPath create_session (uint capabilities) throws DBusError, IOError;
    public abstract uint supported_capabilities { get; }
}

[DBus (name = "org.gnome.Mutter.InputCapture.Session")]
private interface Mutter.InputCaptureSession : Object {
    public abstract async void get_zones (out uint serial, out global::InputCapture.Zone[] zones) throws DBusError, IOError;
    public abstract async uint add_barrier (uint serial, global::InputCapture.Position position) throws DBusError, IOError;
    public abstract async void clear_barriers () throws DBusError, IOError;
    public abstract async void enable () throws DBusError, IOError;
    public abstract async void disable () throws DBusError, IOError;
    [DBus (name = "ConnectToEIS")]
    public abstract async UnixInputStream connect_to_eis () throws DBusError, IOError;
    public abstract async void release (HashTable<string, Variant> options) throws DBusError, IOError;
    public abstract async void close () throws DBusError, IOError;

    public signal void activated (uint barrier_id, uint activation_id, global::InputCapture.Cursor cursor_position);
    public signal void deactivated (uint activation_id);
    public signal void zones_changed ();
    public signal void disabled ();
    public signal void closed ();
}

[DBus (name = "org.freedesktop.impl.portal.Session")]
public class InputCapture.Session : Object {
    public signal void closed (HashTable<string, Variant> details);

    public uint version { get; default = 1; }

    internal Mutter.InputCaptureSession? mutter_session = null;
    // mutter assigns its own barrier ids; the application's ids are what Activated must report
    internal HashTable<uint, uint> barrier_ids = new HashTable<uint, uint> (null, null);

    [DBus (name = "Close")]
    public async void close () throws DBusError, IOError {
        if (mutter_session != null) {
            try {
                yield mutter_session.close ();
            } catch (Error e) {
                debug ("Mutter session already gone: %s", e.message);
            }
            mutter_session = null;
        }
        closed (new HashTable<string, Variant> (str_hash, str_equal));
    }
}

[DBus (name = "org.freedesktop.impl.portal.InputCapture")]
public class InputCapture.Portal : Object {
    private const uint RESPONSE_OK = 0;
    private const uint RESPONSE_CANCELLED = 1;
    private const uint RESPONSE_FAILED = 2;

    [DBus (name = "version")]
    public uint version { get; default = 2; }

    public uint supported_capabilities { get; private set; default = 0; }

    public signal void activated (ObjectPath session_handle, HashTable<string, Variant> options);
    public signal void deactivated (ObjectPath session_handle, HashTable<string, Variant> options);
    public signal void zones_changed (ObjectPath session_handle, HashTable<string, Variant> options);
    public signal void disabled (ObjectPath session_handle, HashTable<string, Variant> options);

    private DBusConnection connection;
    private HashTable<string, Session> sessions = new HashTable<string, Session> (str_hash, str_equal);
    private Mutter.InputCapture? mutter = null;

    public Portal (DBusConnection connection) {
        this.connection = connection;
        init.begin ();
    }

    private async bool init () {
        if (mutter != null) {
            return true;
        }

        try {
            mutter = yield Bus.get_proxy (SESSION, "org.gnome.Mutter.InputCapture", "/org/gnome/Mutter/InputCapture");
            supported_capabilities = mutter.supported_capabilities;
            notify_property ("supported-capabilities");
            return true;
        } catch (Error e) {
            warning ("Mutter InputCapture is not available: %s", e.message);
            mutter = null;
            return false;
        }
    }

    private static HashTable<string, Variant> empty_results () {
        return new HashTable<string, Variant> (str_hash, str_equal);
    }

    // The application must have created the session through CreateSession2 and been allowed by Start.
    private Session require_started (ObjectPath session_handle) throws DBusError {
        var session = sessions[session_handle];
        if (session == null || session.mutter_session == null) {
            throw new DBusError.ACCESS_DENIED ("Input capture session is not started");
        }
        return session;
    }

    public async void create_session2 (
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        if (!(yield init ())) {
            throw new IOError.FAILED ("Mutter InputCapture is not available");
        }

        var session = new Session ();
        try {
            var register_id = connection.register_object (session_handle, session);
            sessions[session_handle] = session;
            session.closed.connect (() => {
                connection.unregister_object (register_id);
                sessions.remove (session_handle);
            });
        } catch (Error e) {
            throw new DBusError.OBJECT_PATH_IN_USE (e.message);
        }

        results = empty_results ();
        results["session_id"] = Uuid.string_random ();
    }

    public async void start (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        string parent_window,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        results = empty_results ();

        var session = sessions[session_handle];
        if (session == null || session.mutter_session != null) {
            throw new DBusError.FAILED ("Invalid session state");
        }

        uint capabilities = 0;
        if ("capabilities" in options) {
            capabilities = (uint) options["capabilities"] & supported_capabilities;
        }
        if (capabilities == 0) {
            response = RESPONSE_FAILED;
            return;
        }

        if (!(yield ask_permission (app_id, parent_window, capabilities))) {
            response = RESPONSE_CANCELLED;
            return;
        }

        try {
            var path = yield mutter.create_session (capabilities);
            var mutter_session = yield Bus.get_proxy<Mutter.InputCaptureSession> (
                SESSION, "org.gnome.Mutter.InputCapture", path
            );
            wire_signals (session_handle, session, mutter_session);
            session.mutter_session = mutter_session;
        } catch (Error e) {
            warning ("Failed to create mutter input capture session: %s", e.message);
            response = RESPONSE_FAILED;
            return;
        }

        response = RESPONSE_OK;
        results["capabilities"] = capabilities;
        results["clipboard_enabled"] = false;
    }

    private async bool ask_permission (string app_id, string parent_window, uint capabilities) {
        var dialog = new PortalDialog () {
            title = _("An application wants to capture input"),
            secondary_icon = new ThemedIcon ("input-keyboard"),
            secondary_text = _("It will be able to receive keyboard and pointer input when the pointer reaches a screen edge, for sharing this device's input with another computer."),
            parent_handle = parent_window,
            allow_label = _("Allow"),
            cancel_label = _("Deny")
        };

        if (app_id != "") {
            var app_info = new DesktopAppInfo (app_id + ".desktop");
            if (app_info != null) {
                dialog.primary_icon = app_info.get_icon ();
                dialog.title = _("“%s” wants to capture input").printf (app_info.get_display_name ());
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

    private void wire_signals (ObjectPath session_handle, Session session, Mutter.InputCaptureSession mutter_session) {
        mutter_session.activated.connect ((barrier_id, activation_id, cursor) => {
            var options = empty_results ();
            options["activation_id"] = activation_id;
            options["cursor_position"] = new Variant ("(dd)", cursor.x, cursor.y);
            if (barrier_id in session.barrier_ids) {
                options["barrier_id"] = session.barrier_ids[barrier_id];
            }
            activated (session_handle, options);
        });
        mutter_session.deactivated.connect ((activation_id) => {
            var options = empty_results ();
            options["activation_id"] = activation_id;
            deactivated (session_handle, options);
        });
        mutter_session.zones_changed.connect (() => zones_changed (session_handle, empty_results ()));
        mutter_session.disabled.connect (() => disabled (session_handle, empty_results ()));
        mutter_session.closed.connect (() => {
            session.mutter_session = null;
            session.close.begin ();
        });
    }

    public async void get_zones (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var session = require_started (session_handle);
        uint serial;
        Zone[] zones;
        yield session.mutter_session.get_zones (out serial, out zones);

        results = empty_results ();
        var builder = new VariantBuilder (new VariantType ("a(uuii)"));
        foreach (var zone in zones) {
            builder.add ("(uuii)", zone.width, zone.height, zone.x, zone.y);
        }
        results["zones"] = builder.end ();
        results["zone_set"] = serial;
        response = RESPONSE_OK;
    }

    public async void set_pointer_barriers (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        HashTable<string, Variant>[] barriers,
        uint zone_set,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var session = require_started (session_handle);

        // SetPointerBarriers replaces the whole set
        yield session.mutter_session.clear_barriers ();
        session.barrier_ids.remove_all ();

        uint[] failed = {};
        foreach (var barrier in barriers) {
            if (!("barrier_id" in barrier) || !("position" in barrier)) {
                continue;
            }
            uint portal_id = (uint) barrier["barrier_id"];
            int x1, y1, x2, y2;
            barrier["position"].get ("(iiii)", out x1, out y1, out x2, out y2);

            try {
                var mutter_id = yield session.mutter_session.add_barrier (
                    zone_set, Position () { x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
                );
                session.barrier_ids[mutter_id] = portal_id;
            } catch (Error e) {
                debug ("Barrier %u rejected: %s", portal_id, e.message);
                failed += portal_id;
            }
        }

        results = empty_results ();
        results["failed_barriers"] = failed;
        response = RESPONSE_OK;
    }

    public async void enable (
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        yield require_started (session_handle).mutter_session.enable ();
        results = empty_results ();
        response = RESPONSE_OK;
    }

    public async void disable (
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        yield require_started (session_handle).mutter_session.disable ();
        results = empty_results ();
        response = RESPONSE_OK;
    }

    public async void release (
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        yield require_started (session_handle).mutter_session.release (options);
        results = empty_results ();
        response = RESPONSE_OK;
    }

    [DBus (name = "ConnectToEIS")]
    public async UnixInputStream connect_to_eis (
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options
    ) throws DBusError, IOError {
        return yield require_started (session_handle).mutter_session.connect_to_eis ();
    }
}
