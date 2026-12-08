/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

// The request object xdg-desktop-portal closes to withdraw a dialog.
[DBus (name = "org.freedesktop.impl.portal.Request")]
public class Print.Request : Object {
    [DBus (visible = false)]
    public signal void closed ();

    public void close () throws DBusError, IOError {
        closed ();
    }
}
