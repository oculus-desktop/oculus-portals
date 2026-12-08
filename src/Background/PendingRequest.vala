/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

/*
 * Marks an app as waiting on a dialog or capture that the portal shows for it. Such an app has no window of its own,
 * but it is not running in the background. Create one at the start of the request; it lasts as long as the variable.
 */
public class Background.PendingRequest : Object {
    // Time for the app to open its own window once it has the result
    private const uint GRACE_SECONDS = 10;

    private static HashTable<string, uint> pending;

    private string app_id;

    static construct {
        pending = new HashTable<string, uint> (str_hash, str_equal);
    }

    public PendingRequest (string app_id) {
        this.app_id = app_id;
        pending[app_id] = pending[app_id] + 1;
    }

    ~PendingRequest () {
        // The closure must not use this object, which is gone by then
        var id = app_id;
        Timeout.add_seconds_once (GRACE_SECONDS, () => release (id));
    }

    private static void release (string app_id) {
        if (pending[app_id] > 1) {
            pending[app_id] = pending[app_id] - 1;
        } else {
            pending.remove (app_id);
        }
    }

    public static List<unowned string> get_app_ids () {
        // The class may not have been used yet, so there is no table to read
        return pending != null ? pending.get_keys () : new List<unowned string> ();
    }
}
