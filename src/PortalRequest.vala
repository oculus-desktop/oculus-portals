/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: the request object xdg-desktop-portal closes to withdraw a dialog.
 */

[DBus (name = "org.freedesktop.impl.portal.Request")]
public class PortalRequest : Object {
    [DBus (visible = false)]
    public signal void closed ();

    internal bool is_closed { get; private set; default = false; }

    private uint register_id = 0;

    internal void export (DBusConnection connection, ObjectPath handle) {
        try {
            register_id = connection.register_object (handle, this);
        } catch (IOError e) {
            warning ("Failed to export the request object: %s", e.message);
        }
    }

    internal void unexport (DBusConnection connection) {
        if (register_id != 0) {
            connection.unregister_object (register_id);
            register_id = 0;
        }
    }

    public void close () throws DBusError, IOError {
        if (!is_closed) {
            is_closed = true;
            closed ();
        }
    }
}
