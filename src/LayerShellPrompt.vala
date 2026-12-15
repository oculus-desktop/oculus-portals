/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: asks whether a sandboxed app may use wlr-layer-shell. Downstream only.
 * Why: Gala holds the layer surface of a sandboxed app that was not granted layer-shell and asks
 * here. This is the same process as the portal dialogs, so the dialog looks like them and stays
 * above other windows.
 * Removal condition: drop if layer-shell is no longer asked about per app.
 */

[DBus (name = "com.oculusdesktop.LayerShellPrompt")]
public class LayerShellPrompt : Object {
    public const string OBJECT_PATH = "/com/oculusdesktop/LayerShellPrompt";

    // The answers: allow once, allow always, deny once, deny always
    private const uint32 ALLOW_ONCE = 0;
    private const uint32 ALLOW_ALWAYS = 1;
    private const uint32 DENY_ONCE = 2;
    private const uint32 DENY_ALWAYS = 3;


    public async uint32 ask (string app_id) throws DBusError, IOError {
        string app_name = app_id;
        Icon icon = new ThemedIcon ("application-default-icon");

        var info = new DesktopAppInfo (app_id + ".desktop");
        if (info != null) {
            app_name = info.get_display_name ();
            icon = info.get_icon () ?? icon;
        }

        var remember = new Gtk.CheckButton.with_label (_("Remember my choice"));

        var dialog = new PortalDialog () {
            title = _("Allow “%s” to show windows above everything else?").printf (app_name),
            secondary_text = _("It can place windows over the desktop, like an overlay or a panel, and may take the keyboard while they are shown."),
            primary_icon = icon,
            secondary_icon = new ThemedIcon ("preferences-system-privacy"),
            content = remember,
            allow_label = _("Allow"),
            cancel_label = _("Don't Allow")
        };

        uint32 result = DENY_ONCE;
        dialog.response.connect ((response) => {
            switch (response) {
                case ALLOW:
                    result = remember.active ? ALLOW_ALWAYS : ALLOW_ONCE;
                    break;
                case CANCEL:
                    result = remember.active ? DENY_ALWAYS : DENY_ONCE;
                    break;
                default:
                    result = DENY_ONCE;
                    break;
            }

            ask.callback ();
        });

        dialog.present ();
        yield;
        dialog.destroy ();

        return result;
    }
}
