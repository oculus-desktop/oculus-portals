/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.RemoteDesktop backend. Downstream only.
 * Why: remote support, automation and input-sharing apps need the RemoteDesktop portal; Pantheon
 * has no backend. Mutter already implements org.gnome.Mutter.RemoteDesktop, so this is a
 * translation layer, a consent dialog and the pairing with a screen cast.
 * Removal condition: drop if elementary/portals ships its own RemoteDesktop backend.
 */

[Flags]
public enum RemoteDesktop.DeviceType {
    KEYBOARD = 1,
    POINTER = 2,
    TOUCHSCREEN = 4,
}

[DBus (name = "org.gnome.Mutter.RemoteDesktop")]
private interface Mutter.RemoteDesktop : Object {
    public abstract async ObjectPath create_session () throws DBusError, IOError;
    public abstract uint supported_device_types { get; }
}

[DBus (name = "org.gnome.Mutter.RemoteDesktop.Session")]
private interface Mutter.RemoteDesktopSession : Object {
    public signal void closed ();
    public signal void selection_owner_changed (HashTable<string, Variant> options);
    public signal void selection_transfer (string mime_type, uint serial);

    public abstract async void enable_clipboard (HashTable<string, Variant> options) throws DBusError, IOError;
    public abstract async void set_selection (HashTable<string, Variant> options) throws DBusError, IOError;
    public abstract async UnixOutputStream selection_write (uint serial) throws DBusError, IOError;
    public abstract async void selection_write_done (uint serial, bool success) throws DBusError, IOError;
    public abstract async UnixInputStream selection_read (string mime_type) throws DBusError, IOError;

    public abstract string session_id { owned get; }

    public abstract async void start () throws DBusError, IOError;
    public abstract async void stop () throws DBusError, IOError;
    public abstract async void notify_keyboard_keycode (uint keycode, bool state) throws DBusError, IOError;
    public abstract async void notify_keyboard_keysym (uint keysym, bool state) throws DBusError, IOError;
    public abstract async void notify_pointer_button (int button, bool state) throws DBusError, IOError;
    public abstract async void notify_pointer_axis (double dx, double dy, uint flags) throws DBusError, IOError;
    public abstract async void notify_pointer_axis_discrete (uint axis, int steps) throws DBusError, IOError;
    public abstract async void notify_pointer_motion_relative (double dx, double dy) throws DBusError, IOError;
    public abstract async void notify_pointer_motion_absolute (string stream, double x, double y) throws DBusError, IOError;
    public abstract async void notify_touch_down (string stream, uint slot, double x, double y) throws DBusError, IOError;
    public abstract async void notify_touch_motion (string stream, uint slot, double x, double y) throws DBusError, IOError;
    public abstract async void notify_touch_up (uint slot) throws DBusError, IOError;
    [DBus (name = "ConnectToEIS")]
    public abstract async UnixInputStream connect_to_eis (HashTable<string, Variant> options) throws DBusError, IOError;
}

[DBus (name = "org.freedesktop.impl.portal.Session")]
public class RemoteDesktop.Session : Object {
    // No arguments: the frontend ignores the signal if it has any
    public signal void closed ();

    public uint version { get; default = 1; }

    // The screen half; only used if the app also selected sources
    internal ScreenCast.Session screen = new ScreenCast.Session ();

    internal Mutter.RemoteDesktopSession? mutter_session = null;
    internal DeviceType requested_devices = KEYBOARD | POINTER | TOUCHSCREEN;
    internal DeviceType granted_devices = 0;
    internal uint32 persist_mode = 0;
    internal Variant? restore_data = null;
    internal bool clipboard_requested = false;
    internal bool clipboard_enabled = false;

    internal bool starting = false;
    internal bool started = false;
    internal bool is_closed = false;
    internal Dialog? dialog = null;

    [DBus (name = "Close")]
    public async void close () throws DBusError, IOError {
        if (is_closed) {
            return;
        }

        is_closed = true;
        started = false;

        if (dialog != null) {
            dialog.response (CANCEL);
        }

        yield stop_mutter ();
        closed ();
    }

    // Also ends the paired screen cast
    internal async void stop_mutter () {
        var stopping = mutter_session;
        mutter_session = null;
        if (stopping == null) {
            return;
        }

        try {
            yield stopping.stop ();
        } catch (Error e) {
            debug ("Mutter session already gone: %s", e.message);
        }
    }
}
