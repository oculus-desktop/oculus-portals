/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: org.freedesktop.impl.portal.RemoteDesktop backend. Downstream only.
 * Why: remote support, automation and input-sharing apps need the RemoteDesktop portal; Pantheon
 * has no backend. Mutter already implements org.gnome.Mutter.RemoteDesktop, so this is a
 * translation layer, a consent dialog and the pairing with a screen cast.
 * Removal condition: drop if elementary/portals ships its own RemoteDesktop backend.
 */

public class RemoteDesktop.Dialog : PortalDialog {
    private Gtk.CheckButton? keyboard_check = null;
    private Gtk.CheckButton? pointer_check = null;
    private Gtk.CheckButton? touch_check = null;
    private Gtk.CheckButton? clipboard_check = null;
    private Gtk.CheckButton? remember_check = null;
    private ScreenCast.SourceList? source_list = null;

    public Dialog (DeviceType devices, bool clipboard, ScreenCast.Session? screen, bool can_remember) {
        var box = new Granite.Box (VERTICAL, HALF) {
            margin_top = 12,
            margin_end = 12,
            margin_bottom = 12,
            margin_start = 12
        };

        if (KEYBOARD in devices) {
            keyboard_check = add_device (box, _("Type with the keyboard"));
        }

        if (POINTER in devices) {
            pointer_check = add_device (box, _("Move and click the pointer"));
        }

        if (TOUCHSCREEN in devices) {
            touch_check = add_device (box, _("Use the touchscreen"));
        }

        if (clipboard) {
            clipboard_check = add_device (box, _("Read and change the clipboard"));
        }

        if (screen != null) {
            box.append (new Granite.HeaderLabel (_("Screen to share")));
            source_list = new ScreenCast.SourceList (screen.selected_types, screen.multiple_allowed);
            source_list.notify["n-selected"].connect (validate);
            box.append (source_list);
            default_height = 500;
        }

        if (can_remember) {
            remember_check = new Gtk.CheckButton.with_label (_("Always allow, without asking again"));
            if (source_list != null) {
                source_list.bind_property ("window-selected", remember_check, "sensitive", SYNC_CREATE | INVERT_BOOLEAN);
                // Don't leave a tick that would not be honored
                source_list.notify["window-selected"].connect (() => {
                    if (source_list.window_selected) {
                        remember_check.active = false;
                    }
                });
            }
            box.append (remember_check);
        }

        content = box;
        action_type = DESTRUCTIVE;
        validate ();
    }

    private Gtk.CheckButton add_device (Gtk.Box box, string label) {
        var check = new Gtk.CheckButton.with_label (label) {
            active = true
        };
        check.toggled.connect (validate);
        box.append (check);
        return check;
    }

    private void validate () {
        form_valid = get_devices () != 0 && (source_list == null || source_list.n_selected > 0);
    }

    public DeviceType get_devices () {
        DeviceType devices = 0;
        if (keyboard_check != null && keyboard_check.active) {
            devices |= DeviceType.KEYBOARD;
        }
        if (pointer_check != null && pointer_check.active) {
            devices |= DeviceType.POINTER;
        }
        if (touch_check != null && touch_check.active) {
            devices |= DeviceType.TOUCHSCREEN;
        }
        return devices;
    }

    public bool get_use_clipboard () {
        return clipboard_check != null && clipboard_check.active;
    }

    public bool get_remember () {
        return remember_check != null && remember_check.active;
    }

    public uint64[] get_selected_windows () {
        return source_list != null ? source_list.get_selected_windows () : new uint64[0];
    }

    public string[] get_selected_monitors () {
        return source_list != null ? source_list.get_selected_monitors () : new string[0];
    }

    public bool get_virtual () {
        return source_list != null && source_list.get_virtual ();
    }
}
