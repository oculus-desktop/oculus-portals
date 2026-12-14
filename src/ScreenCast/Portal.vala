/*
 * SPDX-FileCopyrightText: 2024 elementary, Inc. (https://elementary.io)
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Authored by: Leonhard Kargl <leo.kargl@proton.me>
 */

[Flags]
public enum ScreenCast.SourceType {
    MONITOR = 1,
    WINDOW = 2,
    VIRTUAL = 4,
}

[Flags]
public enum ScreenCast.CursorMode {
    HIDDEN = 1,
    EMBEDDED = 2,
    METADATA = 4,
}

[DBus (name = "org.freedesktop.impl.portal.ScreenCast")]
public class ScreenCast.Portal : Object {
    public SourceType available_source_types { get; default = MONITOR | WINDOW | VIRTUAL; }
    public CursorMode available_cursor_modes { get; default = HIDDEN | EMBEDDED | METADATA; }
    [DBus (name = "version")]
    public uint version { get; default = 6; }

    private DBusConnection connection;

    private HashTable<string, Session> sessions;

    // Oculus Desktop: screen halves of RemoteDesktop sessions. The frontend sends SelectSources for
    // them here, with the RemoteDesktop session handle.
    internal static HashTable<string, Session> remote_desktop_sessions;

    class construct {
        remote_desktop_sessions = new HashTable<string, Session> (str_hash, str_equal);
    }

    public Portal (DBusConnection connection) {
        this.connection = connection;
        sessions = new HashTable<string, Session> (str_hash, str_equal);
        LockMonitor.get_default ().locked.connect (close_all);
    }

    private void close_all () {
        Session[] open_sessions = {};
        sessions.foreach ((path, session) => open_sessions += session);
        foreach (var session in open_sessions) {
            session.close.begin ();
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
        if (yield LockMonitor.get_default ().is_locked ()) {
            response = 2;
            results = new HashTable<string, Variant> (str_hash, str_equal);
            return;
        }

        var session = new Session ();
        try {
            var session_register_id = connection.register_object (session_handle, session);
            sessions[session_handle] = session;
            session.closed.connect (() => {
                connection.unregister_object (session_register_id);
                sessions.remove (session_handle);
            });
        } catch (Error e) {
            warning ("Failed to export session object: %s", e.message);
            throw new DBusError.OBJECT_PATH_IN_USE (e.message);
        }

        if (!yield session.init ()) { // Todo: maybe allow cancelling via request object? In my test this didn't take longer than 100ms
            throw new IOError.FAILED ("Failed to create mutter ScreenCast session.");
        }

        response = 0;
        results = new HashTable<string, Variant> (str_hash, str_equal);
        results["session_id"] = Uuid.string_random ();
    }

    public async void select_sources (
        ObjectPath handle,
        ObjectPath session_handle,
        string app_id,
        HashTable<string, Variant> options,
        out uint response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        SourceType source_types = MONITOR;
        if ("types" in options) {
            source_types = (SourceType) options["types"];
        }

        bool multiple = false;
        if ("multiple" in options) {
            multiple = (bool) options["multiple"];
        }

        CursorMode cursor_mode = HIDDEN;
        if ("cursor_mode" in options) {
            cursor_mode = (CursorMode) options["cursor_mode"];
        }

        var session = sessions[session_handle] ?? remote_desktop_sessions[session_handle];
        if (session == null) {
            throw new DBusError.FAILED ("No such session");
        }

        session.select_sources (source_types, multiple, cursor_mode);

        // The frontend refuses these for the screen half of a RemoteDesktop session
        if ("persist_mode" in options) {
            session.persist_mode = (uint32) options["persist_mode"];
        }

        if ("restore_data" in options) {
            session.restore_data = options["restore_data"];
        }

        response = 0;
        results = new HashTable<string, Variant> (str_hash, str_equal);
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
        results = new HashTable<string, Variant> (str_hash, str_equal);

        var session = sessions[session_handle];
        if (session == null) {
            throw new DBusError.FAILED ("No such session");
        }

        var request = new PortalRequest ();
        var cancel_handler = request.closed.connect (() => session.cancel_start ());
        request.export (connection, handle);
        try {
            response = yield start_session (request, session, app_id, parent_window, results);
        } finally {
            request.unexport (connection);
            request.disconnect (cancel_handler);
        }
    }

    private async uint start_session (
        PortalRequest request,
        Session session,
        string app_id,
        string parent_window,
        HashTable<string, Variant> results
    ) throws DBusError, IOError {
        if (yield LockMonitor.get_default ().is_locked ()) {
            return 1;
        }

        // Oculus Desktop: "Always allow". Restore data only says which screens this app had.
        var grant = yield Grant.lookup (Grant.SCREEN_CAST_TABLE, app_id);
        if (grant != null) {
            var restored = Grant.parse (session.restore_data);
            if (restored != null && restored.fits (session)) {
                grant = restored;
            } else if (!grant.fits (session)) {
                grant = null;
            }
        }

        // The lock screen or the app may have ended this while we were looking
        if (request.is_closed || session.is_closed) {
            return 1;
        }

        uint _response = 2;
        Session.PipeWireStream[] streams = {};
        var resumed = false;
        session.started.connect ((session_response, session_streams) => {
            // A lock can close the session just as its streams arrive
            if (resumed) {
                return;
            }
            resumed = true;

            _response = session_response;
            streams = session_streams;

            start_session.callback ();
        });

        if (grant != null) {
            session.start_allowed (grant);
        } else {
            session.start (app_id, parent_window);
        }

        yield;

        if (request.is_closed) {
            yield session.close ();
            return 1;
        }

        if (_response == 2) {
            throw new IOError.FAILED ("Failed to get pipewire streams");
        }

        results["streams"] = streams;

        if (_response == 0) {
            var allowed = session.to_remember ?? grant;
            if (session.to_remember != null) {
                yield session.to_remember.save (Grant.SCREEN_CAST_TABLE, app_id);
            }

            if (allowed != null && session.persist_mode != 0) {
                results["persist_mode"] = session.persist_mode;
                results["restore_data"] = allowed.serialize ();
            }
        }

        return _response;
    }
}
