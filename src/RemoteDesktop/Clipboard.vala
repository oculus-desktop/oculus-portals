/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.Clipboard for remote desktop sessions. Downstream only.
 * Removal condition: as for the RemoteDesktop backend next to it.
 */

[DBus (name = "org.freedesktop.impl.portal.Clipboard")]
public class RemoteDesktop.Clipboard : Object {
    public signal void selection_owner_changed (ObjectPath session_handle, HashTable<string, Variant> options);
    public signal void selection_transfer (ObjectPath session_handle, string mime_type, uint serial);

    [DBus (name = "version")]
    public uint version { get; default = 1; }

    private Portal remote_desktop;

    public Clipboard (Portal remote_desktop) {
        this.remote_desktop = remote_desktop;
    }

    // The app only reaches the clipboard if the user allowed it for this session
    private Mutter.RemoteDesktopSession require_clipboard (ObjectPath session_handle) throws DBusError {
        var session = remote_desktop.require_session (session_handle);
        if (!session.started || session.mutter_session == null || !session.clipboard_enabled) {
            throw new DBusError.ACCESS_DENIED ("The session was not allowed to use the clipboard");
        }
        return session.mutter_session;
    }

    public async void request_clipboard (
        ObjectPath session_handle, HashTable<string, Variant> options
    ) throws DBusError, IOError {
        var session = remote_desktop.require_session (session_handle);
        if (session.starting || session.started) {
            throw new DBusError.FAILED ("The session has already started");
        }
        session.clipboard_requested = true;
    }

    public async void set_selection (
        ObjectPath session_handle, HashTable<string, Variant> options
    ) throws DBusError, IOError {
        var mutter_options = new HashTable<string, Variant> (str_hash, str_equal);
        if ("mime_types" in options) {
            mutter_options["mime-types"] = options["mime_types"];
        }
        yield require_clipboard (session_handle).set_selection (mutter_options);
    }

    public async UnixOutputStream selection_write (
        ObjectPath session_handle, uint serial
    ) throws DBusError, IOError {
        return yield require_clipboard (session_handle).selection_write (serial);
    }

    public async void selection_write_done (
        ObjectPath session_handle, uint serial, bool success
    ) throws DBusError, IOError {
        yield require_clipboard (session_handle).selection_write_done (serial, success);
    }

    public async UnixInputStream selection_read (
        ObjectPath session_handle, string mime_type
    ) throws DBusError, IOError {
        return yield require_clipboard (session_handle).selection_read (mime_type);
    }

    // Called once a session is allowed the clipboard
    internal async void enable (ObjectPath session_handle, Session session) {
        unowned var mutter_session = session.mutter_session;
        if (mutter_session == null || !session.clipboard_enabled) {
            return;
        }

        string path = session_handle;
        mutter_session.selection_owner_changed.connect ((options) => {
            var results = new HashTable<string, Variant> (str_hash, str_equal);
            if ("mime-types" in options) {
                // Mutter wraps the list in a tuple
                var types = options["mime-types"];
                results["mime_types"] = types.is_of_type (new VariantType ("(as)")) ? types.get_child_value (0) : types;
            }
            if ("session-is-owner" in options) {
                results["session_is_owner"] = options["session-is-owner"];
            }
            selection_owner_changed (new ObjectPath (path), results);
        });
        mutter_session.selection_transfer.connect ((mime_type, serial) => {
            selection_transfer (new ObjectPath (path), mime_type, serial);
        });

        try {
            yield mutter_session.enable_clipboard (new HashTable<string, Variant> (str_hash, str_equal));
        } catch (Error e) {
            warning ("Failed to enable the clipboard: %s", e.message);
        }
    }
}
