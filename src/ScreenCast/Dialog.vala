/*
 * SPDX-FileCopyrightText: 2024 elementary, Inc. (https://elementary.io)
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Authored by: Leonhard Kargl <leo.kargl@proton.me>
 */

public class ScreenCast.Dialog : PortalDialog {
    public SourceType source_types { get; construct; }
    public bool allow_multiple { get; construct; }

    public bool can_remember { get; construct; }

    private SourceList source_list;
    private Gtk.CheckButton? remember_check = null;

    public Dialog (SourceType source_types, bool allow_multiple, bool can_remember) {
        Object (source_types: source_types, allow_multiple: allow_multiple, can_remember: can_remember);
    }

    construct {
        source_list = new SourceList (source_types, allow_multiple);

        var box = new Granite.Box (VERTICAL, HALF) {
            margin_top = 12,
            margin_end = 12,
            margin_bottom = 12,
            margin_start = 12
        };
        box.append (source_list);

        if (can_remember) {
            remember_check = new Gtk.CheckButton.with_label (_("Always allow, without asking again"));
            source_list.bind_property ("window-selected", remember_check, "sensitive", SYNC_CREATE | INVERT_BOOLEAN);
            // Don't leave a tick that would not be honored
            source_list.notify["window-selected"].connect (() => {
                if (source_list.window_selected) {
                    remember_check.active = false;
                }
            });
            box.append (remember_check);
        }

        content = box;
        default_height = 425;

        allow_label = _("Share");

        source_list.bind_property ("n-selected", this, "form-valid", SYNC_CREATE, (binding, from_val, ref to_val) => {
            to_val.set_boolean (source_list.n_selected > 0);
            return true;
        });
    }

    public uint64[] get_selected_windows () {
        return source_list.get_selected_windows ();
    }

    public string[] get_selected_monitors () {
        return source_list.get_selected_monitors ();
    }

    public bool get_virtual () {
        return source_list.get_virtual ();
    }

    public bool get_remember () {
        return remember_check != null && remember_check.active;
    }
}
