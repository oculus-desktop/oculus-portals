/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.RemoteDesktop backend. Downstream only.
 * Why: remote support, automation and input-sharing apps need the RemoteDesktop portal; Pantheon
 * has no backend. Mutter already implements org.gnome.Mutter.RemoteDesktop, so this is a
 * translation layer, a consent dialog and the pairing with a screen cast.
 * Removal condition: drop if elementary/portals ships its own RemoteDesktop backend.
 */

[DBus (name = "org.freedesktop.impl.portal.RemoteDesktop")]
public class RemoteDesktop.Portal : Object {
    private const uint RESPONSE_OK = 0;
    private const uint RESPONSE_CANCELLED = 1;
    private const uint RESPONSE_FAILED = 2;

    private const uint STREAM_TIMEOUT_SECONDS = 5;

    [DBus (name = "version")]
    public uint version { get; default = 2; }

    public uint available_device_types { get; private set; default = 7; }

    private DBusConnection connection;
    private HashTable<string, Session> sessions = new HashTable<string, Session> (str_hash, str_equal);
    private Mutter.RemoteDesktop? mutter = null;

    internal Clipboard clipboard;

    private const string ENABLED_KEY = "remote-desktop-enabled";
    private Settings settings = new Settings ("com.oculusdesktop.portals.remote-desktop");

    public Portal (DBusConnection connection) {
        this.connection = connection;
        clipboard = new Clipboard (this);
        init.begin ();
        LockMonitor.get_default ().locked.connect (close_all);
        settings.changed[ENABLED_KEY].connect (() => {
            if (!settings.get_boolean (ENABLED_KEY)) {
                close_all ();
            }
        });
        // GSettings only reports changes to keys that were read after connecting
        settings.get_boolean (ENABLED_KEY);
    }

    private void close_all () {
        Session[] open_sessions = {};
        sessions.foreach ((path, session) => open_sessions += session);
        foreach (var session in open_sessions) {
            session.close.begin ();
        }
    }

    private async bool init () {
        if (mutter != null) {
            return true;
        }

        try {
            mutter = yield Bus.get_proxy (SESSION, "org.gnome.Mutter.RemoteDesktop", "/org/gnome/Mutter/RemoteDesktop");
            available_device_types = mutter.supported_device_types;
            return true;
        } catch (Error e) {
            warning ("Mutter RemoteDesktop is not available: %s", e.message);
            mutter = null;
            return false;
        }
    }

    private static HashTable<string, Variant> empty_results () {
        return new HashTable<string, Variant> (str_hash, str_equal);
    }

    internal Session require_session (ObjectPath session_handle) throws DBusError {
        var session = sessions[session_handle];
        if (session == null) {
            throw new DBusError.FAILED ("No such session");
        }
        return session;
    }

    // No input goes to Mutter unless the user allowed that kind of device for this session
    private Session require_device (ObjectPath session_handle, DeviceType device) throws DBusError {
        var session = require_session (session_handle);
        if (!session.started || session.mutter_session == null || !(device in session.granted_devices)) {
            throw new DBusError.ACCESS_DENIED ("The session was not allowed to use this device");
        }
        return session;
    }

    private string require_stream (Session session, uint stream) throws DBusError {
        unowned var path = session.screen.get_stream_path (stream);
        if (path == null) {
            throw new DBusError.FAILED ("Unknown stream");
        }
        return path;
    }

    public async void create_session (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        if (!(yield init ())) {
            throw new IOError.FAILED ("Mutter RemoteDesktop is not available");
        }

        if (!settings.get_boolean (ENABLED_KEY) || (yield LockMonitor.get_default ().is_locked ())) {
            response = RESPONSE_FAILED;
            results = empty_results ();
            return;
        }

        var session = new Session ();
        try {
            var register_id = connection.register_object (session_handle, session);
            sessions[session_handle] = session;
            ScreenCast.Portal.remote_desktop_sessions[session_handle] = session.screen;
            string path = session_handle;
            session.closed.connect (() => {
                connection.unregister_object (register_id);
                ScreenCast.Portal.remote_desktop_sessions.remove (path);
                sessions.remove (path);
            });
        } catch (Error e) {
            throw new DBusError.OBJECT_PATH_IN_USE (e.message);
        }

        response = RESPONSE_OK;
        results = empty_results ();
        results["session_id"] = Uuid.string_random ();
    }

    public async void select_devices (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var session = require_session (session_handle);
        if (session.starting || session.started) {
            throw new DBusError.FAILED ("The session has already started");
        }

        if ("types" in options) {
            session.requested_devices = (DeviceType) (uint32) options["types"];
        }
        session.requested_devices &= (DeviceType) available_device_types;

        if ("persist_mode" in options) {
            session.persist_mode = (uint32) options["persist_mode"];
        }

        if ("restore_data" in options) {
            session.restore_data = options["restore_data"];
        }

        response = RESPONSE_OK;
        results = empty_results ();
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

        var session = require_session (session_handle);
        if (session.starting || session.started || session.requested_devices == 0) {
            throw new DBusError.FAILED ("Invalid session state");
        }
        session.starting = true;

        // A remembered choice must not start a session behind the lock screen
        if (!settings.get_boolean (ENABLED_KEY) || (yield LockMonitor.get_default ().is_locked ())) {
            session.starting = false;
            response = RESPONSE_CANCELLED;
            return;
        }

        var screen = session.screen.sources_selected ? session.screen : null;

        DeviceType devices = 0;
        uint64[] windows = {};
        string[] monitors = {};
        bool is_virtual = false;
        bool remember = false;
        bool use_clipboard = false;

        if (restore (session, screen, out devices, out monitors, out is_virtual)) {
            use_clipboard = session.clipboard_requested;
            remember = true;
        } else {
            var dialog = create_dialog (session, screen, app_id, parent_window);
            var allowed = false;
            dialog.response.connect ((r) => {
                allowed = r == PortalDialog.ResponseType.ALLOW;
                if (allowed) {
                    devices = dialog.get_devices ();
                    windows = dialog.get_selected_windows ();
                    monitors = dialog.get_selected_monitors ();
                    is_virtual = dialog.get_virtual ();
                    remember = dialog.get_remember ();
                    use_clipboard = dialog.get_use_clipboard ();
                }
                session.dialog = null;
                dialog.destroy ();
                start.callback ();
            });
            session.dialog = dialog;
            dialog.present ();
            yield;

            if (!allowed || session.is_closed) {
                session.starting = false;
                response = RESPONSE_CANCELLED;
                return;
            }
        }

        if (!(yield start_mutter (session, screen, windows, monitors, is_virtual)) || session.is_closed) {
            // Closed while starting: close () ran before the Mutter session existed
            yield session.stop_mutter ();
            yield session.close ();
            response = RESPONSE_FAILED;
            return;
        }

        session.granted_devices = devices;
        session.starting = false;
        session.started = true;
        session.clipboard_enabled = use_clipboard;

        response = RESPONSE_OK;
        results["devices"] = (uint32) devices;
        results["clipboard_enabled"] = use_clipboard;
        if (screen != null) {
            results["streams"] = screen.get_streams ();
        }

        // Windows cannot be matched again later, so a choice that includes one is never remembered
        if (remember && session.persist_mode != 0 && windows.length == 0) {
            results["persist_mode"] = (uint32) session.persist_mode;
            results["restore_data"] = new Variant (
                "(suv)", "Pantheon", 2,
                new Variant ("(u^asbb)", (uint32) devices, monitors, is_virtual, use_clipboard)
            );
        }

        // After the reply, so the app is ready to hear what is on the clipboard already
        if (use_clipboard) {
            var path = new ObjectPath (session_handle);
            Idle.add (() => {
                clipboard.enable.begin (path, session);
                return Source.REMOVE;
            }, Priority.HIGH);
        }
    }

    // True if a remembered choice covers this request and everything in it still exists
    private bool restore (
        Session session,
        ScreenCast.Session? screen,
        out DeviceType devices,
        out string[] monitors,
        out bool is_virtual
    ) {
        devices = 0;
        monitors = {};
        is_virtual = false;

        var data = session.restore_data;
        if (data == null || session.persist_mode == 0 || !data.is_of_type (new VariantType ("(suv)"))) {
            return false;
        }

        // Version 1 was written before there was a clipboard permission
        var version = data.get_child_value (1).get_uint32 ();
        if (data.get_child_value (0).get_string () != "Pantheon" || version < 1 || version > 2) {
            return false;
        }

        var stored = data.get_child_value (2).get_variant ();
        if (!stored.is_of_type (new VariantType (version == 1 ? "(uasb)" : "(uasbb)"))) {
            return false;
        }

        if (session.clipboard_requested && (version == 1 || !stored.get_child_value (3).get_boolean ())) {
            return false;
        }

        devices = (DeviceType) stored.get_child_value (0).get_uint32 () & session.requested_devices;
        monitors = stored.get_child_value (1).dup_strv ();
        is_virtual = stored.get_child_value (2).get_boolean ();

        // Never restore a request for more than was allowed before
        if (devices != session.requested_devices) {
            return false;
        }

        var had_screens = monitors.length > 0 || is_virtual;
        if (screen == null) {
            monitors = {};
            is_virtual = false;
            return true;
        }

        if (!had_screens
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

    private Dialog create_dialog (Session session, ScreenCast.Session? screen, string app_id, string parent_window) {
        DesktopAppInfo? app_info = null;
        if (app_id != "") {
            app_info = new DesktopAppInfo (app_id + ".desktop");
        }

        var dialog = new Dialog (
            session.requested_devices, session.clipboard_requested, screen, app_id != "" && session.persist_mode != 0
        ) {
            title = _("An application wants to control this device"),
            secondary_icon = new ThemedIcon ("input-mouse"),
            secondary_text = _("It will be able to act as you, including in other apps."),
            parent_handle = parent_window,
            allow_label = _("Allow"),
            cancel_label = _("Deny")
        };

        if (app_info != null) {
            dialog.primary_icon = app_info.get_icon ();
            dialog.title = _("“%s” wants to control this device").printf (app_info.get_display_name ());
        }

        return dialog;
    }

    private async bool start_mutter (
        Session session,
        ScreenCast.Session? screen,
        uint64[] windows,
        string[] monitors,
        bool is_virtual
    ) {
        try {
            var path = yield mutter.create_session ();
            var mutter_session = yield Bus.get_proxy<Mutter.RemoteDesktopSession> (
                SESSION, "org.gnome.Mutter.RemoteDesktop", path
            );
            mutter_session.closed.connect (() => {
                session.mutter_session = null;
                session.close.begin ();
            });
            session.mutter_session = mutter_session;

            if (screen == null) {
                yield mutter_session.start ();
                return !session.is_closed;
            }

            if (!(yield screen.init (mutter_session.session_id))
                || !(yield screen.record_sources (windows, monitors, is_virtual))) {
                return false;
            }

            var streaming = false;
            var waiting = false;
            var handler = screen.started.connect ((screen_response) => {
                streaming = screen_response == RESPONSE_OK;
                if (waiting) {
                    waiting = false;
                    start_mutter.callback ();
                }
            });
            var timeout = Timeout.add_seconds (STREAM_TIMEOUT_SECONDS, () => {
                if (waiting) {
                    waiting = false;
                    start_mutter.callback ();
                }
                return Source.CONTINUE;
            });

            yield mutter_session.start ();
            if (!streaming) {
                waiting = true;
                yield;
            }

            Source.remove (timeout);
            screen.disconnect (handler);

            return streaming && !session.is_closed;
        } catch (Error e) {
            warning ("Failed to start the remote desktop session: %s", e.message);
            return false;
        }
    }

    public async void notify_pointer_motion (
        ObjectPath session_handle, HashTable<string, Variant> options, double dx, double dy
    ) throws DBusError, IOError {
        yield require_device (session_handle, POINTER).mutter_session.notify_pointer_motion_relative (dx, dy);
    }

    public async void notify_pointer_motion_absolute (
        ObjectPath session_handle, HashTable<string, Variant> options, uint stream, double x, double y
    ) throws DBusError, IOError {
        var session = require_device (session_handle, POINTER);
        yield session.mutter_session.notify_pointer_motion_absolute (require_stream (session, stream), x, y);
    }

    public async void notify_pointer_button (
        ObjectPath session_handle, HashTable<string, Variant> options, int button, uint state
    ) throws DBusError, IOError {
        yield require_device (session_handle, POINTER).mutter_session.notify_pointer_button (button, state != 0);
    }

    public async void notify_pointer_axis (
        ObjectPath session_handle, HashTable<string, Variant> options, double dx, double dy
    ) throws DBusError, IOError {
        uint flags = "finish" in options && (bool) options["finish"] ? 1 : 0;
        yield require_device (session_handle, POINTER).mutter_session.notify_pointer_axis (dx, dy, flags);
    }

    public async void notify_pointer_axis_discrete (
        ObjectPath session_handle, HashTable<string, Variant> options, uint axis, int steps
    ) throws DBusError, IOError {
        yield require_device (session_handle, POINTER).mutter_session.notify_pointer_axis_discrete (axis, steps);
    }

    public async void notify_keyboard_keycode (
        ObjectPath session_handle, HashTable<string, Variant> options, int keycode, uint state
    ) throws DBusError, IOError {
        yield require_device (session_handle, KEYBOARD).mutter_session.notify_keyboard_keycode (keycode, state != 0);
    }

    public async void notify_keyboard_keysym (
        ObjectPath session_handle, HashTable<string, Variant> options, int keysym, uint state
    ) throws DBusError, IOError {
        yield require_device (session_handle, KEYBOARD).mutter_session.notify_keyboard_keysym (keysym, state != 0);
    }

    public async void notify_touch_down (
        ObjectPath session_handle, HashTable<string, Variant> options, uint stream, uint slot, double x, double y
    ) throws DBusError, IOError {
        var session = require_device (session_handle, TOUCHSCREEN);
        yield session.mutter_session.notify_touch_down (require_stream (session, stream), slot, x, y);
    }

    public async void notify_touch_motion (
        ObjectPath session_handle, HashTable<string, Variant> options, uint stream, uint slot, double x, double y
    ) throws DBusError, IOError {
        var session = require_device (session_handle, TOUCHSCREEN);
        yield session.mutter_session.notify_touch_motion (require_stream (session, stream), slot, x, y);
    }

    public async void notify_touch_up (
        ObjectPath session_handle, HashTable<string, Variant> options, uint slot
    ) throws DBusError, IOError {
        yield require_device (session_handle, TOUCHSCREEN).mutter_session.notify_touch_up (slot);
    }

    [DBus (name = "ConnectToEIS")]
    public async UnixInputStream connect_to_eis (
        ObjectPath session_handle, string app_id, HashTable<string, Variant> options
    ) throws DBusError, IOError {
        var session = require_session (session_handle);
        if (!session.started || session.mutter_session == null) {
            throw new DBusError.ACCESS_DENIED ("The session has not started");
        }

        var mutter_options = empty_results ();
        mutter_options["device-types"] = (uint32) session.granted_devices;
        return yield session.mutter_session.connect_to_eis (mutter_options);
    }
}
