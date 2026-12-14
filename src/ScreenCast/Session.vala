/*
 * SPDX-FileCopyrightText: 2024 elementary, Inc. (https://elementary.io)
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Authored by: Leonhard Kargl <leo.kargl@proton.me>
 */

[DBus (name = "org.gnome.Mutter.ScreenCast")]
private interface Mutter.ScreenCast : Object {
    public abstract int version { get; }
    public abstract async ObjectPath create_session (HashTable<string, Variant> options) throws DBusError, IOError;
}

[DBus (name = "org.gnome.Mutter.ScreenCast.Session")]
private interface Mutter.ScreenCastSession : Object {
    public signal void closed ();

    public abstract async ObjectPath record_area (int x, int y, int width, int height, HashTable<string, Variant> properties) throws DBusError, IOError;
    public abstract async ObjectPath record_monitor (string connector, HashTable<string, Variant> properties) throws DBusError, IOError;
    public abstract async ObjectPath record_virtual (HashTable<string, Variant> properties) throws DBusError, IOError;
    public abstract async ObjectPath record_window (HashTable<string, Variant> properties) throws DBusError, IOError;

    public abstract async void start () throws DBusError, IOError;
    public abstract async void stop () throws DBusError, IOError;
}

[DBus (name = "org.gnome.Mutter.ScreenCast.Stream")]
private interface Mutter.ScreenCastStream : Object {
    public abstract HashTable<string, Variant> parameters { owned get; }

    public signal void pipe_wire_stream_added (uint node_id);
    // Since API version 5, with the node's serial
    [DBus (name = "PipeWireStreamAddedV2")]
    public signal void pipe_wire_stream_added_v2 (HashTable<string, Variant> properties);
}

[DBus (name = "org.freedesktop.impl.portal.Session")]
public class ScreenCast.Session : Object {
    public struct PipeWireStream {
        uint node_id;
        HashTable<string, Variant> properties;
    }

    // No arguments: the frontend ignores the signal if it has any
    public signal void closed ();

    internal signal void started (uint response, PipeWireStream[] streams);

    public uint version { get; default = 1; }

    private Mutter.ScreenCastSession session;
    private int mutter_version = 0;

    private SourceType source_types;
    private bool allow_multiple;
    private CursorMode cursor_mode;

    private PipeWireStream[] streams = {};
    private int required_streams = 0;

    // Oculus Desktop: a RemoteDesktop session owns this one, and starts and stops it in Mutter
    private bool paired = false;
    internal bool is_closed = false;
    private bool start_pending = false;
    private bool mutter_closed = false;
    private Dialog? dialog = null;
    // Mutter takes absolute input positions relative to a stream, the portal names it by PipeWire node
    private HashTable<uint, string> stream_paths = new HashTable<uint, string> (null, null);
    internal bool sources_selected { get; private set; default = false; }
    internal uint32 persist_mode = 0;
    internal Variant? restore_data = null;
    // What the user asked to always allow, once the streams are there
    internal Grant? to_remember = null;
    internal SourceType selected_types { get { return source_types; } }
    internal bool multiple_allowed { get { return allow_multiple; } }

    internal async bool init (string? remote_desktop_session_id = null) {
        Mutter.ScreenCast proxy;
        try {
            proxy = yield Bus.get_proxy (SESSION, "org.gnome.Mutter.ScreenCast", "/org/gnome/Mutter/ScreenCast");
        } catch (Error e) {
            warning ("Failed to get proxy: %s", e.message);
            return false;
        }

        string session_handle;
        try {
            var options = new HashTable<string, Variant> (str_hash, str_equal);
            if (remote_desktop_session_id != null) {
                options["remote-desktop-session-id"] = remote_desktop_session_id;
                paired = true;
            }

            session_handle = yield proxy.create_session (options);
            mutter_version = proxy.version;
        } catch (Error e) {
            warning ("Failed to create session: %s", e.message);
            return false;
        }

        try {
            session = yield Bus.get_proxy (SESSION, "org.gnome.Mutter.ScreenCast", session_handle);
            // Oculus Desktop: Mutter can end a session by itself, e.g. the panel's Stop button.
            // A paired session is ended by its RemoteDesktop session instead.
            if (!paired) {
                session.closed.connect (on_mutter_closed);
            }
        } catch (Error e) {
            warning ("Failed to get session object: %s", e.message);
            return false;
        }

        return true;
    }

    private void on_mutter_closed () {
        mutter_closed = true;
        if (is_closed) {
            return;
        }

        // Don't leave a Start call waiting for streams that will never arrive
        if (required_streams == 0 || streams.length < required_streams) {
            started (2, streams);
        }

        close.begin ();
    }

    internal void select_sources (SourceType source_types, bool allow_multiple, CursorMode cursor_mode) {
        this.source_types = source_types;
        this.allow_multiple = allow_multiple;
        this.cursor_mode = cursor_mode;
        sources_selected = true;
    }

    internal unowned string? get_stream_path (uint node_id) {
        return stream_paths[node_id];
    }

    internal PipeWireStream[] get_streams () {
        return streams;
    }

    internal void start (string app_id, string parent_window) {
        start_pending = true;
        dialog = new Dialog (source_types, allow_multiple, app_id != "") {
            title = _("An application wants to access the screen"),
            secondary_icon = new ThemedIcon ("emblem-portal-screencast"),
            secondary_text = _("Select which parts of the screen to share:"),
            parent_handle = parent_window
        };

        if (app_id != "") {
            var app_info = new DesktopAppInfo (app_id + ".desktop");
            if (app_info != null) {
                dialog.primary_icon = app_info.get_icon ();
                dialog.title = _("“%s” wants to access the screen").printf (app_info.get_display_name ());
            }
        }

        dialog.response.connect ((response) => {
            switch (response) {
                case ALLOW:
                    if (dialog.get_remember ()) {
                        to_remember = new Grant (0, dialog.get_selected_monitors (), dialog.get_virtual (), false);
                    }

                    setup_recording.begin (
                        dialog.get_selected_windows (),
                        dialog.get_selected_monitors (),
                        dialog.get_virtual ()
                    );
                    break;

                case CANCEL:
                case DELETE_EVENT:
                    started (1, streams);
                    break;
            }

            dialog.destroy ();
            dialog = null;
        });

        dialog.present ();
    }

    // Oculus Desktop: record what the user always allowed, without a dialog
    internal void start_allowed (Grant grant) {
        start_pending = true;
        setup_recording.begin ({}, grant.monitors, grant.is_virtual);
    }

    // Oculus Desktop: the app withdrew its Start request
    internal void cancel_start () {
        if (dialog != null) {
            dialog.response (CANCEL);
        } else {
            close.begin ();
        }
    }

    private uint get_mutter_cursor_mode () {
        switch (cursor_mode) {
            case HIDDEN:
                return 0;
            case EMBEDDED:
                return 1;
            case METADATA:
                return 2;
        }

        return 0;
    }

    // Returns false if nothing could be recorded. The streams arrive with `started` once Mutter starts.
    internal async bool record_sources (uint64[] selected_windows, string[] selected_monitors, bool is_virtual) {
        //Should we fail if one fails or if all fail? Currently it's all
        foreach (var window in selected_windows) {
            if (yield record_window (window)) {
                required_streams++;
            }
        }

        foreach (var connector in selected_monitors) {
            if (yield record_monitor (connector)) {
                required_streams++;
            }
        }

        if (is_virtual && yield record_virtual ()) {
            required_streams++;
        }

        if (required_streams == 0) {
            warning ("At least one stream has to be successfully setup.");
            return false;
        }

        return true;
    }

    private async void setup_recording (uint64[] selected_windows, string[] selected_monitors, bool is_virtual) {
        if (!yield record_sources (selected_windows, selected_monitors, is_virtual)) {
            started (2, streams);
            return;
        }

        if (is_closed) {
            started (1, streams);
            return;
        }

        try {
            yield session.start ();
            if (is_closed) {
                yield session.stop ();
                started (1, streams);
            }
        } catch (Error e) {
            warning ("Failed to start mutter session: %s", e.message);
            started (2, streams);
        }
    }

    private async bool record_window (uint64 uid) {
        var options = new HashTable<string, Variant> (str_hash, str_equal);
        options["window-id"] = uid;
        options["cursor-mode"] = get_mutter_cursor_mode ();

        ObjectPath path;
        try {
            path = yield session.record_window (options);
        } catch (Error e) {
            warning ("Failed to record window: %s", e.message);
            return false;
        }

        return yield setup_mutter_stream (path, WINDOW);
    }

    private async bool record_monitor (string connector) {
        var options = new HashTable<string, Variant> (str_hash, str_equal);
        options["cursor-mode"] = get_mutter_cursor_mode ();

        ObjectPath path;
        try {
            path = yield session.record_monitor (connector, options);
        } catch (Error e) {
            warning ("Failed to record virtual: %s", e.message);
            return false;
        }

        return yield setup_mutter_stream (path, MONITOR);
    }

    private async bool record_virtual () {
        var options = new HashTable<string, Variant> (str_hash, str_equal);
        options["cursor-mode"] = get_mutter_cursor_mode ();

        ObjectPath path;
        try {
            path = yield session.record_virtual (options);
        } catch (Error e) {
            warning ("Failed to record virtual: %s", e.message);
            return false;
        }

        return yield setup_mutter_stream (path, VIRTUAL);
    }

    private async bool setup_mutter_stream (ObjectPath proxy_path, SourceType source_type) {
        Mutter.ScreenCastStream mutter_stream;
        try {
            mutter_stream = yield Bus.get_proxy (SESSION, "org.gnome.Mutter.ScreenCast", proxy_path);
        } catch (Error e) {
            warning ("Failed to get mutter stream proxy: %s", e.message);
            return false;
        }

        // Mutter sends both, listen to one
        if (mutter_version >= 5) {
            mutter_stream.pipe_wire_stream_added_v2.connect ((node) => {
                add_stream (
                    mutter_stream, proxy_path, source_type,
                    node["node-id"].get_uint32 (), node["node-serial"].get_uint64 ()
                );
            });
        } else {
            mutter_stream.pipe_wire_stream_added.connect ((node_id) => {
                add_stream (mutter_stream, proxy_path, source_type, node_id, null);
            });
        }

        return true;
    }

    private void add_stream (
        Mutter.ScreenCastStream mutter_stream,
        ObjectPath proxy_path,
        SourceType source_type,
        uint node_id,
        uint64? node_serial
    ) {
        var properties = new HashTable<string, Variant> (str_hash, str_equal);
        properties["source_type"] = source_type;

        if (node_serial != null) {
            properties["pipewire-serial"] = new Variant.uint64 (node_serial);
        }

        if ("size" in mutter_stream.parameters) {
            properties["size"] = mutter_stream.parameters["size"];
        }

        if ("position" in mutter_stream.parameters) {
            properties["position"] = mutter_stream.parameters["position"];
        }

        if ("mapping-id" in mutter_stream.parameters) {
            properties["mapping_id"] = mutter_stream.parameters["mapping-id"];
        }

        stream_paths[node_id] = proxy_path;

        PipeWireStream stream = {
            node_id,
            properties
        };

        pipe_wire_stream_added (stream);
    }

    private void pipe_wire_stream_added (PipeWireStream pipe_wire_stream) {
        streams += pipe_wire_stream;
        if (streams.length == required_streams) {
            started (0, streams);
        }
    }

    public async void close () throws DBusError, IOError {
        if (is_closed) {
            return;
        }

        is_closed = true;

        if (dialog != null) {
            dialog.response (CANCEL);
        }

        // Don't leave a Start call waiting for a session that is gone
        if (start_pending) {
            start_pending = false;
            started (1, streams);
        }

        if (session != null && !paired && !mutter_closed) {
            try {
                yield session.stop ();
            } catch (Error e) {
                warning ("Failed to close mutter ScreenCast session: %s", e.message);
            }
        }

        closed ();
    }
}
