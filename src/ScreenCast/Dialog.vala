/*
 * SPDX-FileCopyrightText: 2024 elementary, Inc. (https://elementary.io)
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Authored by: Leonhard Kargl <leo.kargl@proton.me>
 */

public class ScreenCast.Dialog : PortalDialog {
    public SourceType source_types { get; construct; }
    public bool allow_multiple { get; construct; }

    private SourceList source_list;

    public Dialog (SourceType source_types, bool allow_multiple) {
        Object (source_types: source_types, allow_multiple: allow_multiple);
    }

    construct {
        source_list = new SourceList (source_types, allow_multiple) {
            margin_top = 12,
            margin_end = 12,
            margin_bottom = 12,
            margin_start = 12
        };

        content = source_list;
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
}
