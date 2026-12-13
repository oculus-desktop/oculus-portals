/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Oculus Desktop: nothing may watch or control a locked screen. Downstream only.
 * Gala reports active while the screen is locked or blanked.
 */

[DBus (name = "org.gnome.ScreenSaver")]
private interface Gala.ScreenSaver : Object {
    public signal void active_changed (bool active);
    public abstract async bool get_active () throws DBusError, IOError;
}

public class LockMonitor : Object {
    public signal void locked ();

    private static LockMonitor? instance = null;
    private Gala.ScreenSaver? screensaver = null;

    public static unowned LockMonitor get_default () {
        if (instance == null) {
            instance = new LockMonitor ();
        }
        return instance;
    }

    construct {
        try {
            screensaver = Bus.get_proxy_sync (BusType.SESSION, "org.gnome.ScreenSaver", "/org/gnome/ScreenSaver");
            screensaver.active_changed.connect ((active) => {
                if (active) {
                    locked ();
                }
            });
        } catch (Error e) {
            warning ("Unable to follow the screen lock: %s", e.message);
        }
    }

    // True if the state cannot be read: rather refuse than share a screen that may be locked
    public async bool is_locked () {
        if (screensaver == null) {
            return true;
        }

        try {
            return yield screensaver.get_active ();
        } catch (Error e) {
            warning ("Unable to read the screen lock state: %s", e.message);
            return true;
        }
    }
}
