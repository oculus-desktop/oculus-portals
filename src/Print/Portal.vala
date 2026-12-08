/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

[DBus (name = "org.freedesktop.impl.portal.Print")]
public class Print.Portal : Object {
    // What was chosen in PreparePrint, kept for the Print call that follows it.
    private class Choice : Object {
        public string app_id;
        public Gtk.Printer printer;
        public Gtk.PrintSettings settings;
        public Gtk.PageSetup page_setup;
        public uint expiry;
    }

    private const uint KEEP_SECONDS = 300;

    private DBusConnection connection;
    private HashTable<uint, Choice> choices = new HashTable<uint, Choice> (direct_hash, direct_equal);

    public Portal (DBusConnection connection) {
        this.connection = connection;
    }

    public async void prepare_print (
        ObjectPath handle,
        string app_id,
        string parent_window,
        string title,
        HashTable<string, Variant> settings,
        HashTable<string, Variant> page_setup,
        HashTable<string, Variant> options,
        out uint32 response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        var _results = new HashTable<string, Variant> (str_hash, str_equal);

        var dialog = create_dialog (title, options);
        dialog.embed_page_setup = true;
        dialog.set_settings (new Gtk.PrintSettings.from_gvariant (to_vardict (settings)));
        dialog.set_page_setup (new Gtk.PageSetup.from_gvariant (to_vardict (page_setup)));

        Choice? choice;
        uint32 _response = yield run_dialog (dialog, handle, app_id, parent_window, out choice);

        if (choice != null) {
            uint token = remember (choice);
            _results["settings"] = choice.settings.to_gvariant ();
            _results["page-setup"] = choice.page_setup.to_gvariant ();
            _results["token"] = new Variant.uint32 (token);
        }

        response = _response;
        results = _results;
    }

    // The file descriptor arrives as a stream that owns it, so it is closed exactly once.
    public async void print (
        ObjectPath handle,
        string app_id,
        string parent_window,
        string title,
        UnixInputStream fd,
        HashTable<string, Variant> options,
        out uint32 response,
        out HashTable<string, Variant> results
    ) throws DBusError, IOError {
        results = new HashTable<string, Variant> (str_hash, str_equal);

        Choice? choice = null;
        if ("token" in options && options["token"].is_of_type (VariantType.UINT32)) {
            choice = recall (app_id, options["token"].get_uint32 ());
        }

        if (choice == null) {
            var dialog = create_dialog (title, options);
            uint32 answer = yield run_dialog (dialog, handle, app_id, parent_window, out choice);
            if (choice == null) {
                response = answer;
                return;
            }
        }

        response = (yield send (choice, app_id, fd)) ? 0 : 2;
    }

    private static Gtk.PrintUnixDialog create_dialog (string title, HashTable<string, Variant> options) {
        // No preview: there is no previewer to hand the file to.
        var capabilities = Gtk.PrintCapabilities.PAGE_SET | Gtk.PrintCapabilities.COPIES
            | Gtk.PrintCapabilities.COLLATE | Gtk.PrintCapabilities.REVERSE
            | Gtk.PrintCapabilities.SCALE | Gtk.PrintCapabilities.NUMBER_UP;

        if ("supported_output_file_formats" in options) {
            var formats = options["supported_output_file_formats"].get_strv ();
            // GTK has no capability for SVG, so an app that offers it keeps every format.
            if (!("svg" in formats)) {
                if ("pdf" in formats) {
                    capabilities |= Gtk.PrintCapabilities.GENERATE_PDF;
                }
                if ("ps" in formats) {
                    capabilities |= Gtk.PrintCapabilities.GENERATE_PS;
                }
            }
        }

        return new Gtk.PrintUnixDialog (title, null) {
            manual_capabilities = capabilities,
            modal = !("modal" in options) || options["modal"].get_boolean ()
        };
    }

    // Shows the dialog and returns the portal response code; `choice` is set only when printing was accepted.
    private async uint32 run_dialog (
        Gtk.PrintUnixDialog dialog,
        ObjectPath handle,
        string app_id,
        string parent_window,
        out Choice? choice
    ) throws DBusError, IOError {
        choice = null;

        var request = new Request ();
        uint register_id;
        try {
            register_id = connection.register_object (handle, request);
        } catch (IOError e) {
            dialog.destroy ();
            throw new DBusError.OBJECT_PATH_IN_USE (e.message);
        }

        int answer = Gtk.ResponseType.DELETE_EVENT;
        var handler = dialog.response.connect ((id) => {
            answer = id;
            run_dialog.callback ();
        });
        var closing = request.closed.connect (() => dialog.response (Gtk.ResponseType.DELETE_EVENT));

        // Gtk.Native has a realize () too, which does not create the surface.
        ((Gtk.Widget) dialog).realize ();
        if (parent_window != "") {
            try {
                ExternalWindow.from_handle (parent_window).set_parent_of (dialog.get_surface ());
            } catch (Error e) {
                warning ("Failed to associate portal window with parent window %s: %s", parent_window, e.message);
            }
        }
        dialog.present ();
        yield;

        dialog.disconnect (handler);
        request.disconnect (closing);
        connection.unregister_object (register_id);

        uint32 response = 2;
        unowned var printer = dialog.get_selected_printer ();
        if (answer == Gtk.ResponseType.OK && printer != null) {
            choice = new Choice () {
                app_id = app_id,
                printer = printer,
                settings = dialog.get_settings (),
                page_setup = dialog.get_page_setup ()
            };
            response = 0;
        } else if (answer == Gtk.ResponseType.CANCEL) {
            response = 1;
        }

        dialog.destroy ();
        return response;
    }

    private uint remember (Choice choice) {
        uint token = Random.next_int ();
        while (token == 0 || token in choices) {
            token = Random.next_int ();
        }

        choice.expiry = Timeout.add_seconds (KEEP_SECONDS, () => {
            choices.remove (token);
            return Source.REMOVE;
        });
        choices[token] = choice;
        return token;
    }

    // A token works once, and only for the app it was given to.
    private Choice? recall (string app_id, uint token) {
        var choice = choices[token];
        if (choice == null || choice.app_id != app_id) {
            return null;
        }

        Source.remove (choice.expiry);
        choices.remove (token);
        return choice;
    }

    private async bool send (Choice choice, string app_id, UnixInputStream document) {
        var app_info = new DesktopAppInfo (app_id + ".desktop");
        var app_name = app_info != null ? app_info.get_display_name () : app_id;
        var job = new Gtk.PrintJob (
            _("Document from %s").printf (app_name), choice.printer, choice.settings, choice.page_setup
        );

        File? spool = null;
        try {
            FileIOStream stream;
            spool = File.new_tmp ("xdg-desktop-portal-pantheon-XXXXXX", out stream);
            yield stream.output_stream.splice_async (document, OutputStreamSpliceFlags.NONE);
            yield stream.close_async ();
            job.set_source_file (spool.get_path ());
        } catch (Error e) {
            warning ("Unable to read the document to print: %s", e.message);
            discard (spool);
            return false;
        }

        // The job holds the file open from here on.
        discard (spool);

        job.send ((finished) => {
            Idle.add (send.callback);
        });
        yield;

        return job.get_status () != Gtk.PrintStatus.FINISHED_ABORTED;
    }

    private static void discard (File? file) {
        if (file != null) {
            FileUtils.unlink (file.get_path ());
        }
    }

    private static Variant to_vardict (HashTable<string, Variant> table) {
        var builder = new VariantBuilder (VariantType.VARDICT);
        table.foreach ((key, value) => builder.add ("{sv}", key, value));
        return builder.end ();
    }
}
